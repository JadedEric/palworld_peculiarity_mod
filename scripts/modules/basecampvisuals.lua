---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/basecampvisuals.lua
  ---------------------------
  Makes the blue ring agree with the actual base radius.

  Cosmetic, but not pointless: once basecamp widens the real range, the
  vanilla-sized ring actively misleads. You place things by eye against a
  circle that no longer means anything.

  What this touches
  -----------------
  AreaRange and AreaRange1 on the Palbox, both StaticMeshComponent (probed,
  not assumed). Two near-identical meshes, presumably to avoid z-fighting.
  Scaled on X and Y only: scaling Z would turn the ring into a column.

  Plus palboxAreaRange on PalUIInsideBaseCampCanvas, a plain float.

  Deliberately NOT touched yet: BuildWorkableBounds and CannotOverlapArea,
  both BoxComponent. Those names sound functional rather than decorative, and
  breaking placement to fix a visual would be a poor trade. Separate rung.

  Where the target comes from
  ---------------------------
  Read back from AreaRange on PalBaseCampModel, which is what basecamp wrote.
  Recomputing it from level here would be a second source of truth that could
  silently drift from the first.

  Compounding
  -----------
  Each component's original scale is captured the first time it is seen and
  cached by object name. Without that, applying twice would square the factor
  and you would get a ring four times too big.
]]

local VANILLA_RANGE = 3500.0

local function isUsable(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    if not ok then return false end
    return valid == true
end

local function nameOf(object)
    local ok, name = pcall(function() return object:GetFullName() end)
    return ok and tostring(name) or nil
end

local function readNumber(object, field)
    local ok, value = pcall(function() return object[field] end)
    if ok and type(value) == "number" then return value end
    return nil
end

--- Read a component's current scale as a plain table.
local function readScale(component)
    for _, method in ipairs({ "GetRelativeScale3D", "K2_GetComponentScale" }) do
        local ok, value = pcall(function() return component[method](component) end)
        if ok and type(value) == "table" then
            local x, y, z = tonumber(value.X), tonumber(value.Y), tonumber(value.Z)
            if x and y and z then
                return { X = x, Y = y, Z = z }
            end
        end
    end
    return nil
end

local function writeScale(component, scale)
    for _, method in ipairs({ "SetRelativeScale3D", "SetWorldScale3D" }) do
        local ok = pcall(function() component[method](component, scale) end)
        if ok then return true, method end
    end
    return false, nil
end

return {
    service  = false,
    requires = { "basecamps" },

    defaults = {
        -- Ring meshes on the Palbox. Both StaticMeshComponent.
        ringComponents = { "AreaRange", "AreaRange1" },

        -- Classes carrying those components.
        palboxClasses = { "BP_BuildObject_PalBoxV2_C" },

        -- Scale Z along with X and Y. Off: the ring is a flat disc and
        -- stretching it vertically just makes a cylinder.
        scaleZ = false,

        -- Also update the in-base UI radius (a float, not a component).
        updateUI      = true,
        uiClasses     = { "PalUIInsideBaseCampCanvas" },
        uiField       = "palboxAreaRange",

        -- Radius the meshes are authored for. The scale factor is
        -- target / vanillaRange.
        vanillaRange = VANILLA_RANGE,

        -- Skip a rescale when the factor has moved less than this.
        tolerance = 0.01,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local camps    = ctx.use("basecamps")

        -- Original scales, keyed by component full name. The cache is what
        -- stops repeat applications compounding.
        ctx.state.originals = {}
        ctx.state.applied   = {}

        local function largestRange(models)
            local largest = 0
            for _, model in ipairs(models) do
                local range = readNumber(model, "AreaRange")
                if range and range > largest then largest = range end
            end
            return largest
        end

        local function instancesOf(classNames)
            local found = {}
            if type(FindAllOf) ~= "function" then return found end
            for _, className in ipairs(classNames) do
                local ok, list = pcall(FindAllOf, className)
                if ok and type(list) == "table" then
                    for _, object in pairs(list) do
                        if isUsable(object) then table.insert(found, object) end
                    end
                end
            end
            return found
        end

        local function scaleComponent(component, factor)
            local key = nameOf(component)
            if key == nil then return false, "unnamed component" end

            local original = ctx.state.originals[key]
            if original == nil then
                original = readScale(component)
                if original == nil then
                    return false, "could not read current scale"
                end
                ctx.state.originals[key] = original
                log.debug(string.format("%s original scale %.3f/%.3f/%.3f",
                    key:match("[^.]+$") or key, original.X, original.Y, original.Z))
            end

            local previous = ctx.state.applied[key]
            if previous and math.abs(previous - factor) <= settings.tolerance then
                return false, nil
            end

            local target = {
                X = original.X * factor,
                Y = original.Y * factor,
                Z = settings.scaleZ and (original.Z * factor) or original.Z,
            }

            local ok, method = writeScale(component, target)
            if not ok then
                return false, "no usable scale setter"
            end

            ctx.state.applied[key] = factor
            log.debug(string.format("%s scaled x%.2f via %s",
                key:match("[^.]+$") or key, factor, method))
            return true, nil
        end

        local function applyRing(factor)
            local scaled, skipped, failed = 0, 0, 0

            for _, palbox in ipairs(instancesOf(settings.palboxClasses)) do
                for _, componentName in ipairs(settings.ringComponents) do
                    local got, component = pcall(function() return palbox[componentName] end)
                    if got and isUsable(component) then
                        local ok, reason = scaleComponent(component, factor)
                        if ok then
                            scaled = scaled + 1
                        elseif reason then
                            failed = failed + 1
                            log.warn(string.format("%s: %s", componentName, reason))
                        else
                            skipped = skipped + 1
                        end
                    else
                        failed = failed + 1
                        log.warn(string.format("%s: not reachable on this Palbox", componentName))
                    end
                end
            end

            return scaled, skipped, failed
        end

        local function applyUI(target)
            if not settings.updateUI then return 0 end
            local updated = 0
            for _, widget in ipairs(instancesOf(settings.uiClasses)) do
                local current = readNumber(widget, settings.uiField)
                if current == nil or math.abs(current - target) > 0.5 then
                    local ok = pcall(function() widget[settings.uiField] = target end)
                    if ok then updated = updated + 1 end
                end
            end
            return updated
        end

        local function apply(models, reason)
            local target = largestRange(models)
            if target <= 0 then
                log.debug("no readable AreaRange; nothing to scale against")
                return
            end

            local factor = target / settings.vanillaRange
            if factor <= 0 then return end

            local scaled, skipped, failed = applyRing(factor)
            local ui = applyUI(target)

            if scaled > 0 or failed > 0 or ui > 0 then
                log.info(string.format(
                    "%s: ring x%.2f (%d scaled, %d unchanged, %d failed), %d UI widget(s)",
                    tostring(reason), factor, scaled, skipped, failed, ui))
            else
                log.debug(string.format("%s: nothing to do (factor x%.2f)",
                    tostring(reason), factor))
            end
        end

        camps.onRefresh(function(models, reason)
            local ok, err = pcall(apply, models, reason)
            if not ok then
                log.error("apply failed: " .. tostring(err))
            end
        end)

        return { apply = apply }
    end,
}