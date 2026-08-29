---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  services/worldready.lua
  -----------------------
  Tells dependents when the local player has entered a world.

  Why a service rather than each module hooking for itself
  --------------------------------------------------------
  The same argument that justifies worldoptions: the moment happens once per
  world load, and a module that registers late has already missed it.
  Registering once here and replaying to whoever asks means load order stops
  mattering, and two modules wanting the same moment do not each have to get
  the hook set right.

  Why two hooks
  -------------
  ClientRestart and ServerAcknowledgePossession are the pair the Less
  Restrictive Building mod uses, and they are belt and braces on purpose:
  either can be the one that fires depending on how the world was entered.
  Both may fire for a single entry, so listeners are handed a monotonically
  increasing count and can decide for themselves whether a repeat matters.
  once() covers the common case of "set this up a single time".

  This is a notification, not a guarantee about what exists yet. A listener
  that needs a particular object should still check for it.

  Dependents:
      requires = { "worldready" }
      local world = ctx.use("worldready")
      world.once(function() ... end)       -- first entry only
      world.onReady(function(n) ... end)   -- every entry, n counts them
]]

return {
    service  = true,
    requires = {},

    defaults = {
        hooks = {
            "/Script/Engine.PlayerController:ClientRestart",
            "/Script/Engine.PlayerController:ServerAcknowledgePossession",
        },
    },

    setup = function(ctx)
        local log = ctx.log

        local every, first = {}, {}

        ctx.state.stopped  = false
        ctx.state.entries  = 0
        ctx.state.announced = false

        local function inGameThread(fn)
            if type(ExecuteInGameThread) == "function" then
                ExecuteInGameThread(fn)
            else
                fn()
            end
        end

        local function notify(listener, count)
            local ok, err = pcall(listener, count)
            if not ok then
                log.error("subscriber failed: " .. tostring(err))
            end
        end

        local function announce()
            if ctx.state.stopped then return end

            ctx.state.entries = ctx.state.entries + 1
            local count = ctx.state.entries
            log.debug(string.format("world ready (entry %d)", count))

            -- First-time listeners drain: each runs at most once, ever.
            if #first > 0 then
                local pending = first
                first = {}
                for _, listener in ipairs(pending) do
                    notify(listener, count)
                end
            end

            for _, listener in ipairs(every) do
                notify(listener, count)
            end
        end

        if type(RegisterHook) == "function" then
            local hooked = 0
            for _, path in ipairs(ctx.settings.hooks) do
                local ok = pcall(RegisterHook, path, function()
                    inGameThread(announce)
                end)
                if ok then hooked = hooked + 1 end
            end
            -- Say how many took. A hook that does not exist in this UE4SS
            -- build is otherwise a silent hole that looks like "the mod did
            -- nothing" much later.
            log.debug(string.format("%d/%d hook(s) registered",
                hooked, #ctx.settings.hooks))
            if hooked == 0 then
                log.error("no world-ready hook registered; dependents will never fire")
            end
        else
            log.error("RegisterHook unavailable; dependents will never fire")
        end

        return {
            --- Called on every world entry, with the entry count.
            onReady = function(listener)
                if type(listener) ~= "function" then
                    error("worldready.onReady expects a function", 2)
                end
                table.insert(every, listener)
                if ctx.state.entries > 0 then
                    notify(listener, ctx.state.entries)
                end
            end,

            --- Called once, on the next world entry, or immediately when one
            --- has already happened.
            once = function(listener)
                if type(listener) ~= "function" then
                    error("worldready.once expects a function", 2)
                end
                if ctx.state.entries > 0 then
                    notify(listener, ctx.state.entries)
                else
                    table.insert(first, listener)
                end
            end,

            --- How many world entries have been seen.
            entries = function()
                return ctx.state.entries
            end,
        }
    end,

    teardown = function(ctx)
        -- RegisterHook cannot be unregistered, so the callback outlives
        -- teardown. The flag makes the old one inert on reload rather than
        -- leaving two live hooks announcing to two sets of listeners.
        ctx.state.stopped = true
        ctx.log.debug(string.format("torn down after %d world entr(y/ies)",
            ctx.state.entries))
    end,
}
