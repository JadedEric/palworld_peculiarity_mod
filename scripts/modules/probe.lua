---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/probe.lua
  -----------------
  Investigation only. Delete once gamesettings exists.

  Why this version looks different
  --------------------------------
  v4 asked "does property X exist?" by reading object[X] and checking for nil.
  That does not work: UE4SS returns an opaque TrivialObject for ANY name, so
  a deliberately fake name looked exactly as present as a real one. Canaries
  caught it. Name guessing is therefore useless here.

  This version inverts the approach: enumerate the properties the class
  actually declares, and report that list. Ground truth instead of a quiz.

  Instance selection
  ------------------
  Palworld uses World Partition, so a class can have hundreds of instances
  that are streaming cells and HLOD proxies rather than the real actor. Paths
  containing _Generated_ or HLOD are skipped, as is the class default object,
  because writing to any of those affects nothing you can see.
]]

local CDO_PREFIX = "Default__"
local SKIP_PATTERNS = { "_Generated_", "HLOD" }

-- == Sink ====================================================================

local function openSink(path, log)
    if not path or path == "" then
        return function(line) log.info(line) end, function() end, false
    end

    local file, err = io.open(path, "w")
    if not file then
        log.warn(string.format("could not open '%s' (%s); logging instead",
            tostring(path), tostring(err)))
        return function(line) log.info(line) end, function() end, false
    end

    -- Flush on every line. This probe can hard-crash the game, and an
    -- unflushed buffer dies with the process, leaving an empty file and no
    -- clue which property killed it. The last line written is the evidence.
    return function(line)
               file:write(line, "\n")
               file:flush()
           end,
           function() file:close() end,
           true
end

-- == Helpers =================================================================

local function fullNameOf(object)
    local ok, name = pcall(function() return object:GetFullName() end)
    return ok and tostring(name) or "<unavailable>"
end

local function isCDO(fullName)
    return type(fullName) == "string" and fullName:find(CDO_PREFIX, 1, true) ~= nil
end

local function isStreamingArtifact(fullName)
    if type(fullName) ~= "string" then return false end
    for _, pattern in ipairs(SKIP_PATTERNS) do
        if fullName:find(pattern, 1, true) then return true end
    end
    return false
end

-- UE4SS returns wrappers rather than plain values for some property types.
local UNWRAPPERS = {
    { name = "get",      fn = function(v) return v:get() end },
    { name = "GetValue", fn = function(v) return v:GetValue() end },
    { name = "ToString", fn = function(v) return v:ToString() end },
    { name = "Value",    fn = function(v) return v.Value end },
}

local function describe(value)
    local kind = type(value)

    if value == nil then return "nil", nil end
    if kind ~= "userdata" and kind ~= "table" then
        return tostring(value), "direct"
    end

    for _, unwrapper in ipairs(UNWRAPPERS) do
        local ok, result = pcall(unwrapper.fn, value)
        if ok and result ~= nil and type(result) ~= "userdata" and type(result) ~= "table" then
            return string.format("%s (:%s)", tostring(result), unwrapper.name), unwrapper.name
        end
    end

    local ok, className = pcall(function()
        return value:GetClass():GetFName():ToString()
    end)
    return string.format("<opaque %s>", ok and tostring(className) or kind), nil
end

-- == Discovery ===============================================================

