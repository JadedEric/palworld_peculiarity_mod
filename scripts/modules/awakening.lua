---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/awakening.lua
  ---------------------
  Discounts the nine Pal awakening recipes in DT_ItemRecipeDataTable_Common.

  Vanilla asks, for each of the nine elements, for 50 of the element-matched
  gem (PalAwakening_Material_<X>, an EXISTING item id) plus 10
  WorldTreeHolyWater, at 30000 work. This module rewrites those rows to a
  cheaper cost you set in settings.lua, by editing the live DataTable through
  the datatables service (the fourth write mechanism; see the README).

  The reference mod this pattern comes from keeps Material1_Id and cuts its
  count to 1, blanking materials 2..5. This module reaches the same bench
  result, but as a DOCUMENTED discount against known vanilla values rather than
  a bare set of numbers.

  HARD-WON: numeric fields only
  -----------------------------
  This build's UE4SS (RE-UE4SS bundled with PalSchema) crashes the game
  natively in push_nameproperty the instant you ASSIGN an FName field on a
  DataTable row struct (Material*_Id, e.g. setting it to "None"). It is a
  native access violation, so the pcall around the write cannot catch it: the
  game is simply gone.

  So this module writes NUMERIC fields only. To remove the holy water it zeroes
  Material2_Count rather than setting Material2_Id to "None": the recipe then
  needs 0 of it, which is the same thing at the bench, with no FName write. The
  ingredient id stays WorldTreeHolyWater; a craft screen may show it at x0
  rather than hiding it, a cosmetic price for not crashing.

  One rule this module will not break, inherited from optionlimits:

    It never inflates. A gem count above vanilla's 50, or a work amount above
    vanilla's 30000, is treated as a configuration error, reported, and
    skipped. Discounting awakening is the point; quietly making it MORE
    expensive is a bug that surfaces later as "why does this cost more than the
    wiki says". Set allowIncrease = true only if you genuinely mean to.

  The vanilla numbers come from data/vanilla_awakening_recipes.lua, so the
  guard has something honest to compare against and can notice a build where a
  row was renamed out from under us.
]]

local VANILLA = require("data/vanilla_awakening_recipes")

--- Verify a requested cost against vanilla. Returns ok, reason.
--- A discount is fine; an increase is refused unless explicitly allowed.
local function checkDiscount(vanilla, gemCount, workAmount, allowIncrease)
    if allowIncrease then return true, nil end

    if gemCount ~= nil and gemCount > vanilla.gemCount then
        return false, string.format("gem count %s is above vanilla %s",
            tostring(gemCount), tostring(vanilla.gemCount))
    end
    if workAmount ~= nil and workAmount > vanilla.work then
        return false, string.format("work %s is above vanilla %s",
            tostring(workAmount), tostring(vanilla.work))
    end
    return true, nil
end

--- Apply the discount to one recipe row. Every step guarded: one renamed row
--- after a patch must not take the other eight down with it.
---@return string outcome  applied | skipped | missing | failed
local function applyRow(dt, rowName, vanilla, s, log)
    local ok, reason = checkDiscount(vanilla, s.gemCount, s.workAmount, s.allowIncrease)
    if not ok then
        log.error(string.format("%s refused: %s", rowName, reason))
        return "skipped"
    end

    local gotRow, row = pcall(function() return dt:FindRow(rowName) end)
    if not gotRow then
        log.error(string.format("%s: FindRow failed (%s)", rowName, tostring(row)))
        return "failed"
    end
    if row == nil then
        log.warn(string.format("%s: no such row on this build; skipped", rowName))
        return "missing"
    end

    -- NUMERIC FIELDS ONLY. Assigning an FName field here (Material*_Id) crashes
    -- the game natively on this build; see the header. The holy water is
    -- removed by zeroing its count, not by blanking its id. We also do not read
    -- Material1_Id back: FindRow already identified the row by name, so a gem-id
    -- check would only add an FName touch for no real gain.
    local wrote, err = pcall(function()
        row.Material1_Count = s.gemCount
        if not s.keepHolyWater then
            row.Material2_Count = 0
        end
        row.WorkAmount = s.workAmount
    end)
    if not wrote then
        log.error(string.format("%s: write failed (%s)", rowName, tostring(err)))
        return "failed"
    end

    log.trace(string.format("%s -> gem x%s, holyWater %s, work %s",
        rowName, tostring(s.gemCount),
        s.keepHolyWater and "kept" or "zeroed",
        tostring(s.workAmount)))

    return "applied"
end

return {
    service  = false,
    requires = { "datatables" },

    defaults = {
        -- Logical name the datatables service uses for the recipe table.
        tableName = "itemrecipes",

        -- Off, an increase is reported as an error and skipped. Set true only
        -- if you genuinely want a recipe more expensive than vanilla.
        allowIncrease = false,

        -- Element gem kept per recipe. Vanilla is 50.
        gemCount = 1,

        -- Keep the 10 WorldTreeHolyWater (true) or blank it like the
        -- reference mod (false).
        keepHolyWater = false,

        -- Work per craft. Vanilla is 30000; left here it is written back
        -- unchanged. Lower it to discount the craft time. Above vanilla is
        -- refused unless allowIncrease is on. (A nil default would be dropped
        -- by the settings reconciler and the key rejected, so it is a real
        -- number.)
        workAmount = 30000,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local tables   = ctx.use("datatables")

        ctx.state.applications = 0

        local function apply(dt)
            local counts = { applied = 0, skipped = 0, missing = 0, failed = 0 }

            -- Sorted for a stable, readable log.
            local names = {}
            for rowName in pairs(VANILLA) do table.insert(names, rowName) end
            table.sort(names)

            for _, rowName in ipairs(names) do
                local outcome = applyRow(dt, rowName, VANILLA[rowName], settings, log)
                counts[outcome] = counts[outcome] + 1
            end

            ctx.state.applications = ctx.state.applications + 1

            log.info(string.format(
                "%d discounted, %d refused, %d absent, %d failed (of %d recipes)",
                counts.applied, counts.skipped, counts.missing, counts.failed, #names))
        end

        tables.onReady(settings.tableName, function(dt)
            local ok, err = pcall(apply, dt)
            if not ok then
                log.error("apply failed: " .. tostring(err))
            end
        end)

        return { apply = apply }
    end,
}
