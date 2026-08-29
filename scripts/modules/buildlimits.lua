---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/buildlimits.lua
  -----------------------
  Raises the global building constants on PalGameSetting. Part one of the
  three-way port of caites' "Less Restrictive Building".

    BuildSimulationFoundationFloatingAllowance  how far a foundation may float
    BuildSimulationLeanAngleMax                 max slope, vanilla 30
    BuildingMaxZ                                build ceiling, vanilla 80000
    PlayerRecord_BuildingObjectMaxNum           object cap per player record

  This is the second write mechanism (see the README) and it goes through the
  gamesettings service, so every name is validated against the live class
  before it is written. A constant renamed by a patch produces an honest
  "unknown property" rather than a silent no-op, which matters more here than
  anywhere else because PalGameSetting cannot be read back.

  Applied twice, on purpose
  -------------------------
  The reference mod applies these at ClientRestart. This module applies them
  when gamesettings acquires the object, which is considerably earlier, and
  AGAIN on every world entry when worldready is available.

  That is deliberate rather than sloppy. We cannot read PalGameSetting back,
  so we cannot tell whether an early write survived world load, and a value
  that is silently reset would look exactly like a value that was never
  written. Writing a scalar twice costs nothing and is idempotent, so the
  module covers both timings rather than betting on one. worldready is
  optional, so the module still works, on the early timing alone, if it is
  unavailable.

  Only the first pass reports at INFO. Later passes drop to DEBUG, because
  this fires on every world entry and a repeated summary would bury whatever
  else you were reading.

  No never-narrow guard, and why
  ------------------------------
  optionlimits and awakening refuse a value worse than vanilla by comparing
  against committed reference data. That is impossible here. PalGameSetting
  reads return an opaque wrapper for ANY name, so the module cannot discover a
  baseline the way pouchslots does, and there is no honest export to ship
  either. So these values are applied as given. They are all wideners by
  intent, but nothing verifies that, and this comment is the only warning you
  get. Vanilla for two of them is recorded above, from caites' own notes.

  The water building item (OPT-IN PROBE, default off)
  ---------------------------------------------------
  The original also sets WaterBuildingAllowItemId, the item you must carry to
  build over water, defaulting it to a cheap stand-in like Wood. That field is
  a PalDataTableRowName_ItemData struct and the write is:

      object.WaterBuildingAllowItemId.Key = FName("Wood")

  which is an FName write into a struct field, the exact operation the README
  says is impossible on this build. But look closely at what actually crashed:
  awakening assigned a raw Lua STRING (row.Material1_Id = "None"), and
  craftables passed strings inside a table to AddRow. Neither ever tried an
  FName object built by FName(). caites' mod ships this at version 1.6, which
  is weak evidence that the FName() route survives where a string does not.

  Weak evidence is not proof, and a native fault is not catchable, so this is
  off by default and announced at INFO immediately before it runs. If the game
  dies, that log line is the answer and the README's "by any route" claim
  needs narrowing to "by raw string". If it survives, that is a genuine
  extension of what Lua can do here, and craftables deserves another look.

  Set waterBuildingItem to "" (the default) to leave the field alone. Test it
  on its own run: turning it on at the same time as anything else makes a
  crash impossible to attribute.
]]

return {
    service  = false,
    requires = { "gamesettings" },
    optional = { "worldready" },

    defaults = {
        -- Name -> value, written through the validated gamesettings.set().
        -- Empty means touch nothing; the real values live in settings.lua,
        -- as with optionlimits.limits.
        limits = {},

        -- Re-apply on every world entry as well as on acquire. Needs
        -- worldready; harmless when it is unavailable. See the header.
        reapplyOnWorldEntry = true,

        -- OPT-IN PROBE. "" leaves the field alone. Any other value attempts
        -- an FName write into a struct: see the header before turning it on.
        waterBuildingItem = "",
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local gs       = ctx.use("gamesettings")

        ctx.state.applications = 0
        ctx.state.probed       = false

        local function applyLimits(reason)
            local names = {}
            for name in pairs(settings.limits) do table.insert(names, name) end
            table.sort(names)

            if #names == 0 then
                log.warn("no limits configured; nothing to raise")
                return
            end

            local applied, refused = 0, 0
            for _, name in ipairs(names) do
                local ok, why = gs.set(name, settings.limits[name])
                if ok then
                    applied = applied + 1
                    log.trace(string.format("%s -> %s", name, tostring(settings.limits[name])))
                else
                    refused = refused + 1
                    -- Always an error, on every pass. A name that stops
                    -- resolving after a patch is exactly what this module
                    -- exists to surface, and hiding the repeat would hide it.
                    log.error(string.format("%s refused: %s", name, tostring(why)))
                end
            end

            ctx.state.applications = ctx.state.applications + 1

            local summary = string.format("%s: %d raised, %d refused (of %d configured)",
                tostring(reason), applied, refused, #names)

            -- First pass is news. The rest are housekeeping.
            if ctx.state.applications == 1 or refused > 0 then
                log.info(summary)
            else
                log.debug(summary)
            end
        end

        --- The probe. Everything about this is deliberately loud, and it runs
        --- at most once per session: a second attempt tells us nothing the
        --- first did not, and doubles the chance of finding a bad moment.
        local function applyWaterItem()
            local id = settings.waterBuildingItem
            if id == "" or ctx.state.probed then return end
            ctx.state.probed = true

            if type(FName) ~= "function" then
                log.error("waterBuildingItem set but FName() is unavailable in this "
                    .. "UE4SS build; skipping")
                return
            end

            local object = gs.get()
            if object == nil then
                log.warn("waterBuildingItem set but no game setting object yet; skipping")
                ctx.state.probed = false   -- let a later pass try again
                return
            end

            -- Flushed before the risky call on purpose. A native fault kills
            -- the process without a traceback, so this line is the evidence.
            log.info(string.format(
                "attempting FName write: WaterBuildingAllowItemId.Key = FName(%q). "
                .. "This is the operation the README says is impossible. If the game "
                .. "dies here, that is the answer.", id))

            local ok, err = pcall(function()
                object.WaterBuildingAllowItemId.Key = FName(id)
            end)

            if ok then
                -- Survived. Worth stating plainly: a real finding, not a
                -- routine success. It is NOT proof the value took, only that
                -- the write did not fault.
                log.info(string.format(
                    "FName write SURVIVED (item %q). The README's 'by any route' "
                    .. "claim needs narrowing to raw strings; revisit craftables.", id))
            else
                log.error(string.format("FName write failed at Lua level: %s", tostring(err)))
            end
        end

        local function applyAll(reason)
            local ok, err = pcall(applyLimits, reason)
            if not ok then log.error("apply failed: " .. tostring(err)) end

            local okWater, errWater = pcall(applyWaterItem)
            if not okWater then
                log.error("water item failed: " .. tostring(errWater))
            end
        end

        gs.onReady(function()
            applyAll("game settings acquired")
        end)

        if settings.reapplyOnWorldEntry and ctx.has("worldready") then
            ctx.use("worldready").onReady(function(entry)
                applyAll(string.format("world entry %d", entry))
            end)
        elseif settings.reapplyOnWorldEntry then
            log.debug("worldready unavailable; applying on acquire only")
        end

        return { apply = applyLimits, applyWaterItem = applyWaterItem }
    end,
}
