---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  services/gamesettings.lua
  -------------------------
  Acquires the live BP_PalGameSetting_C and provides validated writes to the
  ~673 tuning constants declared on its native parent, PalGameSetting.

  Why validation matters here more than anywhere else
  ---------------------------------------------------
  Reading a UObject property in UE4SS returns an opaque wrapper for ANY name,
  real or invented, so we cannot read a value back to confirm a write landed.
  A misspelled property name would therefore fail completely silently: no
  error, no effect, no clue.

  So the service enumerates the class on acquire and builds a name -> type
  map, then refuses to write a name that is not on it. The map is built from
  the live class rather than shipped as data, which means it is always correct
  for the build you are running: a patch that renames a field produces an
  honest "unknown property" rather than a silent no-op against stale data.

  Scalars only
  ------------
  Struct, array, map and object properties are refused. Writing them needs a
  different approach per type, and dereferencing them is what crashed the game
  during investigation. Scalars cover everything we currently want.

  Dependents:
      requires = { "gamesettings" }
      local gs = ctx.use("gamesettings")
      gs.onReady(function(api) api.set("BaseCampAreaRange", 15000.0) end)
]]

-- Property types we are willing to write, mapped to the Lua type required.
local WRITABLE = {
    FloatProperty  = "number",
    DoubleProperty = "number",
    IntProperty    = "number",
    Int8Property   = "number",
    Int16Property  = "number",
    Int64Property  = "number",
    UInt16Property = "number",
    UInt32Property = "number",
    UInt64Property = "number",
    ByteProperty   = "number",
    BoolProperty   = "boolean",
}

-- Types that must hold whole numbers.
local INTEGRAL = {
    IntProperty    = true,
    Int8Property   = true,
    Int16Property  = true,
    Int64Property  = true,
    UInt16Property = true,
    UInt32Property = true,
    UInt64Property = true,
    ByteProperty   = true,
}

--- Build a name -> property type map by walking the class chain.
--- Enumerating names is safe; it is dereferencing values that crashes, and we
--- deliberately never do that here.
local function enumerateProperties(object, log, maxDepth)
    local map, count = {}, 0

    local ok, class = pcall(function() return object:GetClass() end)
    if not ok or not class then
        log.error("could not reach GetClass(); no properties will be writable")
        return map, 0
    end

    local current, guard = class, 0
    while current and guard < maxDepth do
        guard = guard + 1

        local gotName, levelName = pcall(function() return current:GetFName():ToString() end)
        levelName = gotName and tostring(levelName) or "<unnamed>"

        if type(current.ForEachProperty) ~= "function" then
            log.warn(string.format("%s: ForEachProperty unavailable; stopping", levelName))
            break
        end

        local levelCount = 0
        pcall(function()
            current:ForEachProperty(function(property)
                local gotProp, name = pcall(function()
                    return property:GetFName():ToString()
                end)
                if not gotProp then return end

                local gotType, propertyType = pcall(function()
                    return property:GetClass():GetFName():ToString()
                end)

                map[tostring(name)] = gotType and tostring(propertyType) or "?"
                levelCount = levelCount + 1
                count = count + 1
            end)
        end)

        if levelCount > 0 then
            log.debug(string.format("%s: %d propertie(s)", levelName, levelCount))
        end

        if guard >= maxDepth then break end
        if type(current.GetSuperStruct) ~= "function" then break end

        local gotSuper, super = pcall(function() return current:GetSuperStruct() end)
        if not gotSuper or not super then break end

        local checked, valid = pcall(function() return super:IsValid() end)
        if checked and valid == false then break end
        current = super
    end

    return map, count
end

