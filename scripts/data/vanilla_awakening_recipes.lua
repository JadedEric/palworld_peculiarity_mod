--[[
  data/vanilla_awakening_recipes.lua
  ----------------------------------
  The nine Pal awakening recipes as Palworld 1.0 ships them, read from
  DT_ItemRecipeDataTable_Common (Pal/Content/Pal/DataTable/Item), row key ==
  Product_Id.

  Reference data, not configuration. It exists so the `awakening` module can
  refuse to write a recipe that is MORE expensive than vanilla: discounting
  awakening is the point, quietly inflating it is a bug. Exactly the reasoning
  behind data/vanilla_option_bounds.lua.

  Every row is identical in shape:

      Material1 = PalAwakening_Material_<Element>  x 50   (the element-matched
                  gem; an EXISTING item id, not a new item, so we only change a
                  count and never need PalSchema to introduce anything)
      Material2 = WorldTreeHolyWater              x 10
      WorkAmount = 30000

  The gem id differs per row and is recorded so the module can notice a build
  where a row was renamed rather than writing blindly against stale names.

  If a future patch changes these numbers, the module starts reporting
  "increase" refusals for recipes that are actually fine. That is the correct
  failure direction: it complains rather than silently applying stale values.
]]

-- gem      = Material1_Id, the element-matched gem for that recipe
-- gemCount = Material1_Count (vanilla 50)
-- holyWater / holyWaterCount = Material2 (vanilla WorldTreeHolyWater x 10)
-- work     = WorkAmount (vanilla 30000)
local HOLY  = "WorldTreeHolyWater"
local GEMS  = 50
local HOLYS = 10
local WORK  = 30000

local function recipe(gem)
    return { gem = gem, gemCount = GEMS, holyWater = HOLY, holyWaterCount = HOLYS, work = WORK }
end

return {
    PalAwakening_Water    = recipe("PalAwakening_Material_Water"),
    PalAwakening_Electric = recipe("PalAwakening_Material_Electric"),
    PalAwakening_Ground   = recipe("PalAwakening_Material_Ground"),
    PalAwakening_Grass    = recipe("PalAwakening_Material_Grass"),
    PalAwakening_Fire     = recipe("PalAwakening_Material_Fire"),
    PalAwakening_Ice      = recipe("PalAwakening_Material_Ice"),
    PalAwakening_Dragon   = recipe("PalAwakening_Material_Dragon"),
    PalAwakening_Dark     = recipe("PalAwakening_Material_Dark"),
    PalAwakening_Neutral  = recipe("PalAwakening_Material_Neutral"),
}
