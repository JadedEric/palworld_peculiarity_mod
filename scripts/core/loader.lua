---@diagnostic disable: undefined-global
--[[
  core/loader.lua
  ---------------
  Discovers units, resolves the dependency graph, sorts it, and runs the
  lifecycle. main.lua does nothing but call boot().

  A "unit" is anything with a definition table. Services and modules are the
  same thing mechanically; the only differences are which folder they live in
  and whether the user can disable them.

  Unit definition:
      return {
          name     = "kit",
          service  = false,              -- optional, default false
          requires = { "utils" },        -- hard dependencies
          optional = { "playerhooks" },  -- soft; absence is not an error
          defaults = { count = 75 },     -- settings schema for this unit
          setup    = function(ctx) end,
          teardown = function(ctx) end,  -- optional
      }

  Failure isolation: if a unit errors during setup it is marked failed, and
  anything that hard-depends on it is skipped rather than run against a
  half-built dependency. One broken unit costs you that unit and its
  dependents, never the whole mod.
]]

local Logger   = require("core/logger")
local Settings = require("core/settings")
local Context  = require("core/context")

local loader = {}

local SEARCH_PATHS = { "services/", "modules/" }
local SETTINGS_PATH = "settings"

-- Runtime registries, reset on every boot.
local definitions -- name -> definition
local instances   -- name -> value returned by setup()
local contexts    -- name -> ctx
local order       -- sorted list of names actually set up
local failed      -- name -> reason
local log

-- == Per-unit enable toggle ==================================================
-- A unit's settings block may carry a reserved `enabled = false` to switch it
-- off, so you can disable a module in its own block instead of hunting for it
-- in core.enabled. It is engine-level, not a unit setting, so it is stripped
-- before a unit sees its settings.
--
-- It only removes a name as a TOP-LEVEL entry. A unit that a live module still
-- requires is discovered through that requirement regardless, so switching off
-- a module never takes its shared service down: the dependency graph, not this
-- flag, decides whether a service loads.

--- True when core.enabled lists this unit but its block sets enabled = false.
local function isSwitchedOff(userSettings, name)
    local block = userSettings[name]
    return type(block) == "table" and block.enabled == false
end

--- The settings slice a unit sees, minus the reserved `enabled` key so it is
--- not reported as an unknown setting.
local function unitSettingsFor(userSettings, name)
    local block = userSettings[name]
    if type(block) ~= "table" or block.enabled == nil then return block end
    local copy = {}
    for k, v in pairs(block) do
        if k ~= "enabled" then copy[k] = v end
    end
    return copy
end

-- == Discovery ===============================================================

local function isNotFound(err, path)
    if type(err) ~= "string" then return false end
    return err:find("module '" .. path .. "' not found", 1, true) ~= nil
        or err:find("'" .. path .. "' not found", 1, true) ~= nil
end

--- Locate and require a unit by name, searching services/ then modules/.
--- Distinguishes "no such file" from "file exists but blew up", because
--- reporting a syntax error as a missing module wastes an hour of your life.
---@return table|nil definition, string|nil errorReason
local function requireUnit(name)
    local attempts = {}

    for _, prefix in ipairs(SEARCH_PATHS) do
        local path = prefix .. name
        local ok, result = pcall(require, path)

        if ok then
            if type(result) ~= "table" then
                return nil, string.format("'%s' returned %s, expected a table",
                    path, type(result))
            end
            return result, nil
        end

        if not isNotFound(result, path) then
            -- Real error inside the file. Stop and surface it verbatim.
            return nil, string.format("error loading '%s': %s", path, tostring(result))
        end

        table.insert(attempts, path)
    end

    return nil, string.format("not found (looked in %s)", table.concat(attempts, ", "))
end

