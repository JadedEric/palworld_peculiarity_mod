--[[
  settings.lua
  ------------
  The only file you edit to configure Peculiarity.

  Each top-level key matches a unit name. Anything you leave out falls back to
  that unit's declared defaults, so this file only ever needs to hold the
  values you actually want to change.

  Unknown keys and wrong types are reported in the UE4SS log rather than
  failing silently, so check the log after editing.

  To switch a single module off, either remove it from core.enabled below, or
  add `enabled = false` to its own block. The block toggle is handy when you
  want to keep the settings around and flip the module off in place. Either way
  the shared services a module relies on stay loaded for whatever else needs
  them, so turning off one module never breaks another.

  This file holds settings only. Runtime state lives in each unit's ctx.state
  and never appears here.
]]

return {

    core = {
        -- trace | debug | info | warn | error | off
        logLevel = "info",

        -- Dependencies are pulled in automatically, so worldoptions does not
        -- need listing: optionlimits requires it.
        enabled = {
            "optionlimits",
            "basecamp",
            "basecampvisuals",
            "awakening",
            "basetasks",
            "pouchslots",
            "buildlimits",
            "buildplacement",
            "buildzones",
            "craftables",   -- experimental; its own block ships with enabled = false
            "itemspawner",
            -- "probe",
        },
    },

    ----------------------------------------------------------------------
    -- optionlimits
    --
    -- Widens the ranges available on Palworld's own World Settings screen.
    -- You still choose the values there; this only removes the ceilings.
    --
    -- Every entry below is a widening: max is at or above vanilla, min at or
    -- below. A narrowing is refused and logged rather than applied, so you
    -- cannot accidentally nerf a slider by editing this file.
    --
    -- Comments show the vanilla range for reference.
    -- Anything not listed keeps its vanilla clamps entirely.
    ----------------------------------------------------------------------
    optionlimits = {

        allowNarrowing = false,

        limits = {

            -- Progression -------------------------------------------------
            ExpRate                       = { min = 0.1, max = 100.0 },  -- 0.1 .. 20
            WorkSpeedRate                 = { min = 0.1, max = 20.0 },   -- 0.1 .. 5

            -- Capture and spawning ----------------------------------------
            PalCaptureRate                = { min = 0.5, max = 30.0 },   -- 0.5 .. 2
            PalSpawnNumRate               = { min = 0.1, max = 10.0 },   -- 0.5 .. 3

            -- Time --------------------------------------------------------
            DayTimeSpeedRate              = { min = 0.1, max = 20.0 },   -- 0.1 .. 5
            NightTimeSpeedRate            = { min = 0.1, max = 20.0 },   -- 0.1 .. 5

            -- Gathering and drops -----------------------------------------
            CollectionDropRate            = { min = 0.1, max = 20.0 },   -- 0.5 .. 3
            CollectionObjectRespawnSpeedRate = { min = 0.1, max = 20.0 },-- 0.5 .. 3
            EnemyDropItemRate             = { min = 0.1, max = 20.0 },   -- 0.5 .. 3

            -- Survival ----------------------------------------------------
            -- Min 0 lets you switch these off entirely, which vanilla's 0.1
            -- floor does not allow.
            PlayerStomachDecreaceRate     = { min = 0,   max = 5.0 },    -- 0.1 .. 5
            PlayerStaminaDecreaceRate     = { min = 0,   max = 5.0 },    -- 0.1 .. 5
            PalStomachDecreaceRate        = { min = 0,   max = 5.0 },    -- 0.1 .. 5
            PalStaminaDecreaceRate        = { min = 0,   max = 5.0 },    -- 0.1 .. 5

            -- Items -------------------------------------------------------
            ItemWeightRate                = { min = 0,   max = 20.0 },   -- 0 .. 10
            ItemCorruptionMultiplier      = { min = 0,   max = 20.0 },   -- 0 .. 10
            EquipmentDurabilityDamageRate = { min = 0,   max = 10.0 },   -- 0 .. 5

            -- Base camps --------------------------------------------------
            -- Pocketpair warn that raising these costs performance. The
            -- ceiling moves; whether you approach it is your call.
            BaseCampWorkerMaxNum          = { min = 1,   max = 100 },    -- 1 .. 50
            BaseCampMaxNumInGuild         = { min = 2,   max = 30 },     -- 2 .. 10

            -- Eggs --------------------------------------------------------
            PalEggDefaultHatchingTime     = { min = 0,   max = 240 },    -- 0 .. 240

            -- Dropped items -----------------------------------------------
            DropItemMaxNum                = { min = 0,   max = 20000 },  -- 0 .. 5000

        },
    },

    ----------------------------------------------------------------------
    -- basecamp
    --
    -- Widens base camp radius. The value that matters is AreaRange on each
    -- PalBaseCampModel, not BaseCampAreaRange on PalGameSetting.
    --
    -- Vanilla radius is 3500. Units are centimetres.
    --
    -- mode = "fixed"   every base gets `fixed.range`
    -- mode = "scaled"  base + (level - 1) * perLevel, growing with the base
    --
    -- Cosmetic note: the blue ring, the placement preview and the in-base UI
    -- still use vanilla dimensions. Pals work and build past the ring.
    ----------------------------------------------------------------------
    basecamps = {
        -- The automatic triggers (construction, map load, game state init,
        -- level change) all fire reliably, so the manual key is off. Set it
        -- to a key name if you need to force a refresh while debugging.
        refreshKey = "",
    },

    basecamp = {

        mode = "scaled",

        fixed = {
            range = 10000.0,
        },

        -- NOTE: base is the radius at level 1. Leaving it at the vanilla
        -- 3500 means a level-1 base gets no change at all, which is what
        -- happened on the first attempt. Start above vanilla.
        scaled = {
            base     = 8000.0,   -- level 1  (vanilla is 3500)
            perLevel = 500.0,    -- level 20 lands near 17500
            maxRange = 0.0,      -- 0 = no ceiling
        },

        alsoSetGameSettings = true,
        tolerance           = 0.5,

        -- Writes to AreaRange are confirmed to hold and to persist across
        -- sessions, so the re-read is off. Set to a millisecond value if a
        -- future patch makes that questionable again.
        verifyAfterMs = 0,
    },

    ----------------------------------------------------------------------
    -- basecampvisuals
    --
    -- Scales the blue ring to match the real base radius, so the circle
    -- stops lying. Reads the target back off AreaRange rather than
    -- recomputing it, so the two cannot drift apart.
    --
    -- Rung 1: the two ring meshes plus the in-base UI radius.
    -- Not yet: BuildWorkableBounds and CannotOverlapArea (BoxComponent).
    -- Those sound functional, and breaking placement to fix a visual is a
    -- bad trade. Separate exercise.
    --
    -- Remove from core.enabled above to drop the visuals without touching
    -- the working range change.
    ----------------------------------------------------------------------
    basecampvisuals = {
        scaleZ    = false,
        updateUI  = true,
        tolerance = 0.01,
    },

    ----------------------------------------------------------------------
    -- awakening
    --
    -- Discounts the nine Pal awakening recipes by editing the live
    -- DT_ItemRecipeDataTable_Common in memory (the fourth write mechanism).
    -- The edit is not save data: it re-applies each launch and never touches
    -- your save.
    --
    -- Vanilla, per element: 50 of the element-matched gem
    -- (PalAwakening_Material_<X>) + 10 WorldTreeHolyWater, at 30000 work.
    --
    -- Every value below is a discount. A gem count above vanilla's 50 or a
    -- work above vanilla's 30000 is refused and logged rather than applied,
    -- so you cannot accidentally make awakening more expensive here. Same
    -- guard as optionlimits refusing to narrow a slider.
    ----------------------------------------------------------------------
    awakening = {

        allowIncrease = false,

        gemCount      = 1,      -- element gem kept per recipe   (vanilla 50)
        keepHolyWater = false,  -- false zeroes the holy water   (vanilla 10)
        workAmount    = 30000,  -- lower to discount craft time  (vanilla 30000)
    },

    ----------------------------------------------------------------------
    -- basetasks
    --
    -- Clears the requirements from every base-camp task in DT_BaseCampTask,
    -- so each task completes with nothing built and no workers assigned.
    -- The Lua port of the "NoTaskBaseRequeriments" PalSchema mod. Also a
    -- DataTable edit (the fourth write mechanism); the change is in memory,
    -- re-applies each launch, and never touches your save.
    --
    -- This only ever writes 0, the floor, so it cannot make a task harder,
    -- only easier. It zeroes the build/worker COUNTS rather than nulling the
    -- object ids: nulling an FName field crashes this UE4SS build.
    ----------------------------------------------------------------------
    basetasks = {
        -- Flip this to switch just this module off, leaving the shared
        -- datatables service up for awakening. Same effect as removing
        -- "basetasks" from core.enabled above.
        -- enabled = false,

        clearWorkers      = true,   -- zero the assigned-Pal requirement
        clearBuildObjects = true,   -- zero the "build N structures" requirement
    },

    ----------------------------------------------------------------------
    -- pouchslots
    --
    -- Widens the four inventory pouches. The Lua port of the "More Pouch
    -- Slots" PalSchema mod, and another DT_ItemDataTable_Common edit (the
    -- fourth write mechanism): in memory, re-applied each launch, never save
    -- data, so it needs no undoing.
    --
    -- Each value is the extra slot count a pouch grants, written to
    -- FloatValue1 on that AdditionalInventory_* row. The numbers below are
    -- the reference mod's: 6 / 6 / 12 / 12.
    --
    -- Unlike optionlimits and awakening, there is no committed vanilla export
    -- to guard against, because there is no honest one to ship. The module
    -- reads each row's value the first time it sees it and guards against
    -- that instead: a value below vanilla is refused and logged rather than
    -- applied, so you cannot accidentally shrink a pouch. Set
    -- allowReduction = true only if you genuinely mean to.
    --
    -- Only the rows listed here are touched.
    ----------------------------------------------------------------------
    pouchslots = {

        allowReduction = false,

        -- Surfaces. staticData is the one that changes the game: the cached
        -- PalStaticItemDataBase objects that the slot calculation actually
        -- reads. dataTable keeps DT_ItemDataTable_Common in agreement with
        -- them. That table is proven NOT to drive the slot count, but what we
        -- know is that the slot calculation ignores it, not that nothing else
        -- reads it, so the source is kept consistent with its cache.
        writeStaticData = true,
        writeDataTable  = true,

        -- Confirmed working, so the diagnostics are off. The write is proven
        -- on both surfaces and the result is visible in game: 42 base slots
        -- plus 6/6/12/12 gives 78. Set verifyWrites back to true if a future
        -- patch makes that questionable, the way basecamp.verifyAfterMs was
        -- turned off once AreaRange was proven to hold.
        verifyWrites = false,

        -- F8 forces a fresh write in game, ignoring "already at target".
        -- The automatic pass at launch is reliable, so this is a convenience
        -- rather than a fix: handy after a Peculiarity.reload(), or to
        -- re-assert the values if you suspect something has overwritten them.
        --
        -- F8 is free only while basecamps.refreshKey stays "" (the service
        -- itself defaults that to F8). Restore that one and the two collide.
        reapplyKey = "F8",

        slots = {
            AdditionalInventory_001 = 6,
            AdditionalInventory_002 = 6,
            AdditionalInventory_003 = 12,
            AdditionalInventory_004 = 12,
        },
    },

    ----------------------------------------------------------------------
    -- buildlimits
    --
    -- Global building constants on PalGameSetting. Part one of the port of
    -- the "Less Restrictive Building" mod by caites.
    --
    -- Written through the gamesettings service, so every name is validated
    -- against the live class before it is written. There is NO never-narrow
    -- guard here: PalGameSetting cannot be read back, so the module cannot
    -- discover a baseline the way pouchslots does, and there is no honest
    -- export to ship either. These are wideners by intent, but nothing
    -- verifies that. Vanilla is noted where it is known.
    ----------------------------------------------------------------------
    buildlimits = {

        limits = {
            -- How far a foundation may float over the ground.
            BuildSimulationFoundationFloatingAllowance = 99999999,

            -- Steepest slope you may build on. Vanilla 30.
            BuildSimulationLeanAngleMax = 90,

            -- Build ceiling. Vanilla 80000.
            BuildingMaxZ = 99999999,

            -- Objects allowed per player record.
            PlayerRecord_BuildingObjectMaxNum = 99999999,
        },

        -- OPT-IN PROBE, off by default.
        --
        -- Setting this attempts an FName write into a struct field, which the
        -- README says is impossible on this build. Read that claim closely
        -- though: both proven crashes assigned a raw STRING. This route uses
        -- FName(), which was never tested, and the reference mod ships it at
        -- version 1.6, which is weak evidence that it survives.
        --
        -- Weak evidence is not proof. A native fault cannot be caught and
        -- takes the game with it. The module announces the attempt at INFO
        -- immediately before it runs, so if the game dies, the last line in
        -- the log is the answer.
        --
        -- "" leaves the field alone. "Wood" is the reference mod cheap stand
        -- in; use "WaterBuildKit" if Aquatic Construction Kit is unlocked.
        waterBuildingItem = "",
    },

    ----------------------------------------------------------------------
    -- buildplacement
    --
    -- Where a build object may go. Part two of the port.
    --
    -- Stamps live instances AND the class defaults behind them, so the change
    -- applies to objects you have not placed yet. Plain UObject scalar
    -- writes, the mechanism basecamps already proves.
    ----------------------------------------------------------------------
    buildplacement = {

        -- Allow placement into something else, and stop refusing placement
        -- over map objects. Together these are the "no collision" part.
        spawnableIfOverlapped          = true,
        notSpawnableIfOverlapMapObject = false,

        -- Slope and sink tolerance. The palbox ships at 15 degrees and 0.2.
        slopeAngle       = 89,
        sinkRateByHeight = 1.0,

        -- Only relax objects whose tolerance is already above zero. Zero
        -- means the game does not slope-check that object at all, so writing
        -- a number there invents behaviour rather than relaxing it, across
        -- hundreds of classes at once. Leave this on.
        onlyRelaxExisting = true,

        -- One-shot sweep of class defaults loaded before the watcher started.
        -- Class defaults do not change afterwards, so once is enough.
        sweepClassDefaults = true,
        sweepDelayMs       = 4000,
    },

    ----------------------------------------------------------------------
    -- buildzones
    --
    -- Prohibited-zone clearing. Part three, and the most invasive of the
    -- three: this is the one that lets you build where the game says no.
    --
    -- Lifts the LimitFlags bits on every PalLimitVolume component, and zeroes
    -- the palbox CannotOverlapAreaBox so a palbox may sit against a
    -- structure. basecampvisuals deliberately leaves CannotOverlapArea alone,
    -- on the grounds that breaking placement to fix a visual is a bad trade.
    -- This module breaks it on purpose, which is a different intent rather
    -- than a contradiction. Run both and this one wins, as you asked.
    --
    -- The only unit in the mod that polls. World Partition streams volumes in
    -- and out, and one that already existed when its cell loaded fires no
    -- construction event we can see, so a periodic rescan is the honest
    -- answer. Set rescanMs = 0 to scan once at world entry and never again.
    ----------------------------------------------------------------------
    buildzones = {

        clearBuildLimit          = true,
        clearBaseCampAreaLimit   = true,
        clearWorldTreeLimit      = true,
        clearWorldBuildAreaLimit = true,

        -- The palbox owns a volume defining its own base area. Clearing that
        -- one too is what lets you build right up against the palbox, so this
        -- stays off.
        skipVolumesOnBuildObjects = false,

        relaxBaseCampPointOverlap = true,

        rescanMs = 20000,
    },

    ----------------------------------------------------------------------
    -- craftables  (EXPERIMENTAL)
    --
    -- Lua port attempt of "CraftAncientCoreAndHolyWater". RESULT: addRecipes is
    -- PROVEN to hard-crash this build (AddRow -> convert_lua_table_to_struct ->
    -- push_nameproperty, the same FName fault as awakening). It now REFUSES
    -- instead of crashing, so turning it on just logs why. Adding recipes stays
    -- on PalSchema, and so does this mod, which is gated on those recipes.
    --
    -- fixItems and patchBenches are left on as optional probes of two DIFFERENT
    -- code paths (enum write; Blueprint array append). They are moot for this
    -- mod but tell us whether those writes survive, for future ports. Each logs
    -- "attempting ..." before it runs, so a crash is pinned to one op. Flip one
    -- at a time if curious; leave them off to keep things quiet.
    --
    -- patchBenches also runs from the UE4SS console while stood at a bench:
    --   Peculiarity.get("craftables").patchBenches()
    ----------------------------------------------------------------------
    craftables = {
        enabled = false,         -- master switch (the per-module toggle)

        addRecipes   = false,   -- Part 1: PROVEN FATAL; now refuses. Keep off.
        fixItems     = false,   -- Part 2: enum-write probe (optional, moot here)
        patchBenches = false,   -- Part 3: Blueprint-array probe (optional, moot)
    },

    ----------------------------------------------------------------------
    -- itemspawner
    --
    -- Port of the standalone "PalItemSpawner" mod. Opens Palworld's own debug
    -- item search window and grants the hovered item to your inventory.
    --
    -- Load into a world first, then: menu key, search, hover a row, set the
    -- quantity in the window's spinbox, add key. Safe here because it CALLS
    -- game functions with item names, it does not WRITE name fields.
    --
    -- modifier: ALT | CONTROL | SHIFT, or "" for none. Keys use UE4SS's Key
    -- table spelling (F1..F12, etc.).
    ----------------------------------------------------------------------
    itemspawner = {
        modifier = "ALT",
        menuKey  = "F9",    -- Alt+F9 by default: open the item menu
        addKey   = "F10",   -- Alt+F10 by default: grant the hovered item
    },

    ----------------------------------------------------------------------
    -- probe (investigation only)
    --
    -- ANSWERED, and left configured so the next question starts from a
    -- working setup. This pass found where the game reads item data from:
    --
    --   DA_StaticItemDataAsset        PalStaticItemDataAsset
    --     StaticItemDataMap           MapProperty
    --       -> PalStaticItemDataBase  x1253, plus the Armor / Consume /
    --          Weapon subclasses, 2466 in all, each declaring the same
    --          fields as the DataTable row including FloatValue1 and ID
    --
    -- PalStaticItemDataManager resolved to a class default object only, so
    -- the asset, not the manager, is the thing to reach. That is what
    -- services/staticitemdata.lua indexes and pouchslots now writes.
    --
    -- Re-enable "probe" in core.enabled when there is a new question. Press
    -- the SCAN key first to see which class names are real at runtime, then
    -- the target key. Both write a file next to the game executable.
    ----------------------------------------------------------------------
    probe = {
        key     = "F6",   -- enumerate the targets below
        scanKey = "F7",   -- list matching classes that exist right now

        -- Names taken from the usmap. Any that do not resolve simply report
        -- "no instance found", which is itself the answer.
        targets = {
            "PalStaticItemDataManager",
            "PalStaticItemDataAsset",
            "PalStaticItemDataBase",
            "PalItemIDManager",
        },

        scanIncludeSets = {
            { "staticitemdata" },
            { "pal", "itemdata" },
            { "pal", "itemmanager" },
        },

        outputPath     = "peculiarity-probe.txt",
        propertyLimit  = 0,
        readValues     = false,
        skipProperties = {},

        -- Proven safe on PalGameSetting, and these are plain UObjects too.
        walkChain     = true,
        maxChainDepth = 4,

        -- Nothing to dereference yet: we do not know the field names. Fill
        -- this in once the enumeration names something worth opening, one
        -- entry at a time.
        inspectObjects = {},
    },

}
