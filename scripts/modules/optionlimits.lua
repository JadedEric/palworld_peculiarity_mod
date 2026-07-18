---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/optionlimits.lua
  ------------------------
  Widens the Min/Max clamps on Palworld's own World Settings screen, so you
  configure through Pocketpair's UI and this mod only removes the ceilings.

  Why that shape: the settings themselves are official in 1.0, and official
  settings survive patches in a way that hooked gameplay values do not. The
  only thing missing is range, so range is the only thing we change.

  Two rules this module will not break:

  1. It never narrows. A Max below vanilla or a Min above vanilla is treated
     as a configuration error, reported, and skipped. Widening a slider is
     the point; quietly nerfing one is a bug that surfaces hours later as
     "why is my building limit 100".

  2. It only touches fields you list. Anything absent from settings keeps its
     vanilla clamps, so the module cannot affect something you did not ask
     about.

  Fields that do not exist on this game build are skipped with a note rather
  than treated as failures. Struct member access returns nil for a missing
  name, which (unlike UObject property access) is honest.
]]

local VANILLA = require("data/vanilla_option_bounds")

--- Verify a requested range against vanilla.
---@return boolean ok, string|nil reason
local function checkWidening(field, requested, allowNarrowing)
    local vanilla = VANILLA[field]
    if not vanilla then
        -- No reference data. Allow it, but say so: either the field is new,
        -- or the name is a typo that will silently do nothing.
        return true, "no vanilla reference for this field"
    end

    if allowNarrowing then return true, nil end

    if requested.max ~= nil and requested.max < vanilla.max then
        return false, string.format("max %s is below vanilla %s",
            tostring(requested.max), tostring(vanilla.max))
    end

    if requested.min ~= nil and requested.min > vanilla.min then
        return false, string.format("min %s is above vanilla %s",
            tostring(requested.min), tostring(vanilla.min))
    end

    return true, nil
end

--- Apply one field. Every step is guarded: a single renamed field after a
--- patch must not take the rest of the module down with it.
---@return string outcome  applied | skipped | missing | failed
local function applyField(staticSettings, field, requested, allowNarrowing, log)
    local ok, reason = checkWidening(field, requested, allowNarrowing)
    if not ok then
        log.error(string.format("%s refused: %s", field, reason))
        return "skipped"
    end
    if reason then
        log.warn(string.format("%s: %s", field, reason))
    end

    local gotEntry, entry = pcall(function() return staticSettings[field] end)
    if not gotEntry then
        log.error(string.format("%s: could not read (%s)", field, tostring(entry)))
        return "failed"
    end
    if entry == nil then
        log.warn(string.format("%s: not present on this game build; skipped", field))
        return "missing"
    end

    local wrote, err = pcall(function()
        if requested.min ~= nil and entry.Min ~= nil then
            entry.Min = requested.min
        end
        if requested.max ~= nil and entry.Max ~= nil then
            entry.Max = requested.max
        end
    end)

    if not wrote then
        log.error(string.format("%s: write failed (%s)", field, tostring(err)))
        return "failed"
    end

    local readBack = select(2, pcall(function()
        return string.format("min=%s max=%s", tostring(entry.Min), tostring(entry.Max))
    end))
    -- Per-field detail is trace, not debug: this runs on every world load
    -- and twenty lines of it drowns the summary that actually matters.
    log.trace(string.format("%s -> %s", field, tostring(readBack)))

    return "applied"
end

return {
    service  = false,
    requires = { "worldoptions" },

    defaults = {
        -- Set true only if you genuinely want a range narrower than vanilla.
        -- Off, a narrowing is reported as an error and skipped.
        allowNarrowing = false,

        -- Per-field ranges. Omit min or max to leave that bound alone.
        -- Anything not listed here is untouched.
        limits = {},
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local options  = ctx.use("worldoptions")

        ctx.state.applications = 0

        local function apply(subsystem)
            local gotStatic, staticSettings = pcall(function()
                return subsystem.OptionWorldStaticSettings
            end)

            if not gotStatic then
                log.error("could not read OptionWorldStaticSettings: " .. tostring(staticSettings))
                return
            end
            if staticSettings == nil then
                log.error("OptionWorldStaticSettings missing; the layout may have "
                    .. "changed on this game build")
                return
            end

            local counts = { applied = 0, skipped = 0, missing = 0, failed = 0 }
            local fields = {}
            for field in pairs(settings.limits) do table.insert(fields, field) end
            table.sort(fields)

            if #fields == 0 then
                log.warn("no limits configured; nothing to widen")
                return
            end

            for _, field in ipairs(fields) do
                local outcome = applyField(staticSettings, field, settings.limits[field],
                    settings.allowNarrowing, log)
                counts[outcome] = counts[outcome] + 1
            end

            ctx.state.applications = ctx.state.applications + 1

            log.info(string.format(
                "%d widened, %d refused, %d absent, %d failed (of %d configured)",
                counts.applied, counts.skipped, counts.missing, counts.failed, #fields))

            -- Once per session. It fires on every world load otherwise, and
            -- you only need telling the first time.
            if counts.applied > 0 and not ctx.state.hinted then
                ctx.state.hinted = true
                log.info("reopen the World Settings screen for the new ranges to show")
            end
        end

        options.onReady(function(subsystem)
            local ok, err = pcall(apply, subsystem)
            if not ok then
                log.error("apply failed: " .. tostring(err))
            end
        end)

        return { apply = apply }
    end,
}