--- Recursively pull a unit and everything it depends on into `definitions`.
local function discover(name, requestedBy)
    if definitions[name] or failed[name] then return end

    local definition, reason = requireUnit(name)
    if not definition then
        failed[name] = reason
        log.error(string.format("%s: %s%s", name, reason,
            requestedBy and (" (required by " .. requestedBy .. ")") or ""))
        return
    end

    if definition.name and definition.name ~= name then
        log.warn(string.format(
            "%s declares name '%s'; using the file name", name, definition.name))
    end
    definition.name     = name
    definition.requires = definition.requires or {}
    definition.optional = definition.optional or {}
    definition.defaults = definition.defaults or {}

    if type(definition.setup) ~= "function" then
        failed[name] = "no setup() function"
        definitions[name] = nil
        log.error(string.format("%s: no setup() function", name))
        return
    end

    definitions[name] = definition

    for _, dep in ipairs(definition.requires) do
        discover(dep, name)
    end
    for _, dep in ipairs(definition.optional) do
        discover(dep, name)
    end
end

--- Warn about top-level settings blocks that match no unit.
--- A typo'd unit name is otherwise completely silent: the block is never read
--- and the override simply does nothing.
---
--- A block for a real unit that is merely disabled is legitimate (you comment
--- a unit out of core.enabled but keep its settings for later), so those are
--- noted at debug rather than warned. We tell the two apart by asking whether
--- the file exists at all.
local function validateSettingsKeys(userSettings)
    for key in pairs(userSettings) do
        if type(key) == "string"
            and key ~= "core"
            and not definitions[key]
            and not failed[key]
        then
            local definition = requireUnit(key)
            if isSwitchedOff(userSettings, key) then
                log.debug(string.format("settings.%s: switched off (enabled = false)", key))
            elseif definition then
                log.debug(string.format(
                    "settings.%s present but '%s' is not in core.enabled", key, key))
            else
                log.warn(string.format(
                    "settings.%s matches no unit; typo? (ignored)", key))
            end
        end
    end
end

-- == Ordering ================================================================

local UNVISITED, VISITING, VISITED = 0, 1, 2

--- Depth-first topological sort with cycle detection.
--- Returns the sorted list, or nil plus the cycle path when one is found.
local function sort()
    local mark, sorted, trail = {}, {}, {}

    local function visit(name)
        local state = mark[name] or UNVISITED

        if state == VISITED then return true end
        if state == VISITING then
            table.insert(trail, name)
            return false
        end

        if not definitions[name] then
            -- Missing hard dependency; handled during setup, skip here.
            return true
        end

        mark[name] = VISITING
        table.insert(trail, name)

        local definition = definitions[name]
        for _, dep in ipairs(definition.requires) do
            if not visit(dep) then return false end
        end
        for _, dep in ipairs(definition.optional) do
            if definitions[dep] and not visit(dep) then return false end
        end

        table.remove(trail)
        mark[name] = VISITED
        table.insert(sorted, name)
        return true
    end

    -- Services first so they tend to sit early in the output, then everything
    -- else. The sort itself guarantees correctness; this only makes the log
    -- easier to read.
    local names = {}
    for name, definition in pairs(definitions) do
        table.insert(names, { name = name, service = definition.service and 0 or 1 })
    end
    table.sort(names, function(a, b)
        if a.service ~= b.service then return a.service < b.service end
        return a.name < b.name
    end)

    for _, entry in ipairs(names) do
        if not visit(entry.name) then
            return nil, table.concat(trail, " -> ")
        end
    end

    return sorted, nil
end

-- == Lifecycle ===============================================================

