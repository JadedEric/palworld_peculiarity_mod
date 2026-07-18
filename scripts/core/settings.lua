---@diagnostic disable: undefined-global
--[[
  core/settings.lua
  -----------------
  Loads the user-facing settings file and reconciles each unit's slice of it
  against that unit's declared defaults.

  Rules:
    * A unit declares `defaults`. That declaration is the schema.
    * Anything the user sets that is not in `defaults` is unknown and warned.
    * Anything the user sets with the wrong type is rejected and warned, and
      the default is used instead.
    * Anything the user does not set falls back to the default silently.

  Settings are read-only as far as units are concerned. Mutable runtime data
  belongs in `ctx.state`, never here.
]]

local settings = {}

local function deepCopy(value)
    if type(value) ~= "table" then return value end
    local copy = {}
    for k, v in pairs(value) do
        copy[k] = deepCopy(v)
    end
    return copy
end
settings.deepCopy = deepCopy

--- Load the user settings file.
--- Missing or malformed files are non-fatal: we fall back to an empty table so
--- that every unit runs on its declared defaults rather than failing to boot.
---@param path string  require path, e.g. "settings"
---@param log table    scoped logger
---@return table
function settings.load(path, log)
    local ok, result = pcall(require, path)
    if not ok then
        log.error(string.format("could not load '%s': %s", path, tostring(result)))
        log.warn("continuing with defaults for every unit")
        return {}
    end
    if type(result) ~= "table" then
        log.error(string.format("'%s' returned %s, expected a table", path, type(result)))
        return {}
    end
    return result
end

--- Reconcile a user slice against a defaults table.
--- Nested tables are reconciled recursively. Array-like tables (a list of
--- values rather than a shape) are replaced wholesale rather than merged,
--- because merging a list by key is almost never what the author intended.
---@param defaults table
---@param user table|nil
---@param log table
---@param trail string|nil  dotted path used in warnings
---@return table
function settings.reconcile(defaults, user, log, trail)
    trail = trail or ""
    local resolved = deepCopy(defaults)

    if user == nil then return resolved end

    if type(user) ~= "table" then
        log.warn(string.format("settings%s should be a table, got %s; using defaults",
            trail, type(user)))
        return resolved
    end

    for key, userValue in pairs(user) do
        local path = trail .. "." .. tostring(key)
        local defaultValue = defaults[key]

        if defaultValue == nil then
            log.warn(string.format("unknown setting%s (ignored)", path))
        elseif type(defaultValue) == "table" and type(userValue) == "table" then
            local isArray = #defaultValue > 0 or next(defaultValue) == nil
            if isArray then
                resolved[key] = deepCopy(userValue)
            else
                resolved[key] = settings.reconcile(defaultValue, userValue, log, path)
            end
        elseif type(defaultValue) ~= type(userValue) then
            log.warn(string.format("setting%s should be %s, got %s; using default (%s)",
                path, type(defaultValue), type(userValue), tostring(defaultValue)))
        else
            resolved[key] = userValue
        end
    end

    return resolved
end

return settings