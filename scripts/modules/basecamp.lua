---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/basecamp.lua
  --------------------
  Widens base camp radius by writing AreaRange on each PalBaseCampModel.

  Why the model and not PalGameSetting
  ------------------------------------
  BaseCampAreaRange on PalGameSetting is not what governs the radius. The
  authoritative value is per-base, on the model, which is why the first
  version of this module wrote successfully and changed nothing.

  Two modes, chosen by `mode` in settings:

    fixed   every base gets the same radius, regardless of level
    scaled  radius = base + (level - 1) * perLevel, so bases grow as they
            level up, in keeping with how the game already paces them

  Vanilla radius is 3500. Values are in centimetres.

  Not included yet: the blue ring on the ground, the placement preview, and
  the in-base UI all keep vanilla dimensions. Those are cosmetic and live on
  separate components; functional change first.
]]

local MODES = { fixed = true, scaled = true }

-- Stock base radius, from SmartBaseRange's FALLBACK_BASE_RANGE. Used only to
-- recognise a configuration that asks for exactly vanilla and therefore does
-- nothing.
local VANILLA_RANGE = 3500.0

--- Read a numeric field, returning nil when the value is not a plain number.
--- Unlike PalGameSetting, model properties do appear to read back as numbers,
--- which lets us skip redundant writes and log real before/after values.
local function readNumber(object, field)
    local ok, value = pcall(function() return object[field] end)
    if ok and type(value) == "number" then return value end
    return nil
end

local function writeNumber(object, field, value)
    return pcall(function() object[field] = value end)
end

--- A base's level, by method if available, by property otherwise.
local function levelOf(model)
    local ok, level = pcall(function() return model:GetLevel() end)
    local numeric = tonumber(level)
    if ok and numeric then
        return math.max(1, math.floor(numeric))
    end

    local direct = readNumber(model, "Level_InGuildProperty")
    if direct then
        return math.max(1, math.floor(direct))
    end

    return 1
end

