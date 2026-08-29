---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  services/datatables.lua
  -----------------------
  Acquires named DataTable assets and hands them to whoever wants them, the
  same onReady shape as worldoptions and gamesettings.

  This is the fourth write mechanism (see the README). The first three reach
  LIVE gameplay objects; this one reaches a loaded ASSET, a UDataTable, and
  edits its rows in place. Two consequences worth stating plainly:

    * An asset is loaded once per game launch and shared, not rebuilt per
      world load. Edit it once, when it first appears, and the edit holds for
      the rest of the session.
    * The edit lives in memory only. It is NOT save data, so it never writes
      into a save and never needs undoing: relaunch and the asset is vanilla
      again until the mod re-applies. (Contrast basecamps, whose AreaRange
      writes DO persist into the save.)

  Acquisition mirrors gamesettings. The asset may already be loaded when we
  boot (so we look for it directly with StaticFindObject) or load later (so we
  also watch its class with NotifyOnNewObject). A watcher cannot fire for an
  object constructed before it registered, which is why we do both.

  Capability guard
  ----------------
  Editing rows needs a UE4SS that exposes the UDataTable Lua API: FindRow and
  ForEachRow, which are reference-based so writes to the returned struct land
  on the table. Older or forked builds may expose only reads, or nothing. The
  service feature-detects FindRow on the live object and, when requireWriteApi
  is on, refuses to hand out a table it cannot write, with a clear message,
  rather than letting a dependent fail obscurely later. This is the same
  instinct as gamesettings refusing an unknown property: surface the refusal.

  Dependents:
      requires = { "datatables" }
      local tables = ctx.use("datatables")
      tables.onReady("itemrecipes", function(dt)
          local row = dt:FindRow("PalAwakening_Fire")
          if row then row.Material1_Count = 1 end
      end)

  onReady fires immediately when the named table is already acquired, and again
  if it is re-acquired. Treat it as "here is the table", not "this fires once".
]]

--- Leaf name of an object path: the part after the final '.', or after the
--- final '/' when there is no '.'. Used to match an incoming object against a
--- configured path without depending on full-path formatting.
local function leafName(path)
    local afterDot = path:match("%.([^%.]+)$")
    if afterDot then return afterDot end
    return path:match("([^/]+)$") or path
end