local function setupUnit(name, userSettings)
    local definition = definitions[name]

    -- Refuse to run against a broken or missing hard dependency.
    for _, dep in ipairs(definition.requires) do
        if failed[dep] or not definitions[dep] then
            failed[name] = "dependency '" .. dep .. "' unavailable"
            log.warn(string.format("%s skipped: %s", name, failed[name]))
            return
        end
    end

    local scopedLog = Logger.scoped(name)

    local resolved = {}
    for _, dep in ipairs(definition.requires) do
        resolved[dep] = instances[dep]
    end
    for _, dep in ipairs(definition.optional) do
        if not failed[dep] then resolved[dep] = instances[dep] end
    end

    local unitSettings = Settings.reconcile(
        definition.defaults, unitSettingsFor(userSettings, name), scopedLog, "." .. name)

    local ctx = Context.build(definition, resolved, unitSettings, scopedLog)
    contexts[name] = ctx

    local ok, result = pcall(definition.setup, ctx)
    if not ok then
        failed[name] = tostring(result)
        contexts[name] = nil
        log.error(string.format("%s failed during setup: %s", name, tostring(result)))
        return
    end

    -- setup() may return an instance for dependents to use. When it returns
    -- nothing, expose the definition so dependents still get a stable handle.
    instances[name] = (result ~= nil) and result or definition
    table.insert(order, name)
    log.debug(string.format("%s ready", name))
end

--- Tear down in reverse setup order.
function loader.shutdown()
    if not order then return end
    for i = #order, 1, -1 do
        local name = order[i]
        local definition = definitions[name]
        if definition and type(definition.teardown) == "function" then
            local ok, err = pcall(definition.teardown, contexts[name])
            if not ok then
                log.error(string.format("%s failed during teardown: %s", name, tostring(err)))
            end
        end
    end
    order = {}
end

-- == Boot ====================================================================

function loader.boot()
    definitions, instances, contexts, order, failed = {}, {}, {}, {}, {}

    log = Logger.scoped("loader")

    local userSettings = Settings.load(SETTINGS_PATH, log)

    local core = Settings.reconcile(
        { logLevel = "info", enabled = {} },
        userSettings.core, log, ".core")

    if not Logger.setLevel(core.logLevel) then
        log.warn(string.format("unknown logLevel '%s'; using info", tostring(core.logLevel)))
    end

    log.info(string.format("booting (log level %s)", Logger.getLevel()))

    if #core.enabled == 0 then
        log.warn("core.enabled is empty; nothing to load")
    end

    for _, name in ipairs(core.enabled) do
        if isSwitchedOff(userSettings, name) then
            log.info(string.format("%s switched off (enabled = false); skipping", name))
        else
            discover(name, nil)
        end
    end

    validateSettingsKeys(userSettings)

    local sorted, cycle = sort()
    if not sorted then
        log.error("dependency cycle detected: " .. tostring(cycle))
        log.error("aborting boot; break the cycle and reload")
        return false
    end

    log.debug("load order: " .. table.concat(sorted, ", "))

    for _, name in ipairs(sorted) do
        setupUnit(name, userSettings)
    end

    local failedCount = 0
    for _ in pairs(failed) do failedCount = failedCount + 1 end

    if failedCount > 0 then
        log.warn(string.format("%d unit(s) loaded, %d failed", #order, failedCount))
        for name, reason in pairs(failed) do
            log.warn(string.format("  %s: %s", name, reason))
        end
    else
        log.info(string.format("%d unit(s) loaded", #order))
    end

    return true
end

--- Development helper: tear down, drop the require cache, boot again.
--- Only safe for units whose teardown genuinely unwinds their hooks.
function loader.reload()
    log = log or Logger.scoped("loader")
    log.info("reloading")

    loader.shutdown()

    for name in pairs(definitions or {}) do
        for _, prefix in ipairs(SEARCH_PATHS) do
            package.loaded[prefix .. name] = nil
        end
    end
    package.loaded[SETTINGS_PATH] = nil

    return loader.boot()
end

--- Retrieve a loaded unit's instance. Returns nil when the unit is not loaded.
--- Lets you reach a unit from the UE4SS console without units having to
--- write themselves into _G.
function loader.get(name)
    return instances and instances[name] or nil
end

--- Introspection, useful from the UE4SS console.
function loader.status()
    return {
        loaded = order or {},
        failed = failed or {},
    }
end

return loader