return {
    service  = false,
    requires = { "basecamps" },
    optional = { "gamesettings" },

    defaults = {
        -- fixed | scaled
        mode = "scaled",

        -- mode = "fixed"
        fixed = {
            range = 10000.0,
        },

        -- mode = "scaled": base + (level - 1) * perLevel
        scaled = {
            base     = 3500.0,   -- vanilla radius
            perLevel = 500.0,
            -- 0 disables the ceiling.
            maxRange = 0.0,
        },

        -- Also write the matching PalGameSetting constants. Not what drives
        -- the radius, but some worker behaviour reads these, and keeping them
        -- consistent with the model avoids Pals refusing work inside the
        -- widened area. Harmless if gamesettings is unavailable.
        alsoSetGameSettings = true,

        -- Skip a write when the current value is already within this many
        -- units of the target. Keeps repeat refreshes quiet.
        tolerance = 0.5,

        -- Re-read the written values after this many milliseconds to see
        -- whether they held. 0 disables. Diagnostic; turn off once the
        -- behaviour is understood.
        verifyAfterMs = 10000,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings
        local camps    = ctx.use("basecamps")

        ctx.state.writes  = 0
        ctx.state.largest = 0

        if not MODES[settings.mode] then
            log.error(string.format("unknown mode '%s'; expected fixed or scaled",
                tostring(settings.mode)))
            return { apply = function() end }
        end

        local function targetFor(level)
            if settings.mode == "fixed" then
                return settings.fixed.range
            end

            local value = settings.scaled.base
                + (math.max(1, level) - 1) * settings.scaled.perLevel

            if settings.scaled.maxRange > 0 and value > settings.scaled.maxRange then
                return settings.scaled.maxRange
            end
            return value
        end

        local function apply(models, reason)
            local changed, skipped, failed = 0, 0, 0
            local largest = 0
            local verify = {}

            for _, model in ipairs(models) do
                local level  = levelOf(model)
                local target = targetFor(level)
                if target > largest then largest = target end

                local current = readNumber(model, "AreaRange")

                if current and math.abs(current - target) <= settings.tolerance then
                    skipped = skipped + 1
                    -- Say so. Silence here reads exactly like a successful
                    -- change, which is how a no-op configuration hid itself
                    -- for an entire round of testing.
                    log.debug(string.format(
                        "base level %d: AreaRange already %.0f (target %.0f); no write",
                        level, current, target))
                elseif writeNumber(model, "AreaRange", target) then
                    changed = changed + 1
                    ctx.state.writes = ctx.state.writes + 1

                    -- Read straight back. This separates "the write did not
                    -- land" from "the write landed and the game ignores it",
                    -- which need completely different fixes.
                    local after = readNumber(model, "AreaRange")
                    local landed = after and math.abs(after - target) <= settings.tolerance

                    log.debug(string.format("base level %d: AreaRange %s -> %.0f (readback %s)",
                        level,
                        current and string.format("%.0f", current) or "?",
                        target,
                        after and string.format("%.0f%s", after, landed and "" or " MISMATCH")
                              or "unreadable"))

                    table.insert(verify, { model = model, level = level, target = target })
                else
                    failed = failed + 1
                    log.error(string.format("base level %d: write failed", level))
                end
            end

            ctx.state.largest = largest

            -- Keep the global constants in step with the widest base, so
            -- worker logic that consults them agrees with the model.
            if settings.alsoSetGameSettings and largest > 0 and ctx.has("gamesettings") then
                local gs = ctx.use("gamesettings")
                for _, field in ipairs({ "BaseCampAreaRange", "BaseCampExtraWorkAreaRange" }) do
                    local ok, why = gs.set(field, largest)
                    if not ok then
                        log.warn(string.format("%s: %s", field, tostring(why)))
                    end
                end
            end

            -- Only interesting when something moved. Every trigger fires
            -- several settle passes, so an info line per pass buries the one
            -- that mattered.
            if changed > 0 or failed > 0 then
                log.info(string.format(
                    "%s: %d updated, %d unchanged, %d failed (target up to %.0f)",
                    tostring(reason), changed, skipped, failed, largest))
            else
                log.debug(string.format("%s: nothing to do (%d already at target)",
                    tostring(reason), skipped))
            end

            -- Warn only when the target really is vanilla, and only once.
            -- The previous version fired on every pass and claimed 8000 was
            -- vanilla, which was simply wrong.
            if changed == 0 and skipped > 0
                and math.abs(largest - VANILLA_RANGE) <= settings.tolerance
                and not ctx.state.warnedVanilla
            then
                ctx.state.warnedVanilla = true
                log.warn(string.format(
                    "every base is at %.0f, which is the vanilla radius: this "
                    .. "configuration is a no-op. Raise scaled.base (currently %.0f) "
                    .. "or switch to mode = \"fixed\".",
                    VANILLA_RANGE, settings.scaled.base))
            end

            -- Check again later. If the values have reverted by then,
            -- something is resetting them and we need a different hook (or,
            -- reluctantly, a re-apply loop). If they hold and the radius
            -- still has not changed in play, we are writing the wrong field.
            if #verify > 0 and settings.verifyAfterMs > 0 then
                local function recheck()
                    local held, reverted, unreadable = 0, 0, 0
                    for _, entry in ipairs(verify) do
                        local value = readNumber(entry.model, "AreaRange")
                        if value == nil then
                            unreadable = unreadable + 1
                        elseif math.abs(value - entry.target) <= settings.tolerance then
                            held = held + 1
                        else
                            reverted = reverted + 1
                            log.warn(string.format(
                                "base level %d: AreaRange reverted to %.0f (wanted %.0f)",
                                entry.level, value, entry.target))
                        end
                    end
                    log.info(string.format("verify after %dms: %d held, %d reverted, %d unreadable",
                        settings.verifyAfterMs, held, reverted, unreadable))
                end

                if type(ExecuteInGameThreadWithDelay) == "function" then
                    ExecuteInGameThreadWithDelay(settings.verifyAfterMs, recheck)
                elseif type(ExecuteWithDelay) == "function" then
                    ExecuteWithDelay(settings.verifyAfterMs, function()
                        if type(ExecuteInGameThread) == "function" then
                            ExecuteInGameThread(recheck)
                        else
                            recheck()
                        end
                    end)
                end
            end
        end

        camps.onRefresh(function(models, reason)
            local ok, err = pcall(apply, models, reason)
            if not ok then
                log.error("apply failed: " .. tostring(err))
            end
        end)

        log.info(string.format("mode=%s", settings.mode))

        return { apply = apply, targetFor = targetFor }
    end,
}