--- Pick the most useful instance of a class: a real actor in preference to a
--- streaming proxy, and anything in preference to the class default object.
local function pickInstance(log, className)
    if type(FindAllOf) ~= "function" then
        if type(FindFirstOf) == "function" then
            local ok, object = pcall(FindFirstOf, className)
            if ok and object then return object, fullNameOf(object), "FindFirstOf" end
        end
        return nil
    end

    local ok, list = pcall(FindAllOf, className)
    if not ok or type(list) ~= "table" or #list == 0 then return nil end

    local cdo, artifact
    for _, object in ipairs(list) do
        local name = fullNameOf(object)
        if isCDO(name) then
            cdo = cdo or { object, name }
        elseif isStreamingArtifact(name) then
            artifact = artifact or { object, name }
        else
            return object, name, string.format("real instance (%d total)", #list)
        end
    end

    if artifact then
        log.warn(string.format("'%s': only streaming proxies found", className))
        return artifact[1], artifact[2], string.format("streaming proxy (%d total)", #list)
    end
    if cdo then
        log.warn(string.format("'%s': only the class default object found", className))
        return cdo[1], cdo[2], string.format("class default object (%d total)", #list)
    end
    return nil
end

--- Walk up the class chain, emitting each level as it is found.
---
--- GetSuperStruct() is the call that hard-crashed the game on 1.0, so every
--- step is emitted (and therefore flushed) BEFORE the next hop is attempted.
--- If it dies again, the file names the last class it survived.
---
--- Set walkChain false in settings to skip this entirely and enumerate only
--- the leaf class.
local function classChain(object, emit, maxDepth)
    local chain = {}

    local ok, class = pcall(function() return object:GetClass() end)
    if not ok or not class then
        emit("  chain:  <GetClass failed>")
        return chain
    end

    local current, guard = class, 0
    while current and guard < maxDepth do
        guard = guard + 1

        local gotName, name = pcall(function() return current:GetFName():ToString() end)
        name = gotName and tostring(name) or "<unnamed>"
        table.insert(chain, name)
        emit(string.format("  chain:  [%d] %s", guard, name))

        if type(current.GetSuperStruct) ~= "function" then
            emit("  chain:  GetSuperStruct unavailable; stopping here")
            break
        end

        emit(string.format("  chain:  ... asking %s for its super", name))
        local gotSuper, super = pcall(function() return current:GetSuperStruct() end)
        if not gotSuper then
            emit("  chain:  super lookup errored; stopping here")
            break
        end
        if not super then
            emit("  chain:  no super; top of chain")
            break
        end

        local checked, valid = pcall(function() return super:IsValid() end)
        if checked and valid == false then
            emit("  chain:  super reported invalid; stopping here")
            break
        end

        current = super
    end

    return chain
end

--- Enumerate the properties declared at every level of the class chain.
--- A Blueprint class typically declares almost nothing of interest; the real
--- fields sit on the native parent, so stopping at the leaf class tells you
--- nothing. We walk upward and label each level.
---
--- Two phases. Names and types are gathered first and written immediately,
--- because that is safe. Values are read only when readValues is on, only for
--- scalar types, and only after the name has already been flushed to disk, so
--- a crash names its own culprit.
local function enumerate(object, emit, log, valueLimit, readValues, skip, maxDepth)
    local ok, class = pcall(function() return object:GetClass() end)
    if not ok or not class then
        emit("  could not reach GetClass()")
        return 0, {}
    end

    local methods, total = {}, 0
    local current, guard = class, 0

    while current and guard < maxDepth do
        guard = guard + 1

        local gotName, levelName = pcall(function() return current:GetFName():ToString() end)
        levelName = gotName and tostring(levelName) or "<unnamed>"

        if type(current.ForEachProperty) ~= "function" then
            emit(string.format("  [%s] ForEachProperty unavailable in this UE4SS build", levelName))
            log.error("ForEachProperty unavailable; cannot enumerate properties")
            return total, methods
        end

        local rows = {}
        local enumerated = pcall(function()
            current:ForEachProperty(function(property)
                local gotProp, name = pcall(function()
                    return property:GetFName():ToString()
                end)
                if not gotProp then return end

                local gotType, propertyType = pcall(function()
                    return property:GetClass():GetFName():ToString()
                end)
                propertyType = gotType and tostring(propertyType) or "?"

                -- "ObjectProperty" alone is useless: the class it points at
                -- decides which methods exist. GetPropertyClass() is not
                -- available in this UE4SS build, but GetStruct() is, so
                -- structs resolve from metadata alone. Object properties are
                -- handled separately by inspectObjects, one at a time:
                -- dereferencing every property in this loop crashed the game,
                -- and because rows are buffered before emitting, it did so
                -- without leaving a breadcrumb.
                local inner
                if propertyType == "StructProperty" then
                    local gotInner, innerName = pcall(function()
                        return property:GetStruct():GetFName():ToString()
                    end)
                    if gotInner and innerName then
                        inner = tostring(innerName)
                    end
                end

                table.insert(rows, {
                    name  = tostring(name),
                    type  = propertyType,
                    inner = inner,
                })
            end)
        end)

        table.sort(rows, function(a, b) return a.name < b.name end)

        emit("")
        emit(string.format("  [%s] %d declared%s",
            levelName, #rows, enumerated and "" or " (enumeration failed part-way)"))

        for index, row in ipairs(rows) do
            if valueLimit > 0 and index > valueLimit then
                emit(string.format("    ... %d more", #rows - valueLimit))
                break
            end

            -- Name and type first, flushed, before anything risky happens.
            emit(string.format("    %-54s %-22s %s",
                row.name, row.type, row.inner and ("-> " .. row.inner) or ""))

            if readValues and SAFE_TO_READ[row.type] and not skip[row.name] then
                local raw = select(2, pcall(function() return object[row.name] end))
                local text, method = describe(raw)
                if method then methods[method] = (methods[method] or 0) + 1 end
                emit(string.format("      = %s", text))
            end
        end

        total = total + #rows

        -- Stop BEFORE attempting the ascent, not after. The super lookup is
        -- itself the risky call, so reaching the depth limit must skip it
        -- entirely rather than perform one more hop and then break.
        if guard >= maxDepth then break end

        if type(current.GetSuperStruct) ~= "function" then break end

        emit(string.format("  ... ascending from %s", levelName))
        local gotSuper, super = pcall(function() return current:GetSuperStruct() end)
        if not gotSuper or not super then break end

        local checked, valid = pcall(function() return super:IsValid() end)
        if checked and valid == false then break end
        current = super
    end

    return total, methods
end

--- Inspect specific named object properties, one at a time.
---
--- Deliberately not part of enumerate(). Dereferencing every property in a
--- buffered loop crashed the game and left no breadcrumb. Here each name is
--- written and flushed BEFORE the read, so a crash identifies itself, and
--- only names you asked for are touched.
local function inspectObjects(object, emit, log, names)
    if #names == 0 then return end

    emit("")
    emit("  --- named object properties ---")

    for _, name in ipairs(names) do
        -- Flushed before the risky read. If the game dies here, this is the
        -- last line in the file and the culprit is named.
        emit(string.format("    %-40s reading...", name))

        local gotValue, value = pcall(function() return object[name] end)
        if not gotValue then
            emit(string.format("    %-40s read errored", name))
        elseif value == nil then
            emit(string.format("    %-40s nil", name))
        else
            local gotClass, className = pcall(function()
                return value:GetClass():GetFName():ToString()
            end)
            local gotFull, fullName = pcall(function()
                return value:GetFullName()
            end)
            emit(string.format("    %-40s %s   %s",
                name,
                gotClass and tostring(className) or "<class unavailable>",
                gotFull and tostring(fullName) or ""))
        end
    end

    log.info(string.format("%d named object propertie(s) inspected", #names))
end

-- == Unit ====================================================================

return {
    service  = false,
    requires = {},

    defaults = {
        key     = "F10",
        scanKey = "F11",

        -- Objects to enumerate, in order. All are reported, not just the
        -- first: we do not yet know which one holds the gameplay values.
        --
        -- FModel showed BP_PalWorldSettings_C descends from PalWorldSettings
        -- and declares only DefaultSceneRoot. Its CDO is subsystem wiring,
        -- including OptionWorldSubsystemClass -> BP_PalOptionSubsystem_C,
        -- which is the strongest lead for where world options actually live.
        targets = {
            "BP_PalOptionSubsystem_C",
            "PalOptionReplicator",
            "BP_PalGameSetting_C",
            "PalWorldOptionSaveGame",
        },

        -- Each set is a separate scan pass; a class must contain every
        -- substring in the set to be reported.
        scanIncludeSets = {
            { "pal", "option" },
            { "pal", "subsystem" },
            { "pal", "setting" },
        },
        scanLimit     = 200,
        outputPath    = "peculiarity-probe.txt",
        -- 0 means no limit on properties printed per class.
        propertyLimit = 0,

        -- Reading property values can hard-crash the game, so it is opt-in
        -- and restricted to scalar types even when on. Enumerate names first,
        -- then turn this on once you know the list is safe.
        readValues = false,

        -- Property names never to read, whatever their type. Add anything
        -- the crash breadcrumb identifies.
        skipProperties = {},

        -- Specific object properties to dereference and identify, one at a
        -- time. This is how we learn whether AreaRange is a mesh, a decal or
        -- a shape, which decides what method to call on it. Keep the list
        -- short: every entry is a dereference.
        inspectObjects = {},

        -- Walking up the class chain is where the game crashed on 1.0.
        -- Set false to enumerate only the leaf class, which is safe but will
        -- miss inherited native properties.
        walkChain = true,

        -- Hard ceiling on how far up the chain to walk.
        maxChainDepth = 4,
    },

    setup = function(ctx)
        local settings = ctx.settings
        local log = ctx.log

        local function withSink(name, fn)
            local path = settings.outputPath
            if path ~= "" then
                path = path:gsub("%.txt$", "") .. "-" .. name .. ".txt"
            end
            local emit, close, toFile = openSink(path, log)
            emit(string.format("Peculiarity probe: %s", name))
            emit(string.rep("=", 78))
            local ok, err = pcall(fn, emit)
            close()
            if not ok then
                log.error("probe failed: " .. tostring(err))
                return false
            end
            if toFile then log.info("written to " .. path) end
            return true
        end

        local function run()
            return withSink("settings", function(emit)
                emit("")
                emit("Enumerating declared properties. Name guessing is unreliable here:")
                emit("UE4SS returns an opaque object for any name, real or invented.")

                local found = 0

                for _, className in ipairs(settings.targets) do
                    emit("")
                    emit(string.rep("-", 78))
                    emit("TARGET: " .. className)
                    emit(string.rep("-", 78))

                    local object, objectName, how = pickInstance(log, className)
                    if not object then
                        emit("  no instance found")
                    else
                        found = found + 1
                        emit("  object: " .. tostring(objectName))
                        emit("  via:    " .. tostring(how))

                        if settings.walkChain then
                            classChain(object, emit, settings.maxChainDepth)
                        else
                            emit("  chain:  (walkChain disabled)")
                        end

                        emit("")
                        local skip = {}
                        for _, name in ipairs(settings.skipProperties) do skip[name] = true end

                        inspectObjects(object, emit, log, settings.inspectObjects)

                        local count, methods = enumerate(object, emit, log,
                            settings.propertyLimit, settings.readValues, skip,
                            settings.walkChain and settings.maxChainDepth or 1)
                        emit("")
                        emit(string.format("  %d propertie(s) declared", count))

                        local any = false
                        for method, times in pairs(methods) do
                            emit(string.format("  values read via :%s x%d", method, times))
                            any = true
                        end
                        if settings.readValues and count > 0 and not any then
                            emit("  no values could be read; every property stayed opaque")
                        end
                    end
                end

                emit("")
                emit(string.format("%d of %d target(s) resolved", found, #settings.targets))
                log.info(string.format("probe complete: %d/%d target(s) resolved",
                    found, #settings.targets))
            end)
        end

        local function runScan()
            return withSink("scan", function(emit)
                if type(ForEachUObject) ~= "function" then
                    emit("ForEachUObject unavailable")
                    return
                end

                for _, includeSet in ipairs(settings.scanIncludeSets) do
                    local needles = {}
                    for _, s in ipairs(includeSet) do
                        table.insert(needles, tostring(s):lower())
                    end

                    local counts, examples, live = {}, {}, {}
                    local distinct, total = 0, 0

                    pcall(ForEachUObject, function(object)
                        total = total + 1
                        local ok, className = pcall(function()
                            return object:GetClass():GetFName():ToString()
                        end)
                        if not ok or type(className) ~= "string" then return end

                        local lowered = className:lower()
                        for _, needle in ipairs(needles) do
                            if not lowered:find(needle, 1, true) then return end
                        end

                        if counts[className] == nil then
                            distinct = distinct + 1
                            counts[className] = 0
                        end
                        counts[className] = counts[className] + 1

                        if not live[className] then
                            local name = fullNameOf(object)
                            if not isCDO(name) and not isStreamingArtifact(name) then
                                examples[className] = name
                                live[className] = true
                            elseif not examples[className] then
                                examples[className] = name
                            end
                        end
                    end)

                    emit("")
                    emit(string.rep("-", 78))
                    emit(string.format("PASS [%s]: %d class(es) of %d object(s)",
                        table.concat(includeSet, " + "), distinct, total))
                    emit(string.rep("-", 78))

                    local names = {}
                    for name in pairs(counts) do table.insert(names, name) end
                    table.sort(names)

                    for index, name in ipairs(names) do
                        if index > settings.scanLimit then
                            emit(string.format("  ... capped at %d", settings.scanLimit))
                            break
                        end
                        emit(string.format("  %-52s x%-6d %s  %s",
                            name, counts[name], live[name] and "real" or "prox", examples[name]))
                    end

                    log.info(string.format("scan [%s]: %d class(es)",
                        table.concat(includeSet, "+"), distinct))
                end
            end)
        end

        local function inGameThread(fn)
            return function()
                if type(ExecuteInGameThread) == "function" then
                    ExecuteInGameThread(fn)
                else
                    fn()
                end
            end
        end

        local trigger     = inGameThread(run)
        local triggerScan = inGameThread(runScan)

        local function bind(keyName, fn, label)
            if type(RegisterKeyBind) == "function" and type(Key) == "table" and Key[keyName] then
                if pcall(RegisterKeyBind, Key[keyName], fn) then
                    log.info(string.format("press %s to %s", keyName, label))
                    return
                end
            end
            log.warn(string.format("keybind unavailable for '%s' (%s)", tostring(keyName), label))
        end

        bind(settings.key,     trigger,     "enumerate settings properties")
        bind(settings.scanKey, triggerScan, "scan class names")

        log.info('console: Peculiarity.get("probe").run() / .scan()')

        return { run = trigger, scan = triggerScan, runNow = run, scanNow = runScan }
    end,
}