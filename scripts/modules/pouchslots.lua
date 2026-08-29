---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/pouchslots.lua
  ----------------------
  Widens the four inventory pouches. The Lua port of the "More Pouch Slots"
  PalSchema mod, whose entire content is:

      { "AdditionalInventory_001": { "FloatValue1": 6 }, ... }

  Two surfaces, and only one of them counts
  -----------------------------------------
  The obvious target is DT_ItemDataTable_Common, and it is a trap. A run with
  verifyWrites on established three things:

    * vanilla FloatValue1 is 3.0 on all four rows, matching the observed +3
      slots per pouch exactly, so FloatValue1 IS the field. Not a wrong-field
      problem.
    * the write lands and holds: it reads back as 6.0 / 6.0 / 12.0 / 12.0.
      That also made it the first VERIFIED DataTable write in the codebase,
      which retroactively confirms awakening and basetasks.
    * forcing a fresh write after the world loaded still changed nothing in
      game, so it was not a timing problem a re-apply could solve.

  The edit was correct and the game simply never read it. probe then found
  where it does read:

      DA_StaticItemDataAsset            PalStaticItemDataAsset
        StaticItemDataMap               MapProperty
          -> PalStaticItemDataBase      declaring FloatValue1 and ID

  The asset is a cache of the table, built at load, and gameplay consults the
  cache. So this module writes BOTH:

    writeStaticData  the cached UObjects, via the staticitemdata service.
                     This is the one that changes the game. Plain UObject
                     scalar writes, the same mechanism basecamps uses on
                     AreaRange.
    writeDataTable   the DataTable rows, as before. Proven not to drive the
                     slot count, but we know only that the SLOT CALCULATION
                     ignores the table, not that nothing reads it. Keeping the
                     two in agreement costs one write and avoids leaving the
                     source disagreeing with the cache.

  CONFIRMED in game: 42 base slots plus 6/6/12/12 gives 78, on both a loaded
  save and a fresh character. The service indexed 2466 objects to 2466 ids
  with none unnamed, in about 11ms, so the one-property-per-object scan the
  README warns about is cheap here as well as safe.

  Save safety: like the DataTable edit, this is an in-memory write to a loaded
  asset. It is NOT save data, so it re-applies each launch and never needs
  undoing. Untested, though, is whether the resulting container SIZE is
  persisted in the save. If you ever remove this mod, empty the extra slots
  first rather than assume the game hands them back gracefully.

  This is a second boundary with PalSchema, and unlike the FName one it is
  about WHEN rather than WHAT: a DataTable edit is only as good as whether the
  game still reads that table afterwards. It splits by table, not by write.
  DT_ItemRecipeDataTable_Common and DT_BaseCampTask are consulted when a bench
  or a task is evaluated, so awakening and basetasks work on the table alone.
  DT_ItemDataTable_Common is cached, so this module needs the cache too.

  Nothing here writes an FName. Both surfaces take a number, and the item id
  is only ever read, which keeps this on the safe side of the craftables line.

  Where the vanilla baseline comes from
  -------------------------------------
  optionlimits and awakening guard against a bad value by comparing against
  committed reference data. There was no honest export of these four numbers
  to commit, so this module DISCOVERS the baseline: the first time it sees a
  row or an object it reads the field and caches it, exactly as basecampvisuals
  caches a component's original scale before scaling it. That is how vanilla
  3.0 came to be known at all: measured, not guessed.

  The cache does two jobs:

    * it is the never-reduce guard's reference, so a value below vanilla is
      refused and reported rather than quietly shrinking your pouches; and
    * it survives a Peculiarity.reload(). Both surfaces stay patched in
      memory, so on a second pass the CURRENT value is already the modded one.
      Guarding against current rather than original would refuse every
      subsequent lowering, which looks exactly like a broken setting.

  Each surface keeps its own baseline, because they are independent copies and
  conflating them would hide a disagreement between the two.

  It only touches ids you list. Anything absent from settings keeps its vanilla
  value, so the module cannot affect an item you did not ask about.
]]

--- Read a numeric field, or nil when it does not come back as a plain number.
local function readNumber(holder, field)
    local ok, value = pcall(function() return holder[field] end)
    if ok and type(value) == "number" then return value end
    return nil
end

