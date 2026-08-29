---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/buildzones.lua
  ----------------------
  Clears the prohibited-building zones. Part three of the three-way port of
  caites' "Less Restrictive Building", and the most invasive of the three.

  Two separate things
  -------------------
  1. Limit volumes. PalLimitVolumeBoxComponent and PalLimitVolumeSphereComponent
     carry a LimitFlags bitfield saying what they forbid. Clearing a bit
     removes that prohibition for that volume. bWorldBuildAreaLimit is a
     separate boolean on the same components.

  2. The palbox overlap box. PalBuildObjectInstallStrategyBaseCampPoint holds a
     CannotOverlapAreaBox on its class default, which is why you cannot place a
     palbox up against a structure. Zeroing it removes that restriction.

  Note for anyone reading basecampvisuals: that module deliberately does NOT
  touch CannotOverlapArea, on the grounds that breaking placement to fix a
  visual is a bad trade. This module breaks placement restrictions on purpose,
  which is a different intent, not a contradiction. If you run both, this one
  wins and that is what you asked for.

  Mechanism: UObject and struct scalar writes, the third mechanism again. No
  FName is written anywhere.

  On the flag bits
  ----------------
  EPalLimitVolumeFlag exists in the mappings, and Build and BaseCampArea appear
  in the name table, but the enum's value ordering was NOT verified. The bit
  values below are caites', proven in practice rather than derived from the
  enum. So the names here are labels for known-working bits, not a claim about
  the enum's declaration order. If a future build moves them, the symptom is a
  zone that stays prohibited, not a crash.

  Why this one polls when nothing else in the codebase does
  ---------------------------------------------------------
  The watcher catches volumes constructed after we register. Palworld uses
  World Partition, so volumes stream in and out as you move, and a volume that
  already existed when its cell loaded does not fire a construction event we
  can see. An initial scan plus a periodic rescan is the honest answer. Set
  rescanMs to 0 to scan once and never again, if you would rather not pay it.
]]

-- Bit values from caites' mod, proven in practice. See the header on why
-- these are labels rather than a claim about EPalLimitVolumeFlag's ordering.
local FLAG_BUILD           = 1
local FLAG_BASECAMP_AREA   = 8
local FLAG_WORLD_TREE      = 32

