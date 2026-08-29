---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/buildplacement.lua
  --------------------------
  Relaxes where a build object may be placed. Part two of the three-way port
  of caites' "Less Restrictive Building".

  Four fields, on PalBuildObject and on the class defaults behind it:

    bSpawnableIfOverlapped           allow placement into something else
    bNotSpawnableIfOverlapMapObject  stop refusing over map objects
    InstallCapacitySlopeAngle        per-object slope tolerance
    InstallCapacitySinkRateByHeight  per-object sink tolerance

  Mechanism: plain UObject scalar writes, the third one in the README, the
  same as basecamps writing AreaRange. Nothing here writes an FName.

  Instances AND class defaults
  ----------------------------
  Stamping a live instance fixes the one you are looking at. The CDO is what
  every future instance is built from, so stamping that is what makes the
  change stick for objects you have not placed yet. Both are done: the
  NotifyOnNewObject callback stamps the instance and then its class default,
  and a one-shot sweep catches the defaults of classes that were loaded before
  we started watching.

  Stamped class names are remembered so the sweep and the watcher do not
  redo each other's work.

  Why slope and sink are only lowered onto objects that already use them
  ----------------------------------------------------------------------
  caites guards both behind "current value > 0", and the guard is load-bearing
  rather than defensive. An object with 0 slope tolerance is one the game does
  not slope-check in the first place; writing 89 onto it would be inventing a
  behaviour rather than relaxing one, on hundreds of classes at once. So the
  guard is kept, and onlyRelaxExisting exposes it rather than hiding it.

  This reads the current value first, which works: these are native scalars on
  a live object, the case the README says reads back honestly, unlike
  PalGameSetting.

  The sweep is one-shot
  ---------------------
  It runs once, after sweepDelayMs, because class defaults do not change after
  they are loaded. The watcher covers everything that loads later. Contrast
  buildzones, which genuinely has to rescan.
]]

