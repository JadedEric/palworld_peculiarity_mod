---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/craftables.lua
  ----------------------
  EXPERIMENTAL. Lua port attempt of the "CraftAncientCoreAndHolyWater" PalSchema
  mod: make WorldTreeHolyWater, PalFluid and the Ancient Core craftable.

  Why experimental, and shipped OFF
  ---------------------------------
  Every part needs a write this build is NOT known to survive, unlike
  awakening/basetasks which only zeroed numeric counts:

    addRecipes   PROVEN FATAL. ADD rows (AddRow) whose Material ids are FNames.
                 AddRow runs convert_lua_table_to_struct, which calls
                 push_nameproperty per FName field and faults at the same 0x70
                 address a struct __newindex FName write does. Two independent
                 crash sites, one cause: Lua cannot write FName on this build.
                 So addRecipes now REFUSES instead of calling AddRow.
    fixItems     Write TypeB, an EPalItemTypeB enum, by name. Still untested; a
                 distinct code path (enum, not FName), kept live for anyone
                 curious whether enum writes survive. Moot for this mod, since
                 without recipes there is nothing to categorise.
    patchBenches Append an enum into a nested struct array on a Blueprint
                 object. Least certain of the three, and likewise moot here.

  A bad write here is a NATIVE crash that pcall cannot catch. So this module
  ships disabled, and every part is its own toggle, all default false. The way
  to use it is to LEARN, not to trust:

    1. Set craftables.enabled = true and turn on exactly ONE part.
    2. Launch. Each risky op logs "attempting ..." at INFO BEFORE it runs, so
       if the game dies, the last line in the log names the operation that
       killed it.
    3. If it survives, note it; turn on the next part. If it crashes, that part
       stays on PalSchema and we have a precise reason.

  patchBenches needs live bench objects, so besides running when the module
  loads it is also callable from the UE4SS console while stood at a bench:
      Peculiarity.get("craftables").patchBenches()

  Nothing here is a documented-safe pattern. Parts that prove stable graduate
  into the README; parts that crash do not.
]]

local DATA = require("data/craftable_recipes")

local function sortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

return {
    service  = false,
    requires = { "datatables" },

    defaults = {
        recipeTable = "itemrecipes",   -- logical name in datatables.paths
        itemTable   = "itemdata",      -- logical name in datatables.paths

        addRecipes   = false,  -- Part 1
        fixItems     = false,  -- Part 2
        patchBenches = false,  -- Part 3
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local tables   = ctx.use("datatables")

        ctx.state.stopped = false

        -- Part 1: PROVEN FATAL, kept as a guard rather than an action. --
        -- AddRow(name, luaTable) runs convert_lua_table_to_struct, which calls
        -- push_nameproperty for each FName field (Product_Id, Material*_Id) and
        -- faults exactly as a struct __newindex FName write does. So this does
        -- NOT call AddRow: it refuses and says why. Adding rows needs PalSchema.
        local function addRecipes(_dt)
            log.error("addRecipes refused: adding rows needs FName writes "
                .. "(AddRow -> convert_lua_table_to_struct -> push_nameproperty), "
                .. "proven to crash this UE4SS build. This part stays on PalSchema.")
        end

        -- Part 2: set TypeB (enum) and Rank (int) on the three items. -----
        local function fixItems(dt)
            local applied, failed = 0, 0
            for _, name in ipairs(sortedKeys(DATA.itemFixes)) do
                local fix = DATA.itemFixes[name]
                local gotRow, row = pcall(function() return dt:FindRow(name) end)
                if not gotRow or row == nil then
                    failed = failed + 1
                    log.error(string.format("fixItems: row %s not found (%s)",
                        name, tostring(row)))
                else
                    local rowOk = true
                    if fix.Rank ~= nil then
                        log.info("attempting Rank write (int): " .. name)
                        local ok, err = pcall(function() row.Rank = fix.Rank end)
                        if not ok then
                            rowOk = false
                            log.error(string.format("Rank write failed: %s (%s)", name, tostring(err)))
                        end
                    end
                    if fix.TypeB ~= nil then
                        -- Forensic: enum-by-name is the risky one here.
                        log.info("attempting TypeB write (enum): " .. name)
                        local ok, err = pcall(function() row.TypeB = fix.TypeB end)
                        if not ok then
                            rowOk = false
                            log.error(string.format("TypeB write failed: %s (%s)", name, tostring(err)))
                        end
                    end
                    if rowOk then applied = applied + 1 else failed = failed + 1 end
                end
            end
            log.info(string.format("itemFixes: %d ok, %d failed", applied, failed))
        end

        -- Part 3: append the holy-water type to each bench's filter. ------
        -- Best effort against live instances; needs FindAllOf. Runs at load
        -- (usually finds nothing then) and again on demand from the console.
        local function patchBenches()
            if type(FindAllOf) ~= "function" then
                log.warn("patchBenches: FindAllOf unavailable; cannot reach benches")
                return
            end
            local enumName = DATA.workbenchEnum:match("::([%w_]+)$") or DATA.workbenchEnum
            local touched, failed, missing = 0, 0, 0
            for _, className in ipairs(DATA.workbenches) do
                local ok, instances = pcall(FindAllOf, className)
                if not ok or type(instances) ~= "table" or #instances == 0 then
                    missing = missing + 1
                    log.warn(string.format("patchBenches: no live '%s' yet "
                        .. "(place/approach one and re-run from the console)", className))
                else
                    for _, obj in ipairs(instances) do
                        log.info("attempting filter append on " .. className)
                        local ok2, err = pcall(function()
                            local items = obj.ItemConverterParameter.TargetTypesB.Items
                            local n = (type(items.GetArrayNum) == "function")
                                and items:GetArrayNum() or #items
                            items[n + 1] = enumName
                        end)
                        if ok2 then
                            touched = touched + 1
                            log.info("filter append ok: " .. className)
                        else
                            failed = failed + 1
                            log.error(string.format("filter append failed: %s (%s)",
                                className, tostring(err)))
                        end
                    end
                end
            end
            log.info(string.format("benches: %d touched, %d failed, %d missing",
                touched, failed, missing))
        end

        -- Wire up the enabled parts. -------------------------------------
        if settings.addRecipes then
            tables.onReady(settings.recipeTable, function(dt)
                if ctx.state.stopped then return end
                local ok, err = pcall(addRecipes, dt)
                if not ok then log.error("addRecipes crashed at Lua level: " .. tostring(err)) end
            end)
        end

        if settings.fixItems then
            tables.onReady(settings.itemTable, function(dt)
                if ctx.state.stopped then return end
                local ok, err = pcall(fixItems, dt)
                if not ok then log.error("fixItems crashed at Lua level: " .. tostring(err)) end
            end)
        end

        if settings.patchBenches then
            local ok, err = pcall(patchBenches)
            if not ok then log.error("patchBenches crashed at Lua level: " .. tostring(err)) end
        end

        if not (settings.addRecipes or settings.fixItems or settings.patchBenches) then
            log.info("enabled but every part is off; turn on one part to test it")
        end

        -- Exposed so patchBenches can be re-run from the console in a base.
        return {
            addRecipes   = addRecipes,
            fixItems     = fixItems,
            patchBenches = patchBenches,
        }
    end,

    teardown = function(ctx)
        ctx.state.stopped = true
    end,
}