local function isUsable(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    if not ok then return false end
    return valid == true
end

--- Clear one bit from an integer bitfield. Lua 5.1 in UE4SS has no bitops,
--- hence the arithmetic.
local function clearBit(value, bit)
    if math.floor(value / bit) % 2 == 1 then return value - bit end
    return value
end

return {
    service  = false,
    requires = { "worldready" },

    defaults = {
        volumeClasses = {
            "PalLimitVolumeBoxComponent",
            "PalLimitVolumeSphereComponent",
        },

        -- Which prohibitions to lift.
        clearBuildLimit          = true,
        clearBaseCampAreaLimit   = true,
        clearWorldTreeLimit      = true,
        clearWorldBuildAreaLimit = true,

        -- Leave alone any volume owned by a build object. The palbox owns a
        -- volume defining its base area; clearing it too is what lets you
        -- build right against the palbox, so this defaults off.
        skipVolumesOnBuildObjects = false,

        -- Zero the palbox CannotOverlapAreaBox on the install strategy CDO.
        relaxBaseCampPointOverlap = true,
        baseCampPointStrategy =
            "/Script/Pal.Default__PalBuildObjectInstallStrategyBaseCampPoint",

        -- Milliseconds between rescans. 0 scans once and never again.
        rescanMs = 20000,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local world    = ctx.use("worldready")

        ctx.state.stopped  = false
        ctx.state.cleared  = 0
        ctx.state.scans    = 0

        --- True when this volume belongs to a build object.
        local function ownedByBuildObject(component)
            local owned = false
            pcall(function()
                local owner = component:GetOwner()
                owned = isUsable(owner) and owner:IsA("/Script/Pal.PalBuildObject") == true
            end)
            return owned
        end

        --- Lift the configured prohibitions on one volume.
        ---@return boolean changed
        local function clearVolume(component)
            if ctx.state.stopped then return false end
            if not isUsable(component) then return false end
            if settings.skipVolumesOnBuildObjects and ownedByBuildObject(component) then
                return false
            end

            local changed = false
            pcall(function()
                local flags = component.LimitFlags
                if type(flags) == "number" then
                    local updated = flags
                    if settings.clearBuildLimit then
                        updated = clearBit(updated, FLAG_BUILD)
                    end
                    if settings.clearBaseCampAreaLimit then
                        updated = clearBit(updated, FLAG_BASECAMP_AREA)
                    end
                    if settings.clearWorldTreeLimit then
                        updated = clearBit(updated, FLAG_WORLD_TREE)
                    end
                    if updated ~= flags then
                        component.LimitFlags = updated
                        changed = true
                    end
                end

                if settings.clearWorldBuildAreaLimit
                    and component.bWorldBuildAreaLimit == true
                then
                    component.bWorldBuildAreaLimit = false
                    changed = true
                end
            end)

            if changed then ctx.state.cleared = ctx.state.cleared + 1 end
            return changed
        end

        --- Sweep every loaded volume of every configured class.
        ---@return number changed
        local function scanVolumes()
            if ctx.state.stopped then return 0 end
            if type(FindAllOf) ~= "function" then return 0 end

            local total = 0
            for _, className in ipairs(settings.volumeClasses) do
                local ok, components = pcall(FindAllOf, className)
                if ok and type(components) == "table" then
                    for _, component in ipairs(components) do
                        if clearVolume(component) then total = total + 1 end
                    end
                end
            end

            ctx.state.scans = ctx.state.scans + 1
            return total
        end

        --- Zero the palbox overlap box on the install strategy class default.
        local function relaxBaseCampPointOverlap()
            if not settings.relaxBaseCampPointOverlap then return end

            local finder = _G.StaticFindObject
            if type(finder) ~= "function" then
                log.warn("StaticFindObject unavailable; palbox overlap left alone")
                return
            end

            local ok, cdo = pcall(finder, settings.baseCampPointStrategy)
            if not ok or not isUsable(cdo) then
                log.warn("could not resolve the base camp point strategy; palbox "
                    .. "overlap left alone")
                return
            end

            local wrote = pcall(function()
                local box = cdo.CannotOverlapAreaBox
                box.Min.X, box.Min.Y, box.Min.Z = 0, 0, 0
                box.Max.X, box.Max.Y, box.Max.Z = 0, 0, 0
                -- The box carries its own validity flag; a zeroed box that
                -- still says it is valid is still consulted.
                box.IsValid = 0
            end)

            if wrote then
                log.info("palbox overlap box zeroed; palboxes may sit against structures")
            else
                log.error("palbox overlap box write failed")
            end
        end

        -- Volumes constructed after now.
        if type(NotifyOnNewObject) == "function" then
            for _, className in ipairs(settings.volumeClasses) do
                local ok = pcall(NotifyOnNewObject, "/Script/Pal." .. className, clearVolume)
                if not ok then
                    log.warn("could not watch " .. className)
                end
            end
        else
            log.error("NotifyOnNewObject unavailable; relying on scans alone")
        end

        world.once(function()
            relaxBaseCampPointOverlap()

            local function scan(label)
                if ctx.state.stopped then return end
                local changed = scanVolumes()
                -- Only worth a line when something moved. The rescan fires
                -- every 20 seconds forever and would otherwise bury the log.
                if changed > 0 then
                    log.info(string.format("%s: cleared %d volume(s)", label, changed))
                else
                    log.debug(string.format("%s: nothing to clear", label))
                end
            end

            if type(ExecuteInGameThread) == "function" then
                ExecuteInGameThread(function() scan("initial scan") end)
            else
                scan("initial scan")
            end

            if settings.rescanMs > 0 then
                if type(LoopAsync) == "function" then
                    LoopAsync(settings.rescanMs, function()
                        if ctx.state.stopped then return true end
                        if type(ExecuteInGameThread) == "function" then
                            ExecuteInGameThread(function() scan("rescan") end)
                        else
                            scan("rescan")
                        end
                        return false
                    end)
                    log.debug(string.format("rescanning every %dms", settings.rescanMs))
                else
                    log.warn("LoopAsync unavailable; volumes will be scanned once only")
                end
            end
        end)

        return {
            scan        = scanVolumes,
            clearVolume = clearVolume,
            relaxPalbox = relaxBaseCampPointOverlap,
        }
    end,

    teardown = function(ctx)
        -- The watcher and the rescan loop both outlive teardown; the flag
        -- makes them inert rather than leaving two loops running after a
        -- reload. The loop checks it and stops itself on the next tick.
        ctx.state.stopped = true
        ctx.log.debug(string.format("torn down after %d scan(s), %d volume(s) cleared",
            ctx.state.scans, ctx.state.cleared))
    end,
}
