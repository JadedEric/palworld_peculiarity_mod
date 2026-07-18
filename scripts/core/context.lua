---@diagnostic disable: undefined-global
--[[
  core/context.lua
  ----------------
  Builds the single argument every unit's setup() receives.

  A context is deliberately narrow. A unit sees:
    ctx.name      its own name
    ctx.log       a logger already scoped to it
    ctx.settings  its own reconciled settings slice, and nothing else
    ctx.state     a table it owns, for runtime data
    ctx.use(name) resolve a dependency it declared in `requires`

  ctx.use() only resolves names the unit actually declared. Reaching for an
  undeclared dependency is an error rather than a silent success, so the
  declared graph stays honest and the load order stays derivable.
]]

local context = {}

--- @param unit table       the unit definition
--- @param resolved table    map of name -> instance, limited to declared requires
--- @param unitSettings table
--- @param log table
--- @return table
function context.build(unit, resolved, unitSettings, log)
    local state = {}

    local ctx = {
        name     = unit.name,
        log      = log,
        settings = unitSettings,
        state    = state,
    }

    function ctx.use(name)
        local instance = resolved[name]
        if instance == nil then
            error(string.format(
                "'%s' asked for '%s' but did not declare it in requires",
                unit.name, tostring(name)), 2)
        end
        return instance
    end

    --- True when a declared optional dependency actually loaded.
    function ctx.has(name)
        return resolved[name] ~= nil
    end

    return ctx
end

return context