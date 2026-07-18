--[[
  data/vanilla_option_bounds.lua
  ------------------------------
  The Min/Max clamps Palworld 1.0 ships for OptionWorldStaticSettings, read
  from the BP_PalOptionSubsystem class default object.

  This is reference data, not configuration. It exists so optionlimits can
  refuse to write a bound that is narrower than vanilla: widening a slider is
  the point, quietly nerfing one is a bug.

  Fields where the game declares no Min are recorded as min = 0.

  If a future patch changes these, the module will start reporting narrowing
  errors for fields that are actually fine. That is the correct failure
  direction: it complains rather than silently clamping your world.
]]

return {
    -- Time
    DayTimeSpeedRate                   = { min = 0.1,    max = 5.0 },
    NightTimeSpeedRate                 = { min = 0.1,    max = 5.0 },

    -- Progression
    ExpRate                            = { min = 0.1,    max = 20.0 },

    -- Capture and spawning
    PalCaptureRate                     = { min = 0.5,    max = 2.0 },
    PalSpawnNumRate                    = { min = 0.5,    max = 3.0 },

    -- Combat
    PalDamageRateAttack                = { min = 0.1,    max = 5.0 },
    PalDamageRateDefense               = { min = 0.1,    max = 5.0 },
    PlayerDamageRateAttack             = { min = 0.1,    max = 5.0 },
    PlayerDamageRateDefense            = { min = 0.1,    max = 5.0 },

    -- Player survival
    PlayerStomachDecreaceRate          = { min = 0.1,    max = 5.0 },
    PlayerStaminaDecreaceRate          = { min = 0.1,    max = 5.0 },
    PlayerAutoHPRegeneRate             = { min = 0.1,    max = 5.0 },
    PlayerAutoHpRegeneRateInSleep      = { min = 0.1,    max = 5.0 },

    -- Pal survival
    PalStomachDecreaceRate             = { min = 0.1,    max = 5.0 },
    PalStaminaDecreaceRate             = { min = 0.1,    max = 5.0 },
    PalAutoHPRegeneRate                = { min = 0.1,    max = 5.0 },
    PalAutoHpRegeneRateInSleep         = { min = 0.1,    max = 5.0 },

    -- Building
    BuildObjectDamageRate              = { min = 0.5,    max = 3.0 },
    BuildObjectDeteriorationDamageRate = { min = 0,      max = 10.0 },

    -- Gathering
    CollectionDropRate                 = { min = 0.5,    max = 3.0 },
    CollectionObjectHpRate             = { min = 0.5,    max = 3.0 },
    CollectionObjectRespawnSpeedRate   = { min = 0.5,    max = 3.0 },
    EnemyDropItemRate                  = { min = 0.5,    max = 3.0 },

    -- Dropped items
    DropItemMaxNum                     = { min = 0,      max = 5000 },
    DropItemMaxNum_UNKO                = { min = 0,      max = 300 },

    -- Work
    WorkSpeedRate                      = { min = 0.1,    max = 5.0 },
    MonsterFarmActionSpeedRate         = { min = 0.5,    max = 3.0 },

    -- Guild
    AutoResetGuildTimeNoOnlinePlayers  = { min = 1,      max = 1000 },
    GuildPlayerMaxNum                  = { min = 1,      max = 100 },

    -- Base camps
    BaseCampMaxNumInGuild              = { min = 2,      max = 10 },
    BaseCampWorkerMaxNum               = { min = 1,      max = 50 },

    -- Eggs
    PalEggDefaultHatchingTime          = { min = 0,      max = 240 },

    -- Items
    ItemWeightRate                     = { min = 0,      max = 10.0 },
    ItemCorruptionMultiplier           = { min = 0,      max = 10.0 },
    EquipmentDurabilityDamageRate      = { min = 0,      max = 5.0 },

    -- Server / performance
    autoSaveSpan                       = { min = 30,     max = 1800 },
    SupplyDropSpan                     = { min = 1,      max = 999 },
    ServerReplicatePawnCullDistance    = { min = 5000.0, max = 15000.0 },
}