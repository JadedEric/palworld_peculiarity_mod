--[[
  settings.lua
  ------------
  The only file you edit to configure Peculiarity.

  Each top-level key matches a unit name. Anything you leave out falls back to
  that unit's declared defaults, so this file only ever needs to hold the
  values you actually want to change.

  Unknown keys and wrong types are reported in the UE4SS log rather than
  failing silently, so check the log after editing.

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
    -- probe (investigation only)
    --
    -- Hunting the base camp visuals. The functional range change works, so
    -- the ring now actively misleads. Four surfaces to find:
    --   * the ring itself           AreaRange / AreaRange1 components
    --   * the Pal limit volume      PalLimitVolumeBox
    --   * the placement preview     PalBoxSpawnerPlacementTool.BoxExtent
    --   * the in-base UI            PalUIInsideBaseCampCanvas.palboxAreaRange
    --
    -- The placement preview is not cosmetic: it gates where a new Palbox may
    -- be put, so a vanilla-sized one can stop you spacing bases to match the
    -- widened radius.
    --
    -- Stand in your base with the Palbox placed before pressing F10, or the
    -- build objects will not exist to enumerate.
    ----------------------------------------------------------------------
    probe = {
        key     = "F10",
        scanKey = "F11",

        -- Narrowed: PalBuildObjectBaseCampPoint resolves to the same
        -- object as the Palbox blueprint, and the storage/placement classes
        -- only exist while placing, so they need a separate pass.
        targets = {
            "BP_BuildObject_PalBoxV2_C",
        },

        scanIncludeSets = {
            { "palbox" },
            { "pal", "storage" },
            { "pal", "buildobject" },
        },

        outputPath     = "peculiarity-probe.txt",
        propertyLimit  = 0,
        readValues     = false,
        skipProperties = {},

        -- Proven safe on PalGameSetting, and these classes inherit most of
        -- what we care about.
        walkChain     = true,
        maxChainDepth = 4,

        -- Named components to identify, one at a time. Exhaustively
        -- dereferencing every property crashed the game; this touches only
        -- these six, each announced before it is read. If it crashes, the
        -- last line of the report names the offender: remove it and re-run.
        inspectObjects = {
            "AreaRange",
            "AreaRange1",
            "PalLimitVolumeBox",
            "BuildWorkableBounds",
            "CannotOverlapArea",
            "space",
        },
    },

}