--- Check a requested value against a discovered baseline.
---@return boolean ok, string|nil reason
local function checkWidening(wanted, vanilla, allowReduction)
    if type(wanted) ~= "number" then
        return false, string.format("slot count must be a number, got %s", type(wanted))
    end
    if vanilla == nil or allowReduction then return true, nil end
    if wanted < vanilla then
        return false, string.format("%s is below vanilla %s",
            tostring(wanted), tostring(vanilla))
    end
    return true, nil
end

--- Capture a baseline once per id per surface, warning once if the field will
--- not read back as a number so the guard's absence is never silent.
local function baselineFor(holder, id, field, store, state, log)
    local vanilla = store[id]
    if vanilla ~= nil then return vanilla end

    vanilla = readNumber(holder, field)
    if vanilla == nil then
        if not state.warnedUnreadable then
            state.warnedUnreadable = true
            log.warn(string.format(
                "%s does not read back as a number on this build; applying "
                .. "without the never-reduce guard", field))
        end
        return nil
    end

    store[id] = vanilla
    return vanilla
end

--- Write one numeric field, with an optional read-back.
---@return string outcome  applied | unchanged | failed
local function writeValue(holder, label, field, wanted, vanilla, force, verify, log)
    local current = readNumber(holder, field)
    if not force and current ~= nil and current == wanted then
        -- Say so. Silence here reads exactly like a successful write, which is
        -- how a no-op configuration hides itself for a round of testing.
        log.debug(string.format("%s: %s already %s; no write",
            label, field, tostring(wanted)))
        return "unchanged"
    end

    local wrote, err = pcall(function() holder[field] = wanted end)
    if not wrote then
        log.error(string.format("%s: write failed (%s)", label, tostring(err)))
        return "failed"
    end

    if verify then
        local after = readNumber(holder, field)
        log.info(string.format("%s: %s vanilla %s -> wrote %s -> reads %s%s",
            label, field,
            vanilla ~= nil and tostring(vanilla) or "unreadable",
            tostring(wanted),
            after ~= nil and tostring(after) or "unreadable",
            (after ~= nil and after ~= wanted) and "   MISMATCH" or ""))
    else
        log.trace(string.format("%s -> %s %s", label, field, tostring(wanted)))
    end

    return "applied"
end