return {
    service  = true,
    requires = {},

    defaults = {
        -- Native class path. NotifyOnNewObject matches subclasses, so this
        -- catches BP_PalGameSetting_C.
        classPath = "/Script/Pal.PalGameSetting",

        -- Short class name used when looking for an instance directly.
        className = "BP_PalGameSetting_C",

        -- How far up the class chain to enumerate. BP -> PalGameSetting is
        -- two, and the levels above declare nothing useful.
        maxChainDepth = 3,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings

        local listeners = {}
        local api, current, properties

        ctx.state.stopped     = false
        ctx.state.writes      = 0
        ctx.state.refusals    = 0
        ctx.state.propertyNum = 0

        local function isUsable(object)
            if object == nil then return false end
            local ok, valid = pcall(function() return object:IsValid() end)
            if not ok then return true end
            return valid ~= false
        end

        --- Write a scalar property, validated against the enumerated map.
        --- Returns false plus a reason rather than raising, so a bad entry in
        --- settings costs you that entry and nothing else.
        local function set(name, value)
            if current == nil then
                return false, "no game setting object yet"
            end
            if properties == nil then
                return false, "properties were never enumerated"
            end

            local propertyType = properties[name]
            if propertyType == nil then
                ctx.state.refusals = ctx.state.refusals + 1
                return false, "unknown property (typo? renamed in this build?)"
            end

            local expected = WRITABLE[propertyType]
            if expected == nil then
                ctx.state.refusals = ctx.state.refusals + 1
                return false, string.format("%s is not a writable scalar type", propertyType)
            end

            if type(value) ~= expected then
                ctx.state.refusals = ctx.state.refusals + 1
                return false, string.format("%s expects a %s, got %s",
                    propertyType, expected, type(value))
            end

            if INTEGRAL[propertyType] and value ~= math.floor(value) then
                ctx.state.refusals = ctx.state.refusals + 1
                return false, string.format("%s expects a whole number, got %s",
                    propertyType, tostring(value))
            end

            local ok, err = pcall(function() current[name] = value end)
            if not ok then
                return false, "write failed: " .. tostring(err)
            end

            -- No read-back. UObject property reads return an opaque wrapper,
            -- so "it did not throw" is the strongest confirmation available.
            ctx.state.writes = ctx.state.writes + 1
            return true, nil
        end

        local function notify(listener)
            local ok, err = pcall(listener, api)
            if not ok then
                log.error("subscriber failed: " .. tostring(err))
            end
        end

        local function onObject(object)
            if ctx.state.stopped then return end
            if not isUsable(object) then
                log.warn("received an unusable object; ignoring")
                return
            end

            current = object

            -- Enumerate once. The class shape does not change between world
            -- loads, so repeating it on every notification is wasted work.
            if properties == nil then
                local map, count = enumerateProperties(object, log, settings.maxChainDepth)
                properties = map
                ctx.state.propertyNum = count
                log.info(string.format("%d writable-candidate propertie(s) catalogued", count))
            end

            for _, listener in ipairs(listeners) do
                notify(listener)
            end
        end

        api = {
            set = set,

            --- The live object itself. An escape hatch for the writes that
            --- set() deliberately refuses: struct fields such as
            --- WaterBuildingAllowItemId.Key are not scalars, so a validated
            --- write cannot reach them. Anything you do with this is
            --- unvalidated and unverifiable, so treat it as a last resort.
            get = function()
                if current ~= nil and isUsable(current) then return current end
                return nil
            end,

            --- Register a listener. Called immediately when the object is
            --- already available, and again whenever a new one appears.
            onReady = function(listener)
                if type(listener) ~= "function" then
                    error("gamesettings.onReady expects a function", 2)
                end
                table.insert(listeners, listener)
                if current ~= nil and isUsable(current) then
                    notify(listener)
                end
            end,

            --- The property type for a name, or nil when unknown. Useful for
            --- checking a name before committing it to settings.
            typeOf = function(name)
                return properties and properties[name] or nil
            end,

            --- How many properties were catalogued.
            count = function()
                return ctx.state.propertyNum
            end,
        }

        if type(NotifyOnNewObject) == "function" then
            local ok, err = pcall(NotifyOnNewObject, settings.classPath, onObject)
            if ok then
                log.debug("watching " .. settings.classPath)
            else
                log.error("could not register watcher: " .. tostring(err))
            end
        else
            log.error("NotifyOnNewObject unavailable")
        end

        -- The object may already exist by the time we load, in which case the
        -- watcher will never fire for it.
        if type(FindFirstOf) == "function" then
            local ok, existing = pcall(FindFirstOf, settings.className)
            if ok and isUsable(existing) then
                log.debug("found an existing instance at load")
                onObject(existing)
            end
        end

        return api
    end,

    teardown = function(ctx)
        ctx.state.stopped = true
        ctx.log.debug(string.format("torn down after %d write(s), %d refusal(s)",
            ctx.state.writes, ctx.state.refusals))
    end,
}