local function isUsable(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    if not ok then return false end
    return valid == true
end

local function readNumber(object, field)
    local ok, value = pcall(function() return object[field] end)
    if ok and type(value) == "number" then return value end
    return nil
end

return {
    service  = false,
    requires = { "worldready" },

    defaults = {
        -- The two overlap permissions. These are written unconditionally.
        spawnableIfOverlapped          = true,
        notSpawnableIfOverlapMapObject = false,

        -- Slope and sink tolerance. The palbox ships at 15 degrees and 0.2.
        slopeAngle       = 89,
        sinkRateByHeight = 1.0,

        -- Only write slope and sink onto objects whose current value is above
        -- zero. See the header: zero means the game does not check, and
        -- writing a number there invents behaviour rather than relaxing it.
        onlyRelaxExisting = true,

        -- Class of object to watch and to sweep.
        buildObjectClass = "/Script/Pal.PalBuildObject",

        -- One-shot sweep of class defaults loaded before we started watching.
        sweepClassDefaults = true,
        sweepDelayMs       = 4000,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local world    = ctx.use("worldready")

        ctx.state.stopped  = false
        ctx.state.stamped  = {}   -- class full name -> true
        ctx.state.instances = 0

        --- Write the four fields onto one object, instance or class default.
        local function stamp(object)
            if not isUsable(object) then return false end

            local ok = pcall(function()
                object.bSpawnableIfOverlapped          = settings.spawnableIfOverlapped
                object.bNotSpawnableIfOverlapMapObject = settings.notSpawnableIfOverlapMapObject
            end)

            -- Separate pcall: an object without the capacity fields must not
            -- cost us the overlap write above, which is the part that matters
            -- on every build object.
            pcall(function()
                local slope = readNumber(object, "InstallCapacitySlopeAngle")
                if slope ~= nil and (not settings.onlyRelaxExisting or slope > 0) then
                    object.InstallCapacitySlopeAngle = settings.slopeAngle
                end

                local sink = readNumber(object, "InstallCapacitySinkRateByHeight")
                if sink ~= nil and (not settings.onlyRelaxExisting or sink > 0) then
                    object.InstallCapacitySinkRateByHeight = settings.sinkRateByHeight
                end
            end)

            return ok
        end

        --- Stamp the class default behind an instance, once per class.
        local function stampClassOf(object)
            local gotClass, class = pcall(function() return object:GetClass() end)
            if not gotClass or not isUsable(class) then return end

            local gotKey, key = pcall(function() return class:GetFullName() end)
            if not gotKey or key == nil or ctx.state.stamped[key] then return end

            local gotCDO, cdo = pcall(function() return class:GetCDO() end)
            if gotCDO and isUsable(cdo) and stamp(cdo) then
                ctx.state.stamped[key] = true
            end
        end

        --- Catch class defaults that were loaded before the watcher existed.
        ---@return number stamped, or a negative code when the sweep could not run
        local function sweepClassDefaults()
            if type(ForEachUObject) ~= "function" then
                log.warn("ForEachUObject unavailable; class defaults not swept")
                return -1
            end

            local finder = _G.StaticFindObject
            if type(finder) ~= "function" then
                log.warn("StaticFindObject unavailable; class defaults not swept")
                return -1
            end

            local gotClass, buildClass = pcall(finder, settings.buildObjectClass)
            if not gotClass or not isUsable(buildClass) then
                log.warn(string.format("could not resolve %s; class defaults not swept",
                    settings.buildObjectClass))
                return -1
            end

            local count = 0
            local ok = pcall(function()
                ForEachUObject(function(object)
                    local isBuild = select(2, pcall(function()
                        return object:IsA(buildClass)
                    end))
                    if isBuild ~= true then return end

                    local gotName, full = pcall(function() return object:GetFullName() end)
                    if not gotName or type(full) ~= "string" then return end

                    if full:find("Default__", 1, true)
                        and not ctx.state.stamped[full]
                        and stamp(object)
                    then
                        ctx.state.stamped[full] = true
                        count = count + 1
                    end
                end)
            end)

            if not ok then
                log.error("class default sweep errored part-way")
                return -1
            end
            return count
        end

        if type(NotifyOnNewObject) == "function" then
            local ok = pcall(NotifyOnNewObject, settings.buildObjectClass, function(object)
                if ctx.state.stopped then return end
                ctx.state.instances = ctx.state.instances + 1
                stamp(object)
                stampClassOf(object)
            end)
            if ok then
                log.debug("watching " .. settings.buildObjectClass)
            else
                log.error("could not watch " .. settings.buildObjectClass)
            end
        else
            log.error("NotifyOnNewObject unavailable; only swept defaults will be stamped")
        end

        if settings.sweepClassDefaults then
            world.once(function()
                local function run()
                    if ctx.state.stopped then return end
                    local count = sweepClassDefaults()
                    if count >= 0 then
                        log.info(string.format("%d build object class default(s) stamped", count))
                    end
                end

                if type(ExecuteInGameThreadWithDelay) == "function" then
                    ExecuteInGameThreadWithDelay(settings.sweepDelayMs, run)
                elseif type(ExecuteWithDelay) == "function" then
                    ExecuteWithDelay(settings.sweepDelayMs, function()
                        if type(ExecuteInGameThread) == "function" then
                            ExecuteInGameThread(run)
                        else
                            run()
                        end
                    end)
                else
                    log.warn("no delay primitive; sweeping immediately, which may be early")
                    run()
                end
            end)
        end

        log.info(string.format("overlap %s, slope %s, sink %s%s",
            tostring(settings.spawnableIfOverlapped),
            tostring(settings.slopeAngle),
            tostring(settings.sinkRateByHeight),
            settings.onlyRelaxExisting and " (existing limits only)" or ""))

        return { stamp = stamp, sweep = sweepClassDefaults }
    end,

    teardown = function(ctx)
        -- NotifyOnNewObject cannot be unregistered, so the callback outlives
        -- teardown. The flag makes the old one inert on reload.
        ctx.state.stopped = true
        ctx.log.debug(string.format("torn down after %d instance notification(s)",
            ctx.state.instances))
    end,
}