return {
    service  = false,
    requires = { "datatables", "staticitemdata" },

    defaults = {
        -- Logical name the datatables service uses for the item table.
        tableName = "itemdata",

        -- The numeric field carrying a pouch's extra slot count. Confirmed:
        -- vanilla 3.0 matches the observed +3 per pouch. It is spelled the
        -- same on the DataTable row and on the cached object.
        field = "FloatValue1",

        -- Which surfaces to write. staticData is the one that changes the
        -- game; dataTable keeps the source in agreement with the cache.
        writeStaticData = true,
        writeDataTable  = true,

        -- Set true only if you genuinely want a pouch smaller than vanilla.
        -- Off, a reduction is reported as an error and skipped.
        allowReduction = false,

        -- Item id -> slot count. Empty means touch nothing; the real values
        -- live in settings.lua, as with optionlimits.limits.
        slots = {},

        -- Read each field back after writing it and log vanilla -> wrote ->
        -- reads. This is the basecamp readback pattern, and it is what proved
        -- the DataTable write was landing and being ignored.
        verifyWrites = false,

        -- Key that force-writes every id again, ignoring "already at target".
        -- Forcing is the point: a plain re-apply short-circuits and proves
        -- nothing. "" disables.
        reapplyKey = "",
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local tables   = ctx.use("datatables")
        local items    = ctx.use("staticitemdata")

        ctx.state.applications  = 0
        ctx.state.vanillaTable  = {}   -- id -> value as first seen on the row
        ctx.state.vanillaStatic = {}   -- id -> value as first seen on the object

        local function idsToApply()
            local names = {}
            for id in pairs(settings.slots) do table.insert(names, id) end
            table.sort(names)
            return names
        end

        -- == The cached objects: the surface that actually changes the game ==
        local function applyStatic(force)
            local counts = { applied = 0, unchanged = 0, refused = 0, missing = 0, failed = 0 }

            for _, id in ipairs(idsToApply()) do
                local wanted  = settings.slots[id]
                local objects = items.get(id)

                if objects == nil or #objects == 0 then
                    log.warn(string.format("%s: no cached item data object; skipped", id))
                    counts.missing = counts.missing + 1
                else
                    -- Baseline from the first object; they are copies of one
                    -- another, so one reading is enough to guard against.
                    local vanilla = baselineFor(objects[1], id, settings.field,
                        ctx.state.vanillaStatic, ctx.state, log)

                    local ok, reason = checkWidening(wanted, vanilla, settings.allowReduction)
                    if not ok then
                        log.error(string.format("%s refused: %s", id, reason))
                        counts.refused = counts.refused + 1
                    else
                        -- Every object claiming this id, not just the first:
                        -- picking one and hoping it is the live one is how you
                        -- get a fix that works on some launches.
                        local worst = "unchanged"
                        for n, object in ipairs(objects) do
                            local label = (#objects > 1)
                                and string.format("%s[%d]", id, n) or id
                            local outcome = writeValue(object, label, settings.field,
                                wanted, vanilla, force, settings.verifyWrites, log)
                            if outcome == "failed" then
                                worst = "failed"
                            elseif outcome == "applied" and worst ~= "failed" then
                                worst = "applied"
                            end
                        end
                        counts[worst] = counts[worst] + 1
                    end
                end
            end

            log.info(string.format(
                "static item data: %d widened, %d unchanged, %d refused, %d absent, %d failed",
                counts.applied, counts.unchanged, counts.refused,
                counts.missing, counts.failed))
        end

        -- == The DataTable: kept in agreement, does not drive the slot count ==
        local function applyTable(dt, force)
            local counts = { applied = 0, unchanged = 0, refused = 0, missing = 0, failed = 0 }

            for _, id in ipairs(idsToApply()) do
                local wanted = settings.slots[id]

                local gotRow, row = pcall(function() return dt:FindRow(id) end)
                if not gotRow then
                    log.error(string.format("%s: FindRow failed (%s)", id, tostring(row)))
                    counts.failed = counts.failed + 1
                elseif row == nil then
                    log.warn(string.format("%s: no such row on this build; skipped", id))
                    counts.missing = counts.missing + 1
                else
                    local vanilla = baselineFor(row, id, settings.field,
                        ctx.state.vanillaTable, ctx.state, log)

                    local ok, reason = checkWidening(wanted, vanilla, settings.allowReduction)
                    if not ok then
                        log.error(string.format("%s refused: %s", id, reason))
                        counts.refused = counts.refused + 1
                    else
                        local outcome = writeValue(row, id, settings.field, wanted,
                            vanilla, force, settings.verifyWrites, log)
                        counts[outcome] = counts[outcome] + 1
                    end
                end
            end

            log.info(string.format(
                "data table: %d widened, %d unchanged, %d refused, %d absent, %d failed",
                counts.applied, counts.unchanged, counts.refused,
                counts.missing, counts.failed))
        end

        local function apply(force)
            if #idsToApply() == 0 then
                log.warn("no pouches configured; nothing to widen")
                return
            end

            ctx.state.applications = ctx.state.applications + 1

            if settings.writeStaticData then
                local ok, err = pcall(applyStatic, force == true)
                if not ok then log.error("static item data pass failed: " .. tostring(err)) end
            end

            if settings.writeDataTable then
                local dt = tables.get(settings.tableName)
                if dt == nil then
                    log.debug(string.format("'%s' not acquired yet; table pass deferred",
                        settings.tableName))
                else
                    local ok, err = pcall(applyTable, dt, force == true)
                    if not ok then log.error("data table pass failed: " .. tostring(err)) end
                end
            end
        end

        -- The cached objects exist from launch, but the table arrives via the
        -- service, so run once when it lands. When the table pass is off, the
        -- static pass still needs a trigger, so ask for one either way.
        tables.onReady(settings.tableName, function()
            local ok, err = pcall(apply, false)
            if not ok then log.error("apply failed: " .. tostring(err)) end
        end)

        if settings.reapplyKey ~= "" then
            if type(RegisterKeyBind) == "function" and type(Key) == "table"
                and Key[settings.reapplyKey] then
                local bound = pcall(RegisterKeyBind, Key[settings.reapplyKey], function()
                    if type(ExecuteInGameThread) == "function" then
                        ExecuteInGameThread(function()
                            log.info("reapply (keybind): forcing a fresh write")
                            apply(true)
                        end)
                    else
                        apply(true)
                    end
                end)
                if bound then
                    log.info(string.format("press %s in game to force a re-apply",
                        settings.reapplyKey))
                else
                    log.warn("could not bind " .. settings.reapplyKey)
                end
            else
                log.warn("keybind unavailable for " .. tostring(settings.reapplyKey))
            end
        end

        return { apply = apply }
    end,
}
