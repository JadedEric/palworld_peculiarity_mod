---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  services/staticitemdata.lua
  ---------------------------
  Resolves an item id to the live UPalStaticItemDataBase object(s) the game
  actually reads that item's stats from.

  Why this exists
  ---------------
  pouchslots proved that editing DT_ItemDataTable_Common is correct and
  useless: the write lands, reads back, and holds, and the game never consults
  it. probe then found where it does look:

      DA_StaticItemDataAsset            PalStaticItemDataAsset
        StaticItemDataMap               MapProperty
          -> PalStaticItemDataBase      x1253, plus the Armor / Consume /
                                        Weapon subclasses, 2466 in all

  PalStaticItemDataBase declares the same fields as the DataTable row does:
  FloatValue1, Weight, Price, Rank, Rarity, MaxStackCount, Durability, TypeA,
  TypeB, and ID (the item id, an FName). So the asset is a cache of the table,
  built at load, and the cache is what gameplay reads.

  This is the FIFTH write surface, and mechanically it is the third one over
  again: these are plain UObjects, so writing a scalar on one is exactly what
  basecamps does to AreaRange on a PalBaseCampModel, which is proven to work
  and to read back honestly.

  No FName is ever written. ID is READ to build the index and never assigned,
  which keeps this on the safe side of the line craftables found.

  How the index is built
  ----------------------
  FindAllOf(objectClass), then one read of ID per object. The count is logged
  BEFORE the loop starts, because the README warns that dereferencing in a
  loop can hard-crash the game and a native fault leaves no traceback: if the
  game dies, that line is the breadcrumb. It touches exactly one field, on
  objects that declare it, which is a far narrower operation than the
  every-property sweep that crashed during the base camp investigation.

  StaticItemDataMap would be cheaper still, needing no scan at all, but it
  needs a TMap API this build is not known to expose. The scan is the route we
  can stand behind, so it is the route used. If the scan ever becomes a
  problem, the map is where to look next.

  An id can map to more than one object: the asset itself was seen twice. So
  the index stores a LIST per id and dependents write every entry, rather than
  picking one and hoping it was the live one.

  Built once, lazily, on the first lookup. The objects live for the process,
  so there is nothing to refresh.

  Dependents:
      requires = { "staticitemdata" }
      local items = ctx.use("staticitemdata")
      for _, object in ipairs(items.get("AdditionalInventory_001") or {}) do
          object.FloatValue1 = 6
      end
]]

local function isUsable(object)
    if object == nil then return false end
    local ok, valid = pcall(function() return object:IsValid() end)
    if not ok then return true end
    return valid ~= false
end

--- Read a name-ish field as a plain string. Handles both a raw string and an
--- FName wrapper, since which one comes back is build-dependent.
local function readName(object, field)
    local ok, value = pcall(function() return object[field] end)
    if not ok or value == nil then return nil end
    if type(value) == "string" then return value end

    local gotString, text = pcall(function() return value:ToString() end)
    if gotString and text ~= nil then
        local name = tostring(text)
        if name ~= "" then return name end
    end
    return nil
end

return {
    service  = true,
    requires = {},

    defaults = {
        -- Base class of the cached per-item objects. FindAllOf matches
        -- subclasses, so this one name catches the Armor / Consume / Weapon
        -- variants too.
        objectClass = "PalStaticItemDataBase",

        -- The item id field on those objects. Read only, never written.
        idField = "ID",

        -- Stop after this many objects. 0 means no cap. A cap only exists so
        -- that a build where the scan misbehaves can be contained rather than
        -- left to run.
        scanLimit = 0,
    },

    setup = function(ctx)
        local log      = ctx.log
        local settings = ctx.settings

        local index = nil   -- id -> list of objects

        ctx.state.indexed  = 0
        ctx.state.scanned  = 0
        ctx.state.unnamed  = 0

        local function build()
            if index ~= nil then return index end
            index = {}

            if type(FindAllOf) ~= "function" then
                log.error("FindAllOf unavailable; no item data can be resolved")
                return index
            end

            local ok, all = pcall(FindAllOf, settings.objectClass)
            if not ok or type(all) ~= "table" then
                log.error(string.format("FindAllOf('%s') failed; no item data resolved",
                    settings.objectClass))
                return index
            end

            -- Announced before the loop on purpose. This is the one place the
            -- service dereferences a property per object, and a native fault
            -- here would otherwise leave nothing behind to read.
            log.info(string.format("indexing %d %s object(s) by %s",
                #all, settings.objectClass, settings.idField))

            local scanned, unnamed, ids = 0, 0, 0

            for _, object in ipairs(all) do
                if settings.scanLimit > 0 and scanned >= settings.scanLimit then
                    log.warn(string.format("scanLimit %d reached; %d object(s) not indexed",
                        settings.scanLimit, #all - scanned))
                    break
                end
                scanned = scanned + 1

                if isUsable(object) then
                    local id = readName(object, settings.idField)
                    if id == nil then
                        unnamed = unnamed + 1
                    else
                        local bucket = index[id]
                        if bucket == nil then
                            bucket = {}
                            index[id] = bucket
                            ids = ids + 1
                        end
                        table.insert(bucket, object)
                    end
                end
            end

            ctx.state.scanned = scanned
            ctx.state.unnamed = unnamed
            ctx.state.indexed = ids

            -- Say how many failed to name themselves. Silence would make a
            -- half-built index look identical to a complete one.
            log.info(string.format("%d item id(s) indexed from %d object(s), %d unnamed",
                ids, scanned, unnamed))

            return index
        end

        return {
            --- Every cached object for an item id, or nil when unknown.
            --- A list, because an id can legitimately resolve to more than one.
            get = function(id)
                local built = build()
                return built[id]
            end,

            --- True when the id resolves to at least one object.
            has = function(id)
                local built = build()
                local bucket = built[id]
                return bucket ~= nil and #bucket > 0
            end,

            --- Force the index now rather than on first lookup, e.g. to see
            --- the scan happen at a moment you choose.
            build = build,

            --- How many distinct item ids are indexed.
            count = function()
                return ctx.state.indexed
            end,
        }
    end,
}
