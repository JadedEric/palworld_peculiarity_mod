--[[
  data/craftable_recipes.lua
  --------------------------
  Reference data for the experimental `craftables` module: the Lua port target
  of the "CraftAncientCoreAndHolyWater" PalSchema mod. Mirrored from that mod's
  three JSON files so the module reads documented values, not inline literals.

  Unlike awakening/basetasks (which only zero numeric counts on existing rows),
  applying this needs writes this UE4SS build is NOT known to survive:
    * recipes   - these products have no vanilla recipe row, so they are ADDED
                  (AddRow) with FName Material ids. FName writes crashed
                  awakening; AddRow is untested.
    * itemFixes - TypeB is an EPalItemTypeB enum, written by name. Untested.
    * benches   - appending an enum into a nested struct array on a Blueprint
                  CDO/instance. The least certain of the three.

  See modules/craftables.lua. This is data to try, not a proven pattern.
]]

return {

    -- Part 1: rows to add to DT_ItemRecipeDataTable_Common (verified absent
    -- from the vanilla export, so these are additions, not edits).
    recipes = {
        WorldTreeHolyWater = {
            Product_Id = "WorldTreeHolyWater", Product_Count = 1,
            WorkAmount = 500, WorkableAttribute = 5, UnlockItemID = "None",
            Material1_Id = "Pal_crystal_S", Material1_Count = 20,
            Material2_Id = "PalFluid",      Material2_Count = 10,
            Material3_Id = "None", Material3_Count = 0,
            Material4_Id = "None", Material4_Count = 0,
            Material5_Id = "None", Material5_Count = 0,
            EnergyType = "None", EnergyAmount = 0, CraftExpRate = 1.0,
        },
        PalFluid = {
            Product_Id = "PalFluid", Product_Count = 1,
            WorkAmount = 100, WorkableAttribute = 5, UnlockItemID = "None",
            Material1_Id = "Pal_crystal_S", Material1_Count = 3,
            Material2_Id = "None", Material2_Count = 0,
            Material3_Id = "None", Material3_Count = 0,
            Material4_Id = "None", Material4_Count = 0,
            Material5_Id = "None", Material5_Count = 0,
            EnergyType = "None", EnergyAmount = 0, CraftExpRate = 1.0,
        },
        AncientParts2 = {
            Product_Id = "AncientParts2", Product_Count = 1,
            WorkAmount = 2000, WorkableAttribute = 5, UnlockItemID = "None",
            Material1_Id = "PalCrystal_Ex", Material1_Count = 30,
            Material2_Id = "StealIngot",    Material2_Count = 20,
            Material3_Id = "CarbonFiber",   Material3_Count = 15,
            Material4_Id = "None", Material4_Count = 0,
            Material5_Id = "None", Material5_Count = 0,
            EnergyType = "None", EnergyAmount = 0, CraftExpRate = 1.0,
        },
    },

    -- Part 2: item re-categorisation on the item data table. TypeB is an
    -- EPalItemTypeB enum (written by name); Rank is an int (safe).
    itemFixes = {
        WorldTreeHolyWater = { TypeB = "ConsumeWorldTreeHolyWater", Rank = 3 },
        AncientParts2      = { TypeB = "MaterialProccessing",       Rank = 2 },
        PalFluid           = { TypeB = "MaterialProccessing" },
    },

    -- Part 3: benches whose converter filter must accept the holy-water type.
    -- The enum value appended into ItemConverterParameter.TargetTypesB.Items.
    workbenchEnum = "EPalItemTypeB::ConsumeWorldTreeHolyWater",
    workbenches = {
        "BP_BuildObject_WorkBench_C",
        "BP_BuildObject_Factory_Comfortable_01_C",
        "BP_BuildObject_Factory_Comfortable_02_C",
        "BP_BuildObject_Factory_Hard_01_C",
        "BP_BuildObject_Factory_Hard_02_C",
        "BP_BuildObject_Factory_Hard_03_C",
        "BP_BuildObject_Factory_Hard_4_C",
        "BP_BuildObject_AncientWorkBench_C",
    },
}
