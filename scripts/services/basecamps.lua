---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  services/basecamps.lua
  ----------------------
  Tracks live PalBaseCampModel instances and tells dependents when to
  re-evaluate them.

  Why a separate service from gamesettings
  ----------------------------------------
  BaseCampAreaRange on PalGameSetting is not what governs a base's radius.
  The authoritative value is AreaRange on each PalBaseCampModel, one per base.
  So this is per-instance state rather than a global constant, and it needs
  re-applying whenever a base appears or changes level.

  Refresh triggers, all event-driven rather than polled:
    * PalBaseCampModel construction
    * map load
    * game state init
    * the level-change functions on PalBaseCampModel

  Dependents:
      requires = { "basecamps" }
      local camps = ctx.use("basecamps")
      camps.onRefresh(function(models, reason) ... end)
]]

-- Functions that change a base's level. Hooking these is what replaces the
-- five-second poll other mods use.
local LEVEL_FUNCTIONS = {
    "/Script/Pal.PalBaseCampModel:UpdateLevel_ServerInternal",
    "/Script/Pal.PalBaseCampModel:DebugUpdateLevel_ServerInternal",
    "/Script/Pal.PalBaseCampModel:ReflectLevel_InGuildProperty_Internal",
    "/Script/Pal.PalBaseCampModel:OnRep_Level_InGuildProperty",
}

local function isUsable(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    if not ok then return false end
    return valid == true
end

return {
    service  = true,
    requires = {},

    defaults = {
        classPath = "/Script/Pal.PalBaseCampModel",
        className = "PalBaseCampModel",

        -- Key that forces a refresh. Set to "" to disable.
        refreshKey = "F8",

        -- A base can be constructed before its level is set, so a single
        -- immediate pass can read a stale level. These follow-up delays are
        -- in milliseconds; set to an empty table to apply only once.
        settleDelays = { 500, 2000 },
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings

        local listeners = {}

        ctx.state.stopped   = false
        ctx.state.refreshes = 0

        --- Every live base camp model.
        local function models()
            if type(FindAllOf) ~= "function" then return {} end
            local ok, list = pcall(FindAllOf, settings.className)
            if not ok or type(list) ~= "table" then return {} end

            local usable = {}
            for _, model in pairs(list) do
                if isUsable(model) then table.insert(usable, model) end
            end
            return usable
        end

        local function refresh(reason)
            if ctx.state.stopped then return end

            local list = models()

            if #list == 0 then
                -- Say so. A silent early return here is indistinguishable
                -- from a successful pass, which makes "nothing happened"
                -- impossible to diagnose.
                log.debug(string.format("refresh (%s): no base camp models found",
                    tostring(reason)))
                return
            end

            ctx.state.refreshes = ctx.state.refreshes + 1
            log.debug(string.format("refresh (%s): %d model(s)", tostring(reason), #list))

            for _, listener in ipairs(listeners) do
                local ok, err = pcall(listener, list, reason)
                if not ok then
                    log.error("subscriber failed: " .. tostring(err))
                end
            end
        end

        local function inGameThread(fn)
            if type(ExecuteInGameThread) == "function" then
                ExecuteInGameThread(fn)
            else
                fn()
            end
        end

        local function later(delayMs, fn)
            if type(ExecuteInGameThreadWithDelay) == "function" then
                ExecuteInGameThreadWithDelay(delayMs, fn)
            elseif type(ExecuteWithDelay) == "function" then
                ExecuteWithDelay(delayMs, function() inGameThread(fn) end)
            else
                inGameThread(fn)
            end
        end

        --- Refresh now, then again after the settle delays. Construction and
        --- level replication are not simultaneous, so an immediate-only pass
        --- can act on a level that is about to change.
        local function scheduleRefresh(reason)
            inGameThread(function() refresh(reason) end)
            for _, delay in ipairs(settings.settleDelays) do
                later(delay, function()
                    refresh(string.format("%s +%dms", tostring(reason), delay))
                end)
            end
        end

        -- Construction of a base camp model.
        if type(NotifyOnNewObject) == "function" then
            local ok = pcall(NotifyOnNewObject, settings.classPath, function()
                scheduleRefresh("model constructed")
            end)
            if ok then
                log.debug("watching " .. settings.classPath)
            else
                log.error("could not watch " .. settings.classPath)
            end
        else
            log.error("NotifyOnNewObject unavailable")
        end

        -- Map load and game state init. Report availability: a hook that
        -- does not exist in this UE4SS build is a silent hole otherwise.
        if type(RegisterLoadMapPostHook) == "function" then
            local ok = pcall(RegisterLoadMapPostHook, function()
                scheduleRefresh("map loaded")
            end)
            log.debug(ok and "map load hook registered" or "map load hook failed")
        else
            log.warn("RegisterLoadMapPostHook unavailable")
        end

        if type(RegisterInitGameStatePostHook) == "function" then
            local ok = pcall(RegisterInitGameStatePostHook, function()
                scheduleRefresh("game state init")
            end)
            log.debug(ok and "game state hook registered" or "game state hook failed")
        else
            log.warn("RegisterInitGameStatePostHook unavailable")
        end

        -- Level changes. This is what a polling loop would otherwise be for.
        if type(RegisterHook) == "function" then
            local hooked = 0
            for _, path in ipairs(LEVEL_FUNCTIONS) do
                local ok = pcall(RegisterHook, path, function()
                    scheduleRefresh("level changed")
                end)
                if ok then hooked = hooked + 1 end
            end
            log.debug(string.format("%d/%d level hook(s) registered",
                hooked, #LEVEL_FUNCTIONS))
        else
            log.warn("RegisterHook unavailable; level changes will not refresh")
        end

        -- A key you can press while standing in a base. If this finds models
        -- when the automatic triggers did not, the triggers are the problem
        -- rather than FindAllOf.
        if settings.refreshKey ~= "" then
            if type(RegisterKeyBind) == "function" and type(Key) == "table"
                and Key[settings.refreshKey] then
                local bound = pcall(RegisterKeyBind, Key[settings.refreshKey], function()
                    log.info("manual refresh requested")
                    scheduleRefresh("manual keybind")
                end)
                if bound then
                    log.info(string.format("press %s in a base to force a refresh",
                        settings.refreshKey))
                else
                    log.warn("could not bind " .. settings.refreshKey)
                end
            else
                log.warn("keybind unavailable for " .. tostring(settings.refreshKey))
            end
        end

        return {
            models = models,

            --- Called with (models, reason) on every refresh, and immediately
            --- if models already exist.
            onRefresh = function(listener)
                if type(listener) ~= "function" then
                    error("basecamps.onRefresh expects a function", 2)
                end
                table.insert(listeners, listener)

                local existing = models()
                if #existing > 0 then
                    local ok, err = pcall(listener, existing, "already present")
                    if not ok then
                        log.error("subscriber failed: " .. tostring(err))
                    end
                else
                    log.debug("no base camp models at subscribe time; waiting for a trigger")
                end
            end,

            --- Force a refresh, e.g. from the console.
            refresh = function(reason)
                scheduleRefresh(reason or "manual")
            end,
        }
    end,

    teardown = function(ctx)
        ctx.state.stopped = true
        ctx.log.debug(string.format("torn down after %d refresh(es)", ctx.state.refreshes))
    end,
}