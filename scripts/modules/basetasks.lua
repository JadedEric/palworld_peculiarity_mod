---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/basetasks.lua
  ---------------------
  Clears the build and worker requirements from every base-camp task in
  DT_BaseCampTask. The Lua port of the "NoTaskBaseRequeriments" PalSchema mod.

  That mod uses a wildcard row ("*") to blank, for EVERY task row:
      workerNum       = 0
      BuildObject1..3 = "None",  BuildObjectNum1..3 = 0
  so every base-camp task clears with nothing built and no workers assigned.

  NUMERIC FIELDS ONLY (the same hard-won rule as awakening)
  ---------------------------------------------------------
  Assigning an FName field on a row struct crashes this UE4SS build natively in
  push_nameproperty, and pcall cannot catch a native fault. So we do NOT set
  BuildObject1..3 to "None". We zero their COUNT (BuildObjectNum1..3) and
  workerNum instead. A task that needs 0 of an object and 0 workers is
  satisfied outright: the same result, no FName write. The BuildObject ids stay
  set but are required 0 times.

  On the "never nerf" guard
  -------------------------
  awakening guards against a user typing a number bigger than vanilla. This
  module cannot be misconfigured that way: its only operation is to write 0,
  the floor, so it can only make a task EASIER, never harder. There is nothing
  to guard, and no vanilla export for this table to guard against, so it ships
  no reference data. What it refuses to do is invent numbers: it writes 0, and
  nothing else.

  All rows
  --------
  The wildcard means "every row", so this walks GetRowNames() rather than a
  fixed list. FindRow plus numeric writes is the exact path awakening proved
  safe on this build; ForEachRow would likely work too but is untested here.
]]

return {
    service  = false,
    requires = { "datatables" },

    defaults = {
        -- Logical name the datatables service uses for the base-task table.
        tableName = "basetasks",

        -- Zero workerNum (assigned Pals a task needs).
        clearWorkers = true,

        -- Zero BuildObjectNum1..3 (structures a task needs built).
        clearBuildObjects = true,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local tables   = ctx.use("datatables")

        ctx.state.applications = 0

        local COUNT_FIELDS = { "BuildObjectNum1", "BuildObjectNum2", "BuildObjectNum3" }

        -- Numeric writes only. See the header for why ids are never touched.
        local function clearRow(row)
            if settings.clearWorkers then
                row.workerNum = 0
            end
            if settings.clearBuildObjects then
                for _, field in ipairs(COUNT_FIELDS) do
                    row[field] = 0
                end
            end
        end

        local function apply(dt)
            local gotNames, names = pcall(function() return dt:GetRowNames() end)
            if not gotNames or type(names) ~= "table" then
                log.error("GetRowNames failed or returned no list: " .. tostring(names))
                return
            end

            local applied, failed = 0, 0
            for _, rowName in ipairs(names) do
                local gotRow, row = pcall(function() return dt:FindRow(rowName) end)
                if gotRow and row ~= nil then
                    local ok, err = pcall(clearRow, row)
                    if ok then
                        applied = applied + 1
                    else
                        failed = failed + 1
                        log.error(string.format("%s: write failed (%s)",
                            tostring(rowName), tostring(err)))
                    end
                else
                    failed = failed + 1
                    log.error(string.format("%s: FindRow failed (%s)",
                        tostring(rowName), tostring(row)))
                end
            end

            ctx.state.applications = ctx.state.applications + 1
            log.info(string.format("%d task(s) cleared, %d failed (of %d)",
                applied, failed, #names))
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