return {
    service  = true,
    requires = {},

    defaults = {
        -- Logical name -> where to find the table. Preferably the full
        -- Package.Object path (StaticFindObject wants that; /Game maps to
        -- Pal/Content). A bare asset name also works: StaticFindObject will
        -- miss it, but both the FindAllOf sweep and the NotifyOnNewObject
        -- watcher match on the leaf name, so a table whose folder we do not
        -- know is still acquired.
        paths = {
            itemrecipes =
                "/Game/Pal/DataTable/Item/DT_ItemRecipeDataTable_Common.DT_ItemRecipeDataTable_Common",

            -- Folder unknown; matched by leaf name via the sweep/watcher.
            basetasks = "DT_BaseCampTask",

            -- Item master table, for the experimental craftables module. Name
            -- is a best guess; if it is wrong the module simply never fires
            -- (no 'itemdata' acquired line in the log) rather than misbehaving.
            itemdata = "DT_ItemDataTable_Common",
        },

        -- The class NotifyOnNewObject watches. DataTable assets are subclasses
        -- of this, so one watcher catches them all.
        classPath = "/Script/Engine.DataTable",

        -- Refuse to deliver a table whose live object does not expose the row
        -- write API. Off would let a read-only build through for inspection.
        requireWriteApi = true,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings

        -- logical name -> object, and logical name -> list of listeners.
        local current   = {}
        local listeners = {}

        -- leaf name -> logical name, so a watched object maps back to config.
        local leafToName = {}
        for name, path in pairs(settings.paths) do
            leafToName[leafName(path)] = name
            listeners[name] = {}
        end

        ctx.state.stopped     = false
        ctx.state.deliveries  = 0
        ctx.state.refusals    = 0

        local function isUsable(object)
            if object == nil then return false end
            local ok, valid = pcall(function() return object:IsValid() end)
            if not ok then return true end
            return valid ~= false
        end

        --- Does this DataTable expose the reference-based row write API?
        local function hasWriteApi(object)
            local ok, fn = pcall(function() return object.FindRow end)
            return ok and type(fn) == "function"
        end

        --- Short object name, best effort, for matching and logging.
        local function shortNameOf(object)
            local ok, name = pcall(function() return object:GetFName():ToString() end)
            if ok and name then return tostring(name) end
            return nil
        end

        local function notify(name, listener, object)
            local ok, err = pcall(listener, object)
            if not ok then
                log.error(string.format("%s subscriber failed: %s", name, tostring(err)))
            end
        end

        local function deliver(name, object)
            current[name] = object
            ctx.state.deliveries = ctx.state.deliveries + 1
            log.info(string.format("acquired '%s'", name))
            for _, listener in ipairs(listeners[name]) do
                notify(name, listener, object)
            end
        end

        --- Consider an object we either found or were handed by the watcher.
        local function consider(object)
            if ctx.state.stopped then return end
            if not isUsable(object) then return end

            local short = shortNameOf(object)
            if not short then return end

            local name = leafToName[short]
            if not name then return end        -- a DataTable we do not care about
            if current[name] ~= nil then return end -- already have it

            if settings.requireWriteApi and not hasWriteApi(object) then
                ctx.state.refusals = ctx.state.refusals + 1
                log.error(string.format(
                    "'%s' found but this UE4SS build does not expose the DataTable "
                    .. "row write API (FindRow); refusing to deliver a table it "
                    .. "cannot edit", name))
                return
            end

            deliver(name, object)
        end

        -- Watch for tables that load after us.
        if type(NotifyOnNewObject) == "function" then
            local ok, err = pcall(NotifyOnNewObject, settings.classPath, consider)
            if ok then
                log.debug("watching " .. settings.classPath)
            else
                log.error("could not register watcher: " .. tostring(err))
            end
        else
            log.error("NotifyOnNewObject unavailable; only already-loaded tables "
                .. "will be found")
        end

        -- Catch tables already loaded before the watcher registered.
        local finder = _G.StaticFindObject
        if type(finder) == "function" then
            for name, path in pairs(settings.paths) do
                local ok, found = pcall(finder, path)
                if ok and isUsable(found) then
                    log.debug(string.format("found '%s' already loaded", name))
                    consider(found)
                end
            end
        else
            log.warn("StaticFindObject unavailable; relying on the watcher alone")
        end

        -- Catch tables already loaded under a path we do not know: sweep every
        -- loaded DataTable and match by leaf name. StaticFindObject needs the
        -- full path; this does not. Tables that load later are still caught by
        -- the watcher above.
        if type(FindAllOf) == "function" then
            local ok, all = pcall(FindAllOf, "DataTable")
            if ok and type(all) == "table" then
                for _, object in ipairs(all) do
                    consider(object)
                end
            end
        end

        return {
            --- Register a listener for a named table. Called immediately when
            --- the table is already acquired, and again on re-acquire.
            onReady = function(name, listener)
                if type(listener) ~= "function" then
                    error("datatables.onReady expects (name, function)", 2)
                end
                if listeners[name] == nil then
                    log.warn(string.format(
                        "onReady('%s') but no such table is configured; add it to "
                        .. "datatables.paths in settings", tostring(name)))
                    listeners[name] = {}
                end
                table.insert(listeners[name], listener)
                if current[name] ~= nil and isUsable(current[name]) then
                    notify(name, listener, current[name])
                end
            end,

            --- The acquired table object, or nil if not yet found.
            get = function(name)
                local object = current[name]
                if object ~= nil and isUsable(object) then return object end
                return nil
            end,
        }
    end,

    teardown = function(ctx)
        -- NotifyOnNewObject cannot be unregistered, so the callback outlives
        -- teardown. The flag makes the old one inert on reload rather than
        -- leaving two live callbacks racing to deliver.
        ctx.state.stopped = true
        ctx.log.debug(string.format("torn down after %d deliver(y/ies), %d refusal(s)",
            ctx.state.deliveries, ctx.state.refusals))
    end,
}
