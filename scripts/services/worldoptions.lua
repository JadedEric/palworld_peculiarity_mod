---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  services/worldoptions.lua
  -------------------------
  Acquires PalOptionSubsystem and hands it to whoever wants it.

  Registration is on the native class path, not the Blueprint one, because
  NotifyOnNewObject matches subclasses: BP_PalOptionSubsystem_C is caught by
  a callback on /Script/Pal.PalOptionSubsystem.

  Why a service rather than each module registering its own callback: the
  subsystem is constructed once per world load, and a module that registers
  late has already missed it. Registering once here and replaying to late
  subscribers means load order stops mattering.

  Dependents:
      requires = { "worldoptions" }
      local options = ctx.use("worldoptions")
      options.onReady(function(subsystem) ... end)

  onReady fires immediately when the subsystem already exists, and again on
  every subsequent world load. Treat it as "here is a subsystem", not "this
  happens once".
]]

return {
    service  = true,
    requires = {},

    defaults = {
        -- Native class path. Subclasses are matched automatically.
        classPath = "/Script/Pal.PalOptionSubsystem",
    },

    setup = function(ctx)
        local log = ctx.log

        local listeners = {}
        local current   = nil

        -- Held in ctx.state so teardown can reach it. The callback outlives
        -- the unit, so it has to be able to see that it was torn down.
        ctx.state.stopped       = false
        ctx.state.notifications = 0

        local function isUsable(object)
            if object == nil then return false end
            local ok, valid = pcall(function() return object:IsValid() end)
            -- Objects without IsValid are assumed usable; absence of the
            -- method is not evidence of invalidity.
            if not ok then return true end
            return valid ~= false
        end

        local function notify(listener, subsystem)
            local ok, err = pcall(listener, subsystem)
            if not ok then
                log.error("subscriber failed: " .. tostring(err))
            end
        end

        local function onSubsystem(subsystem)
            if ctx.state.stopped then return end

            if not isUsable(subsystem) then
                log.warn("received an unusable subsystem; ignoring")
                return
            end

            current = subsystem
            ctx.state.notifications = ctx.state.notifications + 1
            log.info(string.format("subsystem acquired (notification %d)",
                ctx.state.notifications))

            for _, listener in ipairs(listeners) do
                notify(listener, subsystem)
            end
        end

        if type(NotifyOnNewObject) ~= "function" then
            log.error("NotifyOnNewObject unavailable; no subsystem will be delivered")
        else
            local ok, err = pcall(NotifyOnNewObject, ctx.settings.classPath, onSubsystem)
            if ok then
                log.debug("watching " .. ctx.settings.classPath)
            else
                log.error("could not register watcher: " .. tostring(err))
            end
        end

        return {
            --- Register a listener. Called immediately if a subsystem is
            --- already available, and on every future world load.
            onReady = function(listener)
                if type(listener) ~= "function" then
                    error("worldoptions.onReady expects a function", 2)
                end
                table.insert(listeners, listener)
                if current ~= nil and isUsable(current) then
                    notify(listener, current)
                end
            end,

            --- The current subsystem, or nil before the first world load.
            get = function()
                if current ~= nil and isUsable(current) then return current end
                return nil
            end,
        }
    end,

    teardown = function(ctx)
        -- NotifyOnNewObject cannot be unregistered, so the callback outlives
        -- teardown. Flipping the flag makes the old one inert on reload,
        -- rather than leaving two live callbacks writing over each other.
        ctx.state.stopped = true
        ctx.log.debug("watcher left registered but now inert")
    end,
}