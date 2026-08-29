---@diagnostic disable: undefined-global
---@diagnostic disable: undefined-field
--[[
  modules/itemspawner.lua
  -----------------------
  Port of the standalone "PalItemSpawner" UE4SS mod into a Peculiarity unit.

  What it does: opens Palworld's built-in debug item search window, then grants
  the hovered item (at the quantity in the window's spinbox) to your local
  inventory. Two configurable keybinds; default Alt+F9 (menu) and Alt+F10
  (grant). Load into a world first, then Alt+F9, search, hover a row, Alt+F10.

  Why this one ports cleanly when craftables did not: it never WRITES an FName
  into a struct or DataTable row (the operation that crashes this build). It
  CALLS game functions passing FName arguments (GetItem, CountItemNum,
  AddItem...), a different and safe path. So it is all live-object calls and UI
  reads, the kind of work Lua does well here.

  House-style note: the helpers below are kept close to the upstream mod on
  purpose. They are a tuned cascade of fallbacks (cheat manager, then several
  inventory / network / console routes) validated against the live game, so
  they are ported near-verbatim for auditability rather than rewritten. The
  framework seam is only at the edges: logging goes through ctx.log, the
  keybinds and entry points come from settings, and teardown makes the old
  callbacks inert so a reload does not leave two binds firing per press.
]]

local UEHelpers = nil
do
    local ok_helpers, helpers = pcall(require, "UEHelpers")
    if ok_helpers then
        UEHelpers = helpers
    end
end

-- Set in setup() so the near-verbatim helpers can log through the unit's
-- scoped logger. Until then (should not happen) they fall back to print.
local scopedLog

local function log(message)
    if scopedLog then
        scopedLog.info(tostring(message))
    else
        print(string.format("[itemspawner] %s\n", tostring(message)))
    end
end

local function safe(label, callback)
    local ok, result = pcall(callback)
    if not ok then
        -- Per-attempt read failures are noise; keep them at debug so the info
        -- log stays the grant outcomes the upstream README promises.
        if scopedLog then
            scopedLog.debug(label .. " failed: " .. tostring(result))
        else
            print(string.format("[itemspawner] %s failed: %s\n", label, tostring(result)))
        end
        return nil
    end

    return result
end

local function unwrap(value)
    return value
end

local function is_valid(value)
    if value == nil then
        return false
    end

    local ok_has, has_method = pcall(function()
        return value.IsValid
    end)

    if ok_has and has_method ~= nil then
        local ok, result = pcall(function()
            return value:IsValid()
        end)
        return ok and result == true
    end

    return true
end

local function object_name(value)
    if not is_valid(value) then
        return "<invalid>"
    end

    return safe("object name", function()
        if value.GetFullName ~= nil then
            return value:GetFullName()
        end
        if value.GetName ~= nil then
            return value:GetName()
        end
        return tostring(value)
    end) or tostring(value)
end

local function static_find(path)
    if StaticFindObject == nil then
        return nil
    end

    local object = safe("StaticFindObject(" .. path .. ")", function()
        return StaticFindObject(path)
    end)

    if is_valid(object) then
        return object
    end

    return nil
end

local function find_first(class_name)
    if FindFirstOf == nil then
        return nil
    end

    local object = safe("FindFirstOf(" .. class_name .. ")", function()
        return FindFirstOf(class_name)
    end)

    if is_valid(object) then
        return object
    end

    return nil
end

local function find_all(class_name)
    if FindAllOf == nil then
        return {}
    end

    local objects = safe("FindAllOf(" .. class_name .. ")", function()
        return FindAllOf(class_name)
    end)

    if objects == nil then
        return {}
    end

    return objects
end

local function get_player_controller()
    if UEHelpers ~= nil then
        local controller = safe("UEHelpers.GetPlayerController", function()
            return UEHelpers.GetPlayerController()
        end)
        if is_valid(controller) then
            return controller
        end
    end

    local controller = find_first("PalPlayerController") or find_first("PlayerController")
    if is_valid(controller) then
        return controller
    end

    return nil
end

local function get_world_context()
    if UEHelpers ~= nil then
        local world = safe("UEHelpers.GetWorldContextObject", function()
            return UEHelpers.GetWorldContextObject()
        end)
        if is_valid(world) then
            return world
        end
    end

    local controller = get_player_controller()
    if is_valid(controller) then
        return controller
    end

    return find_first("World") or find_first("GameInstance")
end

local function get_pal_utility()
    return static_find("/Script/Pal.Default__PalUtility")
        or static_find("PalUtility /Script/Pal.Default__PalUtility")
end

local function get_pal_cheat_manager_from_utility()
    local utility = get_pal_utility()
    local context = get_world_context()

    if not is_valid(utility) or not is_valid(context) then
        return nil
    end

    local manager = safe("PalUtility.GetPalCheatManager", function()
        return utility:GetPalCheatManager(context)
    end)

    if is_valid(manager) then
        return manager
    end

    return nil
end

local function get_existing_cheat_manager()
    local manager = get_pal_cheat_manager_from_utility()
    if is_valid(manager) then
        return manager, "PalUtility.GetPalCheatManager"
    end

    local controller = get_player_controller()
    if is_valid(controller) then
        manager = safe("PlayerController.CheatManager", function()
            return controller.CheatManager
        end)
        if is_valid(manager) then
            return manager, "PlayerController.CheatManager"
        end
    end

    manager = find_first("BP_PalCheatManager_C") or find_first("PalCheatManager")
    if is_valid(manager) then
        return manager, "FindFirstOf"
    end

    return nil, "not found"
end

local function find_pal_cheat_manager_class()
    local class_candidates = {
        "/Game/Pal/Blueprint/System/BP_PalCheatManager.BP_PalCheatManager_C",
        "BlueprintGeneratedClass /Game/Pal/Blueprint/System/BP_PalCheatManager.BP_PalCheatManager_C"
    }

    for _, path in ipairs(class_candidates) do
        local object = static_find(path)
        if is_valid(object) then
            log("found Pal cheat manager class candidate: " .. object_name(object))
            return object
        end
    end

    local default_candidates = {
        "/Game/Pal/Blueprint/System/BP_PalCheatManager.Default__BP_PalCheatManager_C",
        "BP_PalCheatManager_C /Game/Pal/Blueprint/System/BP_PalCheatManager.Default__BP_PalCheatManager_C"
    }

    for _, path in ipairs(default_candidates) do
        local default_object = static_find(path)
        if is_valid(default_object) then
            local class = safe("GetClass from " .. path, function()
                return default_object:GetClass()
            end)
            if is_valid(class) then
                log("using class from Pal cheat manager default object: " .. object_name(class))
                return class
            end
        end
    end

    return nil
end

local function ensure_pal_cheat_manager()
    local existing, source = get_existing_cheat_manager()
    if is_valid(existing) then
        log("cheat manager already present via " .. source .. ": " .. object_name(existing))
        return existing
    end

    local controller = get_player_controller()
    if not is_valid(controller) then
        log("no valid player controller yet")
        return nil
    end

    local class = find_pal_cheat_manager_class()
    if not is_valid(class) then
        class = safe("PlayerController.CheatClass", function()
            return controller.CheatClass
        end)
    end

    if not is_valid(class) then
        log("no usable cheat manager class found")
        return nil
    end

    if StaticConstructObject == nil then
        log("StaticConstructObject unavailable; cannot construct cheat manager")
        return nil
    end

    local manager = safe("construct cheat manager", function()
        return StaticConstructObject(class, controller, 0, 0, 0, nil, false, false, nil)
    end)

    if not is_valid(manager) then
        log("constructed cheat manager was invalid")
        return nil
    end

    safe("assign PlayerController.CheatClass", function()
        controller.CheatClass = class
    end)

    safe("assign PlayerController.CheatManager", function()
        controller.CheatManager = manager
    end)

    log("constructed cheat manager: " .. object_name(manager))
    return manager
end

local function call_cheat(function_name)
    local manager = ensure_pal_cheat_manager()
    if not is_valid(manager) then
        log(function_name .. ": no cheat manager")
        return
    end

    local callable = nil
    local ok_get, result = pcall(function()
        return manager[function_name]
    end)

    if ok_get then
        callable = result
    end

    if callable == nil then
        log(function_name .. ": function not exposed on " .. object_name(manager))
        return
    end

    local ok, result = pcall(function()
        return callable(manager)
    end)

    if ok then
        log(function_name .. ": called successfully")
    else
        log(function_name .. ": call failed: " .. tostring(result))
    end
end

local function make_fname(value)
    if UEHelpers ~= nil and UEHelpers.FindOrAddFName ~= nil then
        return UEHelpers.FindOrAddFName(value)
    end

    if FName ~= nil and EFindName ~= nil then
        return FName(value, EFindName.FNAME_Add)
    end

    return value
end

local function get_kismet_system_library()
    return static_find("/Script/Engine.Default__KismetSystemLibrary")
        or static_find("KismetSystemLibrary /Script/Engine.Default__KismetSystemLibrary")
end

local function try_execute_console_command(command)
    local kismet = get_kismet_system_library()
    if not is_valid(kismet) then
        return false, "KismetSystemLibrary unavailable"
    end

    local context = get_world_context()
    if not is_valid(context) then
        return false, "world context unavailable"
    end

    local controller = get_player_controller()
    local callable = safe("read ExecuteConsoleCommand", function()
        return kismet.ExecuteConsoleCommand
    end)

    if callable == nil then
        return false, "ExecuteConsoleCommand unavailable"
    end

    local ok, result = pcall(function()
        return callable(kismet, context, command, controller)
    end)

    if ok then
        return true, result
    end

    return false, result
end

local function try_player_debug_command(command)
    local controller = get_player_controller()
    if not is_valid(controller) then
        return false, "player controller unavailable"
    end

    local callable = safe("read Debug_CheatCommand_ToServer", function()
        return controller.Debug_CheatCommand_ToServer
    end)

    if callable == nil then
        return false, "Debug_CheatCommand_ToServer unavailable"
    end

    local ok, result = pcall(function()
        return callable(controller, command)
    end)

    if ok then
        return true, result
    end

    return false, result
end

local function get_pal_player_state()
    local controller = get_player_controller()
    if not is_valid(controller) then
        return nil, "player controller unavailable"
    end

    local state = safe("PalPlayerController.GetPalPlayerState", function()
        if controller.GetPalPlayerState ~= nil then
            return controller:GetPalPlayerState()
        end

        return nil
    end)

    if is_valid(state) then
        return state, "PalPlayerController.GetPalPlayerState"
    end

    state = safe("PlayerController.PlayerState", function()
        return controller.PlayerState
    end)

    if is_valid(state) then
        return state, "PlayerController.PlayerState"
    end

    return nil, "player state unavailable"
end

local function get_local_inventory_data()
    local utility = get_pal_utility()
    local context = get_world_context()

    if is_valid(utility) and is_valid(context) then
        local inventory = safe("PalUtility.GetLocalInventoryData", function()
            if utility.GetLocalInventoryData ~= nil then
                return utility:GetLocalInventoryData(context)
            end

            return nil
        end)

        if is_valid(inventory) then
            return inventory, "PalUtility.GetLocalInventoryData"
        end
    end

    local state, state_source = get_pal_player_state()
    if is_valid(state) then
        local inventory = safe("PlayerState.GetInventoryData", function()
            if state.GetInventoryData ~= nil then
                return state:GetInventoryData()
            end

            return state.InventoryData
        end)

        if is_valid(inventory) then
            return inventory, state_source .. ".GetInventoryData"
        end
    end

    return nil, "inventory data unavailable"
end

local function get_inventory_item_count(inventory, item_id)
    if not is_valid(inventory) then
        return nil, "inventory unavailable"
    end

    local callable = safe("read CountItemNum", function()
        return inventory.CountItemNum
    end)

    if callable == nil then
        return nil, "CountItemNum unavailable"
    end

    local ok, result = pcall(function()
        return callable(inventory, make_fname(item_id))
    end)

    if not ok then
        return nil, result
    end

    local count = tonumber(result) or tonumber(tostring(result))
    if count == nil then
        return nil, "CountItemNum returned " .. tostring(result)
    end

    return count, nil
end

local function read_local_inventory_count(item_id)
    local inventory, inventory_source = get_local_inventory_data()
    if not is_valid(inventory) then
        return nil, inventory_source
    end

    local count, error_message = get_inventory_item_count(inventory, item_id)
    if count == nil then
        return nil, tostring(inventory_source) .. ": " .. tostring(error_message)
    end

    return count, inventory_source
end

local function try_verified_item_add(item, method_label, callback)
    local before, before_source = read_local_inventory_count(item.id)
    local ok, result = callback()

    if not ok then
        return false, method_label .. " failed: " .. tostring(result)
    end

    local after, after_source = read_local_inventory_count(item.id)

    if before ~= nil and after ~= nil then
        local detail = item.id .. " count " .. tostring(before) .. " -> " .. tostring(after)
        if after > before then
            return true, method_label .. " changed inventory (" .. detail .. ")"
        end

        return false, method_label .. " returned but inventory did not change (" .. detail .. ")"
    end

    return true, method_label .. " returned; inventory count unavailable before/after ("
        .. tostring(before_source) .. " / " .. tostring(after_source) .. ")"
end

local function try_direct_get_item(manager, item)
    local callable = safe("read GetItem", function()
        return manager.GetItem
    end)

    if callable == nil then
        return false, "GetItem unavailable"
    end

    return try_verified_item_add(item, "PalCheatManager.GetItem", function()
        return pcall(function()
            return callable(manager, make_fname(item.id), item.count)
        end)
    end)
end

local function try_inventory_add_item_method(item, method_name)
    local inventory, inventory_source = get_local_inventory_data()
    if not is_valid(inventory) then
        return false, tostring(inventory_source)
    end

    local callable = safe("read " .. method_name, function()
        return inventory[method_name]
    end)

    if callable == nil then
        return false, method_name .. " unavailable"
    end

    return try_verified_item_add(item, "Inventory." .. method_name .. " via " .. inventory_source, function()
        local ok, result = pcall(function()
            if method_name == "AddItem_ServerInternal" then
                return callable(inventory, make_fname(item.id), item.count, false, 0.0, true)
            end

            return callable(inventory, make_fname(item.id), item.count, false)
        end)

        if ok then
            safe("RequestForceMarkAllDirty", function()
                if inventory.RequestForceMarkAllDirty ~= nil then
                    inventory:RequestForceMarkAllDirty(true)
                end
            end)
        end

        return ok, result
    end)
end

local function get_network_player_component()
    local transmitter = find_first("PalNetworkTransmitter") or find_first("APalNetworkTransmitter")
    if is_valid(transmitter) then
        local player_component = safe("PalNetworkTransmitter.GetPlayer", function()
            if transmitter.GetPlayer ~= nil then
                return transmitter:GetPlayer()
            end

            return transmitter.Player
        end)

        if is_valid(player_component) then
            return player_component, "PalNetworkTransmitter.GetPlayer"
        end
    end

    local player_component = find_first("PalNetworkPlayerComponent") or find_first("UPalNetworkPlayerComponent")
    if is_valid(player_component) then
        return player_component, "FindFirstOf"
    end

    return nil, "network player component unavailable"
end

local function try_network_request_add_item(item)
    local player_component, component_source = get_network_player_component()
    if not is_valid(player_component) then
        return false, tostring(component_source)
    end

    local callable = safe("read RequestAddItem_ToServer", function()
        return player_component.RequestAddItem_ToServer
    end)

    if callable == nil then
        return false, "RequestAddItem_ToServer unavailable"
    end

    return try_verified_item_add(item, "NetworkPlayer.RequestAddItem_ToServer via " .. component_source, function()
        return pcall(function()
            return callable(player_component, make_fname(item.id), item.count, false)
        end)
    end)
end

local function try_command_item_add(item, method_label, command, executor)
    return try_verified_item_add(item, method_label, function()
        local ok, result = executor(command)
        return ok, result
    end)
end

local function try_item_add_paths(item, source)
    local command = "GetItem " .. item.id .. " " .. tostring(item.count)

    local manager = ensure_pal_cheat_manager()
    if is_valid(manager) then
        local ok, result = try_direct_get_item(manager, item)
        if ok then
            log(source .. ": " .. result)
            return true
        end

        log(source .. ": " .. tostring(result))
    else
        log(source .. ": PalCheatManager.GetItem skipped; no cheat manager")
    end

    local ok, result = try_inventory_add_item_method(item, "RequestAddItem_ForDebug")
    if ok then
        log(source .. ": " .. result)
        return true
    end

    log(source .. ": " .. tostring(result))

    ok, result = try_inventory_add_item_method(item, "AddItem_ServerInternal")
    if ok then
        log(source .. ": " .. result)
        return true
    end

    log(source .. ": " .. tostring(result))

    ok, result = try_network_request_add_item(item)
    if ok then
        log(source .. ": " .. result)
        return true
    end

    log(source .. ": " .. tostring(result))

    ok, result = try_command_item_add(item, "Debug_CheatCommand_ToServer " .. command, command, try_player_debug_command)
    if ok then
        log(source .. ": " .. result)
        return true
    end

    log(source .. ": " .. tostring(result))

    ok, result = try_command_item_add(item, "ExecuteConsoleCommand " .. command, command, try_execute_console_command)
    if ok then
        log(source .. ": " .. result)
        return true
    end

    log(source .. ": " .. tostring(result))
    return false
end

local function is_probably_cdo(object)
    local name = object_name(object)
    return name:find("Default__", 1, true) ~= nil
end

local function find_debug_item_window()
    local fallback = nil

    for _, raw in pairs(find_all("WBP_DebugItemSearchWindow_C")) do
        local window = unwrap(raw)
        if is_valid(window) and not is_probably_cdo(window) then
            local visible = safe("WBP_DebugItemSearchWindow.IsVisible", function()
                if window.IsVisible ~= nil then
                    return window:IsVisible()
                end

                return true
            end)

            if visible == true then
                return window
            end

            fallback = fallback or window
        end
    end

    local first = find_first("WBP_DebugItemSearchWindow_C")
    if is_valid(first) and not is_probably_cdo(first) then
        return first
    end

    return fallback
end

local function get_debug_item_list(window)
    if not is_valid(window) then
        return nil
    end

    local list = safe("read WBP_IngameMenu_ItemSearchList", function()
        return window.WBP_IngameMenu_ItemSearchList
    end)

    if is_valid(list) then
        return unwrap(list)
    end

    return nil
end

local function get_debug_item_slot(list)
    if not is_valid(list) then
        return nil
    end

    local slot = safe("read LastHoverSlot", function()
        return list.LastHoverSlot
    end)

    if is_valid(slot) then
        return unwrap(slot), "LastHoverSlot"
    end

    slot = safe("call GetLastFocusSlot", function()
        if list.GetLastFocusSlot ~= nil then
            return list:GetLastFocusSlot()
        end

        return nil
    end)

    if is_valid(slot) then
        return unwrap(slot), "GetLastFocusSlot"
    end

    return nil, "none"
end

local function value_to_string(value)
    if value == nil then
        return nil
    end

    local to_string = nil
    local ok_get, result = pcall(function()
        return value.ToString
    end)

    if ok_get then
        to_string = result
    end

    if to_string ~= nil then
        local ok_call, text = pcall(function()
            return value:ToString()
        end)

        if ok_call and text ~= nil then
            return tostring(text)
        end
    end

    return tostring(value)
end

local function read_slot_item_info(slot)
    if not is_valid(slot) then
        return nil
    end

    local item_info = safe("read slot Item Info", function()
        return slot["Item Info"]
    end)

    if item_info == nil then
        item_info = safe("read slot.ItemInfo", function()
            return slot.ItemInfo
        end)
    end

    if item_info == nil then
        return nil
    end

    local item_id = safe("read ItemInfo.ItemId", function()
        return item_info.ItemId
    end)

    local static_id = nil
    if item_id ~= nil then
        static_id = safe("read ItemInfo.ItemId.StaticId", function()
            return item_id.StaticId
        end)
    end

    local static_id_text = value_to_string(static_id)
    if static_id_text == nil or static_id_text == "" or static_id_text == "None" then
        return nil
    end

    local num = safe("read ItemInfo.Num", function()
        return item_info.Num
    end)

    return {
        id = static_id_text,
        count = tonumber(num) or 1
    }
end

local function read_debug_window_count(window, fallback)
    local fallback_count = tonumber(fallback) or 1
    if fallback_count < 1 then
        fallback_count = 1
    end

    if not is_valid(window) then
        return fallback_count
    end

    local spinbox = safe("read SpinBox_37", function()
        return window.SpinBox_37
    end)

    if not is_valid(spinbox) then
        return fallback_count
    end

    local value = safe("SpinBox_37.GetValue", function()
        if spinbox.GetValue ~= nil then
            return spinbox:GetValue()
        end

        return nil
    end)

    local count = tonumber(value)
    if count == nil then
        return fallback_count
    end

    count = math.floor(count)
    if count < 1 then
        return fallback_count
    end

    return count
end

local function get_slot_item_summary(slot)
    if not is_valid(slot) then
        return "<no slot>"
    end

    local item_info = read_slot_item_info(slot)
    if item_info ~= nil then
        return item_info.id .. " x" .. tostring(item_info.count)
    end

    return object_name(slot)
end

local function spawn_debug_item_slot(slot, source)
    slot = unwrap(slot)

    if not is_valid(slot) then
        log(source .. ": no hovered/focused item slot")
        return false
    end

    local window = find_debug_item_window()
    if not is_valid(window) then
        log(source .. ": item menu is not open")
        return false
    end

    local item_info = read_slot_item_info(slot)
    if item_info ~= nil then
        local count = read_debug_window_count(window, item_info.count)
        if try_item_add_paths({ id = item_info.id, count = count }, source) then
            return true
        end

        log(source .. ": item add paths failed; falling back to OnClickedSlotInternal")
    else
        log(source .. ": could not read slot Item Info; falling back to OnClickedSlotInternal")
    end

    local callable = safe("read OnClickedSlotInternal", function()
        return window.OnClickedSlotInternal
    end)

    if callable == nil then
        log(source .. ": OnClickedSlotInternal is not exposed on " .. object_name(window))
        return false
    end

    local ok, result = pcall(function()
        return callable(window, slot)
    end)

    if ok then
        log(source .. ": called OnClickedSlotInternal using " .. get_slot_item_summary(slot))
        return true
    end

    log(source .. ": OnClickedSlotInternal failed: " .. tostring(result))
    return false
end

local function spawn_hovered_debug_item()
    local window = find_debug_item_window()
    if not is_valid(window) then
        log("item spawn: open the item menu first with the menu key")
        return
    end

    local list = get_debug_item_list(window)
    if not is_valid(list) then
        log("item spawn: item search list not found on " .. object_name(window))
        return
    end

    local slot, source = get_debug_item_slot(list)
    if not is_valid(slot) then
        log("item spawn: hover an item row first; no usable slot found (" .. source .. ")")
        return
    end

    spawn_debug_item_slot(slot, "item spawn from " .. source)
end

-- Read-only diagnostic for the "translate/remove the Japanese labels" question.
-- Those labels (個数, the checkbox) are TextBlock/CheckBox widgets on the WINDOW,
-- not on the item-row slots, so we dump the window's fields as well as a hovered
-- slot's. Names and types ONLY: enumerating is safe, dereferencing property
-- VALUES in a loop is what hard-crashes, so we read no values here. The
-- ObjectProperty entries are the child widgets (TextBlocks, the checkbox); the
-- ones we want are whatever holds those labels, to SetText into English.
local function dump_text_fields(object, label)
    if not is_valid(object) then
        log("inspect: " .. label .. " unavailable")
        return
    end

    local clsName = safe(label .. " class", function()
        return object:GetClass():GetFName():ToString()
    end)
    log(string.format("inspect: %s class = %s", label, tostring(clsName)))

    local ok = pcall(function()
        local class = object:GetClass()
        local depth = 0
        while class and depth < 4 do
            depth = depth + 1

            local levelName = safe("level name", function()
                return class:GetFName():ToString()
            end) or "<level>"

            if type(class.ForEachProperty) ~= "function" then break end

            class:ForEachProperty(function(property)
                local pname = safe("prop name", function()
                    return property:GetFName():ToString()
                end)
                local ptype = safe("prop type", function()
                    return property:GetClass():GetFName():ToString()
                end)
                if ptype == "ObjectProperty" or ptype == "TextProperty" or ptype == "StrProperty" then
                    log(string.format("  [%s] %s : %s", levelName, tostring(pname), tostring(ptype)))
                end
            end)

            if type(class.GetSuperStruct) ~= "function" then break end
            local super = safe("super struct", function() return class:GetSuperStruct() end)
            if not super then break end
            class = super
        end
    end)

    if not ok then
        log("inspect: " .. label .. " enumeration errored")
    end
end

local function inspect_debug_window()
    local window = find_debug_item_window()
    if not is_valid(window) then
        log("inspect: open the item menu first with the menu key")
        return
    end

    log("inspect: --- window chrome (個数 and the checkbox label live here) ---")
    dump_text_fields(window, "window")

    local list = get_debug_item_list(window)
    local slot = is_valid(list) and (get_debug_item_slot(list)) or nil
    if is_valid(slot) then
        local info = read_slot_item_info(slot)
        log("inspect: hovered item = "
            .. (info and (info.id .. " x" .. tostring(info.count)) or "<unknown>"))
        log("inspect: --- hovered slot (item-row text) ---")
        dump_text_fields(slot, "slot")
    else
        log("inspect: no hovered slot (fine; the window labels are what we are after)")
    end
end

local function run_on_game_thread(callback)
    if ExecuteInGameThread ~= nil then
        ExecuteInGameThread(callback)
    else
        callback()
    end
end

-- == Unit ====================================================================

return {
    service  = false,
    requires = {},

    defaults = {
        -- ALT | CONTROL | SHIFT, or "" for no modifier.
        modifier = "ALT",

        -- Key names as UE4SS's Key table spells them.
        menuKey = "F9",   -- opens the debug item search window
        addKey  = "F10",  -- grants the hovered item to your inventory
    },

    setup = function(ctx)
        scopedLog = ctx.log
        local settings = ctx.settings

        ctx.state.stopped = false

        local function resolveModifier(name)
            if not name or name == "" then return nil end
            if type(ModifierKey) ~= "table" then return nil end
            return ModifierKey[name]
        end

        local modValue = resolveModifier(settings.modifier)
        if settings.modifier ~= "" and modValue == nil then
            ctx.log.warn(string.format("modifier '%s' not recognised; binding with no modifier",
                tostring(settings.modifier)))
        end
        local modLabel = (modValue ~= nil) and (settings.modifier .. "+") or ""

        local openMenu   = function() call_cheat("DebugItemWindow") end
        local addHovered = spawn_hovered_debug_item

        -- Guard the entry points so a reload's stale callbacks no-op instead of
        -- firing alongside the fresh ones.
        local function guarded(fn)
            return function()
                if ctx.state.stopped then return end
                run_on_game_thread(fn)
            end
        end

        local function bind(keyName, label, fn)
            if type(RegisterKeyBind) ~= "function"
                or type(Key) ~= "table" or Key[keyName] == nil then
                ctx.log.warn(string.format("keybind unavailable for '%s' (%s)",
                    tostring(keyName), label))
                return
            end

            local cb = function()
                if ctx.state.stopped then return end
                ctx.log.info(modLabel .. keyName)
                run_on_game_thread(fn)
            end

            local ok
            if modValue ~= nil then
                ok = pcall(RegisterKeyBind, Key[keyName], { modValue }, cb)
            else
                ok = pcall(RegisterKeyBind, Key[keyName], cb)
            end

            if ok then
                ctx.log.info(string.format("press %s%s to %s", modLabel, keyName, label))
            else
                ctx.log.warn(string.format("could not bind %s%s (%s)", modLabel, keyName, label))
            end
        end

        bind(settings.menuKey, "open the item menu", openMenu)
        bind(settings.addKey,  "grant the hovered item", addHovered)

        ctx.log.info('console: Peculiarity.get("itemspawner").openMenu() / .addHovered() / .inspect()')

        return {
            openMenu   = guarded(openMenu),
            addHovered = guarded(addHovered),
            inspect    = guarded(inspect_debug_window),
        }
    end,

    teardown = function(ctx)
        -- RegisterKeyBind cannot be unregistered, so the callback outlives
        -- teardown. The flag makes the old one inert on reload rather than
        -- leaving two live binds firing per press.
        ctx.state.stopped = true
        ctx.log.debug("keybinds left registered but now inert")
    end,
}
