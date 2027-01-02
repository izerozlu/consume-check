-- ConsumeCheck: shows potions, elixirs, flasks, food, scrolls, and weapon stones in your bags whose buff is not active.
-- Left-click an icon to use it. Right-click an icon to hide that item.
-- Drop an item on the options window to add it to the list.
-- Alerts like BuffTap: a sound when missing items appear and a pulse on the icons.
-- The frame integrates with Blizzard's Edit Mode: it snaps to the guidance grid
-- with red guide lines, shows only mock-up content, and its options window
-- appears only while the element is selected in Edit Mode. The element itself
-- looks like a default one: a blue highlight box while unselected, an additive
-- glow with the "Click to edit" hint on hover, and the yellow box with the name
-- once selected. An option hides the row in rest zones.

local ADDON_NAME = ...

local ICON_SIZE = 32
local ICON_GAP = 4
local LABEL_HEIGHT = 14
local COLUMN_GAP = 12
local BORDER_INSET = 3
local CHAT_PREFIX = "|cff33ff99Consume Check|r: "

local ITEM_CLASS_CONSUMABLE = 0
local SUBCLASS_GENERIC = 0
local SUBCLASS_POTION = 1
local SUBCLASS_ELIXIR = 2
local SUBCLASS_FLASK = 3
local SUBCLASS_SCROLL = 4
local SUBCLASS_FOOD = 5

local BAG_COUNT = NUM_BAG_SLOTS
    or (Constants and Constants.InventoryConstants and Constants.InventoryConstants.NumBagSlots)
    or 4
-- Some Forever clients expose an extra bag/reagent slot past NUM_BAG_SLOTS.
local BAG_SCAN_MAX = math.max(BAG_COUNT, 5)

local db
local anchor
local buttons, headerLabels = {}, {}
local pendingRefresh = false
local refreshQueued = false
local AddCursorItem

-- Edit Mode integration state and forward declarations. The functions marked
-- "assigned in the Edit Mode section" are defined further down.
local lastMissingCount = 0
local shownButtons, shownLabels = 0, 0 -- real content laid out by the last refresh
local realWidth, realHeight = 0, 0     -- its size, restored when Edit Mode closes
local LAYOUT_VERSION = 2          -- v2 = LEFT anchor migration done after load settles
local editModeActive = false      -- mirror of Blizzard's Edit Mode state
local elementSelected = false     -- is our element the selected one
local snapToGrid                 -- assigned in the Edit Mode section
local updateDisplay              -- assigned in the Edit Mode section
local animationHoldingRect       -- assigned in the animation section
local relayoutInEditMode          -- assigned in the Edit Mode section
local positionEditPanel, refreshEditWidgets
local updateAnchorButtons
local UpdateOptions
local openEditPanel, deselectElement, setEditMode, syncEditMode
local enterEditModeAndSelect

-- The game hides Lua errors by default. Print them to chat so problems are visible.
local function Safe(func)
    return function(...)
        local ok, err = xpcall(func, tostring, ...)
        if not ok then
            print(CHAT_PREFIX .. "|cffff4040error:|r " .. tostring(err))
        end
    end
end

-- API shims: this client mixes old and new APIs.

local GetNumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local GetSlotItemID = (C_Container and C_Container.GetContainerItemID) or GetContainerItemID
local GetItemInfoInstantCompat = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
local GetItemInfoCompat = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local GetItemSpellCompat = (C_Item and C_Item.GetItemSpell) or GetItemSpell
local GetItemCountCompat = (C_Item and C_Item.GetItemCount) or GetItemCount
local GetSpellDescriptionCompat = (C_Spell and C_Spell.GetSpellDescription) or GetSpellDescription

local function GetBagSlotCount(bag)
    local ok, count = pcall(GetNumSlots, bag)
    return ok and tonumber(count) or 0
end

local function HasDuration(spellID)
    local text = GetSpellDescriptionCompat and GetSpellDescriptionCompat(spellID)
    if not text or text == "" then
        return false
    end
    text = text:lower()
    return text:find("%d+%s*min") ~= nil or text:find("%d+%s*hour") ~= nil
end

-- Returns the buff spell ID if the item is a potion, elixir, flask, or scroll that gives a lasting buff.
local function GetBuffSpell(itemID)
    local _, _, _, _, _, classID, subclassID = GetItemInfoInstantCompat(itemID)
    if classID ~= ITEM_CLASS_CONSUMABLE then
        return nil
    end

    local _, spellID = GetItemSpellCompat(itemID)
    if not spellID then
        return nil
    end

    if subclassID == SUBCLASS_ELIXIR or subclassID == SUBCLASS_FLASK then
        return spellID
    end

    if subclassID == SUBCLASS_POTION or subclassID == SUBCLASS_SCROLL or subclassID == SUBCLASS_FOOD then
        -- Healing and mana potions have no lasting buff, and neither do drinks:
        -- their "restores X over 20 sec" auras fail the min/hour duration check.
        -- Well Fed and similar long food buffs pass it and are tracked.
        return HasDuration(spellID) and spellID or nil
    end

    if subclassID == SUBCLASS_GENERIC then
        -- Old item data puts all consumables in one group. Use the item name instead.
        local name = GetItemInfoCompat(itemID)
        if not name then
            return nil
        end
        if name:find("Elixir") or name:find("Flask") then
            return spellID
        end
        if (name:find("Potion") or name:find("Scroll")) and HasDuration(spellID) then
            return spellID
        end
    end

    return nil
end

-- Items that give a temporary weapon enchant instead of a buff. Each stone
-- only works on certain weapon types, so a weightstone must not appear while
-- you wield an axe. Subclass IDs are the weapon subclasses returned by
-- GetItemInfoInstant.
local WEAPON_SUBCLASSES = {
    bladed = { [0] = true, [1] = true, [6] = true, [7] = true, [8] = true, [15] = true },
    blunt = { [4] = true, [5] = true, [10] = true, [13] = true },
    melee = { [0] = true, [1] = true, [4] = true, [5] = true, [6] = true,
              [7] = true, [8] = true, [10] = true, [13] = true, [15] = true },
    weapon = true, -- any weapon in a weapon slot (Consecrated Sharpening Stone)
}
local WEAPON_REQUIREMENT_LABEL = {
    bladed = "bladed weapon",
    blunt = "blunt weapon",
    melee = "melee weapon",
    weapon = "weapon",
}

local WEAPON_ITEMS = {
    -- Sharpening Stones: bladed weapons only. Account-bound variants share the
    -- same effect as the normal versions.
    [2862] = "bladed", -- Rough Sharpening Stone
    [287978] = "bladed", -- Rough Sharpening Stone (account-bound)
    [2863] = "bladed", -- Coarse Sharpening Stone
    [2871] = "bladed", -- Heavy Sharpening Stone
    [7964] = "bladed", -- Solid Sharpening Stone
    [12404] = "bladed", -- Dense Sharpening Stone
    -- Weightstones: blunt weapons only.
    [3239] = "blunt", -- Rough Weightstone
    [3240] = "blunt", -- Coarse Weightstone
    [3241] = "blunt", -- Heavy Weightstone
    [7965] = "blunt", -- Solid Weightstone
    [12643] = "blunt", -- Dense Weightstone
    -- Special stones use "melee weapon" or "target weapon" instead of the
    -- bladed-only sharpening stone effect.
    [18262] = "melee", -- Elemental Sharpening Stone
    [287980] = "melee", -- Elemental Sharpening Stone (account-bound)
    [211845] = "melee", -- Blackfathom Sharpening Stone
    [23122] = "weapon", -- Consecrated Sharpening Stone
}

local SLOT_MAIN_HAND = 16
local SLOT_OFF_HAND = 17
local ITEM_CLASS_WEAPON = 2

-- Returns the weapon requirement ("bladed", "blunt", "melee", "weapon") for a
-- temporary weapon enhancement, or nil when the item is not a weapon stone.
local function GetWeaponRequirement(itemID)
    local requirement = WEAPON_ITEMS[itemID]
    if requirement then
        return requirement
    end
    local name = GetItemInfoCompat(itemID)
    if not name then
        return nil
    end
    -- Forever-only or future items not listed above still get the right rule
    -- from their name. Do not require classID == Consumable: Classic stores
    -- stones as Trade Goods and Forever variants can use another class.
    -- Special stones are checked before generic sharpening.
    if name:find("Weightstone") then
        return "blunt"
    end
    if name:find("Sharpening Stone") then
        if name:find("Elemental") or name:find("Blackfathom") then
            return "melee"
        end
        if name:find("Consecrated") then
            return "weapon"
        end
        return "bladed"
    end
    return nil
end

local function IsWeaponItem(itemID)
    return GetWeaponRequirement(itemID) ~= nil
end

local function WeaponSubclassMatches(subclass, requirement)
    local allowed = WEAPON_SUBCLASSES[requirement]
    if allowed == true then
        return true
    end
    return allowed ~= nil and allowed[subclass] == true
end

-- Returns the equipped weapon in a slot with its subclass and whether it
-- already has a temporary enchant. Non-weapon items (shields, held items)
-- return nil.
local function GetWeaponSlotInfo(slot, hasEnchant)
    local itemID = GetInventoryItemID("player", slot)
    if not itemID or itemID == 0 then
        return nil
    end
    local _, _, _, _, _, classID, subclassID = GetItemInfoInstantCompat(itemID)
    if classID ~= ITEM_CLASS_WEAPON then
        return nil
    end
    return {
        slot = slot,
        subclass = subclassID,
        enchanted = hasEnchant == true,
    }
end

-- Snapshot of the equipped main-hand and off-hand weapons for one scan.
local function GetWeaponSlots()
    local hasMain, _, _, _, hasOff
    if type(GetWeaponEnchantInfo) == "function" then
        hasMain, _, _, _, hasOff = GetWeaponEnchantInfo()
    end
    local slots = {}
    local main = GetWeaponSlotInfo(SLOT_MAIN_HAND, hasMain)
    if main then
        table.insert(slots, main)
    end
    local off = GetWeaponSlotInfo(SLOT_OFF_HAND, hasOff)
    if off then
        table.insert(slots, off)
    end
    return slots
end

local function WeaponSlotMatches(slotInfo, requirement)
    return not slotInfo.enchanted and WeaponSubclassMatches(slotInfo.subclass, requirement)
end

-- Returns the first unenchanted weapon slot that accepts this requirement.
local function GetWeaponSlotFor(requirement, weaponSlots)
    if not requirement then
        return nil
    end
    weaponSlots = weaponSlots or GetWeaponSlots()
    for _, slotInfo in ipairs(weaponSlots) do
        if WeaponSlotMatches(slotInfo, requirement) then
            return slotInfo.slot
        end
    end
    return nil
end

-- Returns "weapon" for weapon enchant items, the buff spell ID for buff items, or nil.
local function GetTrackInfo(itemID)
    if IsWeaponItem(itemID) then
        return "weapon"
    end
    local spellID = GetBuffSpell(itemID)
    if spellID then
        return spellID
    end
    if db.custom[itemID] then
        -- Items you added yourself: track the item's spell as a buff.
        local _, itemSpellID = GetItemSpellCompat(itemID)
        return itemSpellID
    end
    return nil
end

local function GetActiveBuffs()
    local ids, names = {}, {}
    for i = 1, 40 do
        local name, spellID
        if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
            local aura = C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")
            if aura then
                name, spellID = aura.name, aura.spellId
            end
        else
            local values = { UnitBuff("player", i) }
            name, spellID = values[1], values[10]
        end
        if not name then
            break
        end
        names[name] = true
        if spellID then
            ids[spellID] = true
        end
    end
    return ids, names
end

local function GetSpellNameCompat(spellID)
    if C_Spell and C_Spell.GetSpellName then
        return C_Spell.GetSpellName(spellID)
    end
    return (GetSpellInfo(spellID))
end

-- Categories for grouping the bar and the options list, in display order.
local CATEGORIES = {
    { key = "elixir", name = "Elixir" },
    { key = "flask",  name = "Flask" },
    { key = "food",   name = "Food" },
    { key = "potion", name = "Potion" },
    { key = "scroll", name = "Scroll" },
    { key = "weapon", name = "Weapon" },
    { key = "added",  name = "Custom" },
}
local categoryOrder, categoryName = {}, {}
for index, category in ipairs(CATEGORIES) do
    categoryOrder[category.key] = index
    categoryName[category.key] = category.name
end

-- Sorts every tracked item into a category, the same way GetBuffSpell sorts it
-- into buffs: subclass first, name fallback for old generic item data.
local function GetItemCategory(itemID)
    if IsWeaponItem(itemID) then
        return "weapon"
    end
    local _, _, _, _, _, classID, subclassID = GetItemInfoInstantCompat(itemID)
    if classID ~= ITEM_CLASS_CONSUMABLE then
        return db.custom[itemID] and "added" or nil
    end
    if subclassID == SUBCLASS_ELIXIR then return "elixir" end
    if subclassID == SUBCLASS_FLASK then return "flask" end
    if subclassID == SUBCLASS_FOOD then return "food" end
    if subclassID == SUBCLASS_POTION then return "potion" end
    if subclassID == SUBCLASS_SCROLL then return "scroll" end
    local name = GetItemInfoCompat(itemID)
    if name then
        if name:find("Flask") then return "flask" end
        if name:find("Elixir") then return "elixir" end
        if name:find("Scroll") then return "scroll" end
        if name:find("Potion") then return "potion" end
    end
    return db.custom[itemID] and "added" or nil
end

local function FindMissingItems()
    local activeIDs, activeNames = GetActiveBuffs()
    local weaponSlots = GetWeaponSlots()
    local seen, missing = {}, {}

    for bag = 0, BAG_SCAN_MAX do
        for slot = 1, GetBagSlotCount(bag) do
            local itemID = GetSlotItemID(bag, slot)
            if itemID and not seen[itemID] and not db.ignored[itemID] then
                seen[itemID] = true
                local requirement = GetWeaponRequirement(itemID)
                if requirement then
                    local weaponSlot = GetWeaponSlotFor(requirement, weaponSlots)
                    if weaponSlot then
                        table.insert(missing, {
                            id = itemID,
                            category = "weapon",
                            weaponSlot = weaponSlot,
                        })
                    end
                else
                    local spellID = GetTrackInfo(itemID)
                    if spellID then
                        -- Check the name too: some buffs use a different spell ID than the item.
                        local spellName = GetSpellNameCompat(spellID)
                        local category = GetItemCategory(itemID) or "added"
                        -- Every stat food grants an aura named "Well Fed" with its own spell
                        -- ID, so the ID and name checks above never match. Being Well Fed
                        -- covers all other foods, like BuffTap's no-replacing-food rule.
                        local fed = category == "food" and activeNames["Well Fed"]
                        if not fed and not activeIDs[spellID] and not (spellName and activeNames[spellName]) then
                            table.insert(missing, { id = itemID, category = category })
                        end
                    end
                end
            end
        end
    end

    -- Group by category, alphabetical within each group.
    table.sort(missing, function(a, b)
        local orderA = categoryOrder[a.category] or #CATEGORIES + 1
        local orderB = categoryOrder[b.category] or #CATEGORIES + 1
        if orderA ~= orderB then
            return orderA < orderB
        end
        local nameA = GetItemInfoCompat(a.id) or tostring(a.id)
        local nameB = GetItemInfoCompat(b.id) or tostring(b.id)
        if nameA ~= nameB then
            return nameA < nameB
        end
        return a.id < b.id
    end)
    return missing
end

-- Describes why a weapon stone is shown or not for the equipped weapons.
local function DescribeWeaponState(requirement, weaponSlots)
    local matchingWeapon, enchantedMatchingWeapon = false, false
    for _, slotInfo in ipairs(weaponSlots) do
        if WeaponSubclassMatches(slotInfo.subclass, requirement) then
            matchingWeapon = true
            if not slotInfo.enchanted then
                return "SHOWN (slot " .. slotInfo.slot .. ")"
            end
            enchantedMatchingWeapon = true
        end
    end
    if enchantedMatchingWeapon then
        return "matching weapon already enchanted"
    end
    if not matchingWeapon then
        return "no " .. (WEAPON_REQUIREMENT_LABEL[requirement] or requirement) .. " equipped"
    end
    return "no matching weapon equipped"
end

-- Prints every consumable in the bags and why it shows or not. For /ccheck debug.
local function PrintDebugUnsafe()
    local activeIDs, activeNames = GetActiveBuffs()
    local weaponSlots = GetWeaponSlots()
    local seen = {}
    print(CHAT_PREFIX .. "consumables in your bags:")
    for bag = 0, BAG_SCAN_MAX do
        for slot = 1, GetBagSlotCount(bag) do
            local itemID = GetSlotItemID(bag, slot)
            if itemID and not seen[itemID] then
                seen[itemID] = true
                local _, _, _, _, _, classID, subclassID = GetItemInfoInstantCompat(itemID)
                local buffSpellID = GetTrackInfo(itemID)
                if classID == ITEM_CLASS_CONSUMABLE or buffSpellID then
                    local name = GetItemInfoCompat(itemID) or "?"
                    local _, itemSpellID = GetItemSpellCompat(itemID)
                    local state
                    if db.ignored[itemID] then
                        state = "hidden by you"
                    elseif not buffSpellID then
                        state = "not a buff item"
                    elseif buffSpellID == "weapon" then
                        state = DescribeWeaponState(GetWeaponRequirement(itemID), weaponSlots)
                    elseif activeIDs[buffSpellID] or activeNames[GetSpellNameCompat(buffSpellID) or ""] then
                        state = "buff active"
                    elseif GetItemCategory(itemID) == "food" and activeNames["Well Fed"] then
                        state = "Well Fed active"
                    else
                        state = "SHOWN"
                    end
                    print(("  %s (item %d, subclass %s, spell %s): %s"):format(
                        name, itemID, tostring(subclassID), tostring(itemSpellID), state))
                end
            end
        end
    end
end

local PrintDebug = Safe(PrintDebugUnsafe)

-- ── Edit Mode integration ──────────────────────────────────────────────
-- Makes the row behave like a Blizzard Edit Mode element: it shows sample
-- content while Edit Mode is open, drags and snaps to the same guidance grid,
-- draws the same red snapping guides, and owns a settings window that behaves
-- like an element options panel (visible only while selected). Everything
-- touches _G.EditModeManagerFrame defensively (type checks + pcall), so the
-- addon keeps working on clients where Edit Mode is missing or partial.

local VALID_POINTS = {
    TOPLEFT = true, TOP = true, TOPRIGHT = true,
    LEFT = true, CENTER = true, RIGHT = true,
    BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
}
local function validPoint(point)
    return type(point) == "string" and VALID_POINTS[point] == true
end

local function combatActive()
    return InCombatLockdown() == true
end

-- True when the row should be gone because the player is in a rest zone (inn
-- or major city) and the option is on. IsResting is probed defensively so
-- headless runs and odd clients cannot break the display.
local function restingHidden()
    if not (db and db.hideInRest) then
        return false
    end
    return type(IsResting) == "function" and IsResting() == true
end

-- Flat colored texture across old and new clients.
local function setFlatColor(texture, r, g, b, a)
    if texture.SetColorTexture then
        texture:SetColorTexture(r, g, b, a)
    else
        texture:SetTexture("Interface\\Buttons\\WHITE8X8")
        texture:SetVertexColor(r, g, b, a)
    end
end

-- Blizzard's guidance grid spacing, read live on every use (it is an Edit Mode
-- setting the user can change); never cached. Sources are tried in order, each
-- wrapped in type checks / pcall, with a hard fallback of 64.
local function getGridSpacing()
    local function round(value)
        value = tonumber(value)
        if not value then
            return nil
        end
        value = math.floor(value + 0.5)
        return value < 2 and 2 or value
    end
    local manager = _G.EditModeManagerFrame
    if type(manager) == "table" then
        if type(manager.Grid) == "table" then
            local spacing = round(manager.Grid.gridSpacing) or round(manager.Grid.GridSpacing)
            if spacing then
                return spacing
            end
            if type(manager.Grid.GetGridSpacing) == "function" then
                local ok, value = pcall(manager.Grid.GetGridSpacing, manager.Grid)
                spacing = round(ok and value)
                if spacing then
                    return spacing
                end
            end
        end
        local spacing = round(manager.gridSpacing) or round(manager.GridSpacing)
        if spacing then
            return spacing
        end
        if type(manager.GridSpacingSlider) == "table" and type(manager.GridSpacingSlider.Slider) == "table" then
            local slider = manager.GridSpacingSlider.Slider
            if type(slider.GetValue) == "function" then
                local ok, value = pcall(slider.GetValue, slider)
                spacing = round(ok and value)
                if spacing then
                    return spacing
                end
            end
        end
    end
    if type(GetCVar) == "function" then
        local ok, value = pcall(GetCVar, "EditModeDefaultGridSpacing")
        local spacing = round(ok and value)
        if spacing then
            return spacing
        end
    end
    return 64
end

-- Converts any anchor into a UIParent-center offset, so snapping can always
-- work from the frame's center. WoW's StartMoving rewrites the anchor point,
-- so GetPoint must never be assumed to return the stored point.
local function centerOffsetFromAnchor(point, x, y)
    point = point or "CENTER"
    x, y = tonumber(x) or 0, tonumber(y) or 0
    if point == "CENTER" then
        return x, y
    end
    local parentW = UIParent:GetWidth() or 0
    local parentH = UIParent:GetHeight() or 0
    local scale = anchor and anchor:GetScale() or 1
    local frameW = (anchor and anchor:GetWidth() or 0) * scale
    local frameH = (anchor and anchor:GetHeight() or 0) * scale
    local dx, dy = 0, 0
    if point:find("LEFT") then
        dx = -parentW / 2 + frameW / 2
    elseif point:find("RIGHT") then
        dx = parentW / 2 - frameW / 2
    end
    if point:find("TOP") then
        dy = parentH / 2 - frameH / 2
    elseif point:find("BOTTOM") then
        dy = -parentH / 2 + frameH / 2
    end
    return x + dx, y + dy
end

-- Inverse of centerOffsetFromAnchor: offset for a chosen anchor point from a
-- desired frame-center offset. Used to keep the same rectangle when the user
-- switches between LEFT, CENTER and RIGHT in Edit Mode.
local function anchorOffsetFromCenter(point, cx, cy, scaleOverride)
    point = point or "LEFT"
    cx, cy = tonumber(cx) or 0, tonumber(cy) or 0
    local parentW = UIParent:GetWidth() or 0
    local parentH = UIParent:GetHeight() or 0
    local scale = tonumber(scaleOverride) or (anchor and anchor:GetScale()) or 1
    local frameW = (anchor and anchor:GetWidth() or 0) * scale
    local frameH = (anchor and anchor:GetHeight() or 0) * scale
    local x, y = cx, cy
    if point:find("LEFT") then
        x = cx + parentW / 2 - frameW / 2
    elseif point:find("RIGHT") then
        x = cx + frameW / 2 - parentW / 2
    end
    if point:find("TOP") then
        y = cy + frameH / 2 - parentH / 2
    elseif point:find("BOTTOM") then
        y = cy - frameH / 2 + parentH / 2
    end
    return x, y
end

-- Converts any raw anchor point into offsets for the chosen stored point.
local function anchorOffsetFromPoint(targetPoint, point, x, y)
    local cx, cy = centerOffsetFromAnchor(point, x, y)
    return anchorOffsetFromCenter(targetPoint, cx, cy)
end

-- Default centered position (x=0, y=-170 from center) in the chosen anchor's
-- own offsets.
local function defaultAnchorOffsets()
    local point = validPoint(db and db.point) and db.point or "LEFT"
    local scale = (db and db.scale) or (anchor and anchor:GetScale()) or 1
    return anchorOffsetFromCenter(point, 0, -170, scale)
end

-- Blizzard snaps whichever of the left edge / center / right edge is closest
-- to a grid line. Returns the corrected center, the line, and the gap.
local function snapAxis(center, extent, spacing)
    local half = extent / 2
    local best, bestLine, bestDistance = center, center, math.huge
    for _, edge in ipairs({ center - half, center, center + half }) do
        local line = math.floor(edge / spacing + 0.5) * spacing
        local distance = math.abs(line - edge)
        if distance < bestDistance then
            bestDistance, best, bestLine = distance, center + (line - edge), line
        end
    end
    return best, bestLine, bestDistance
end

snapToGrid = function()
    if not (anchor and db) then
        return
    end
    local spacing = getGridSpacing()
    local point, _, _, x, y = anchor:GetPoint()
    local cx, cy = centerOffsetFromAnchor(point, x, y)
    cx = snapAxis(cx, anchor:GetWidth() * anchor:GetScale(), spacing)
    cy = snapAxis(cy, anchor:GetHeight() * anchor:GetScale(), spacing)
    -- Keep the point the user chose in the anchor modal; StartMoving's raw
    -- corner anchor is converted back into that point's offsets.
    local chosen = validPoint(db.point) and db.point or "LEFT"
    local ax, ay = anchorOffsetFromCenter(chosen, cx, cy)
    db.point, db.x, db.y = chosen, ax, ay
    anchor:ClearAllPoints()
    anchor:SetPoint(chosen, UIParent, chosen, ax, ay)
end

-- Re-anchors and re-scales the frame from the saved variables. Older saves may
-- still carry a non-LEFT point until the next refresh migrates them.
local function applyLayout()
    if not (anchor and db) then
        return
    end
    local point = validPoint(db.point) and db.point or "CENTER"
    anchor:SetScale(db.scale)
    anchor:ClearAllPoints()
    anchor:SetPoint(point, UIParent, point, db.x, db.y)
end

-- Switches the stored anchor point while preserving the current on-screen
-- rectangle, so changing Left/Center/Right only changes how future width
-- changes grow.
local function setAnchorPoint(point)
    if not (anchor and db and validPoint(point)) then
        return
    end
    if (db.point or "LEFT") == point then
        return
    end
    local rawPoint, _, _, rawX, rawY = anchor:GetPoint()
    local cx, cy = centerOffsetFromAnchor(rawPoint, rawX, rawY)
    db.point = point
    db.x, db.y = anchorOffsetFromCenter(point, cx, cy)
    applyLayout()
    relayoutInEditMode()
    if type(UpdateOptions) == "function" then
        UpdateOptions()
    elseif updateAnchorButtons then
        updateAnchorButtons()
    end
end

-- Realigns to the grid whenever the display relayouts in Edit Mode (size or
-- scale changed). Skipped mid-drag, or the frame would jump out from under
-- the pointer.
relayoutInEditMode = function()
    if editModeActive and anchor and not anchor.dragging and not combatActive() then
        snapToGrid()
    end
end

-- Red guide lines while dragging: a full-screen overlay parented to UIParent
-- (HIGH strata), so the lines can span the screen while the element is small.
local snapOverlay

local function createSnapOverlay()
    if snapOverlay then
        return
    end
    snapOverlay = CreateFrame("Frame", "ConsumeCheckSnapLines", UIParent)
    snapOverlay:SetAllPoints(UIParent)
    snapOverlay:SetFrameStrata("HIGH")
    snapOverlay:Hide()
    snapOverlay.vertical = snapOverlay:CreateTexture(nil, "ARTWORK")
    setFlatColor(snapOverlay.vertical, 1, 0, 0, 1)
    snapOverlay.vertical:SetWidth(1.5)
    -- Same-side anchors (TOPLEFT + BOTTOMLEFT) so the thickness comes from
    -- SetWidth: anchoring opposite corners stretches the texture along both
    -- axes and collapses it to zero width, rendering it invisible in game.
    snapOverlay.vertical:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
    snapOverlay.vertical:SetPoint("BOTTOMLEFT", UIParent, "TOPLEFT", 0, 0)
    snapOverlay.vertical:Hide()
    snapOverlay.horizontal = snapOverlay:CreateTexture(nil, "ARTWORK")
    setFlatColor(snapOverlay.horizontal, 1, 0, 0, 1)
    snapOverlay.horizontal:SetHeight(1.5)
    snapOverlay.horizontal:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
    snapOverlay.horizontal:SetPoint("TOPRIGHT", UIParent, "TOPLEFT", 0, 0)
    snapOverlay.horizontal:Hide()
end

local function hideSnapPreview()
    if not snapOverlay then
        return
    end
    snapOverlay:Hide()
    snapOverlay.vertical:Hide()
    snapOverlay.horizontal:Hide()
end

local function updateSnapPreview()
    createSnapOverlay()
    if not (db and anchor) or not editModeActive or combatActive() then
        hideSnapPreview()
        return
    end
    local spacing = getGridSpacing()
    local point, _, _, x, y = anchor:GetPoint()
    local cx, cy = centerOffsetFromAnchor(point, x, y)
    -- Blizzard's magnetism range is 8 pixels, in UI units of UIParent's scale.
    local range = 8 / ((type(UIParent.GetEffectiveScale) == "function" and UIParent:GetEffectiveScale()) or 1)
    local _, lineX, distanceX = snapAxis(cx, anchor:GetWidth() * anchor:GetScale(), spacing)
    local _, lineY, distanceY = snapAxis(cy, anchor:GetHeight() * anchor:GetScale(), spacing)
    local parentW = UIParent:GetWidth() or 0
    local parentH = UIParent:GetHeight() or 0
    -- Each axis shows independently: one line may be live while the other
    -- hides. Like above, both anchors sit on the same side so the thickness
    -- comes from SetWidth/SetHeight instead of being stretched to zero.
    if distanceX <= range then
        snapOverlay.vertical:ClearAllPoints()
        snapOverlay.vertical:SetPoint("TOPLEFT", snapOverlay, "TOPLEFT", parentW / 2 + lineX, 0)
        snapOverlay.vertical:SetPoint("BOTTOMLEFT", snapOverlay, "BOTTOMLEFT", parentW / 2 + lineX, 0)
        snapOverlay.vertical:Show()
    else
        snapOverlay.vertical:Hide()
    end
    if distanceY <= range then
        snapOverlay.horizontal:ClearAllPoints()
        -- WoW anchor offsets move UP for positive Y: a line at lineY above
        -- UIParent's center sits (parentH/2 - lineY) pixels BELOW the
        -- overlay's top edge, so the offset is lineY - parentH/2. The
        -- opposite sign renders the line above the screen, invisible.
        snapOverlay.horizontal:SetPoint("TOPLEFT", snapOverlay, "TOPLEFT", 0, lineY - parentH / 2)
        snapOverlay.horizontal:SetPoint("TOPRIGHT", snapOverlay, "TOPRIGHT", 0, lineY - parentH / 2)
        snapOverlay.horizontal:Show()
    else
        snapOverlay.horizontal:Hide()
    end
    snapOverlay:SetShown(snapOverlay.vertical:IsShown() or snapOverlay.horizontal:IsShown())
end

-- The real Edit Mode state, polled defensively: catches Edit Mode being open
-- before our hooks existed.
local function editModeIsOpen()
    local manager = _G.EditModeManagerFrame
    if type(manager) ~= "table" then
        return false
    end
    if type(manager.IsEditModeActive) == "function" then
        local ok, active = pcall(manager.IsEditModeActive, manager)
        if ok and type(active) == "boolean" then
            return active
        end
    end
    if type(manager.IsShown) == "function" then
        local ok, shown = pcall(manager.IsShown, manager)
        if ok then
            return shown == true
        end
    end
    return false
end

-- Sample content: in Edit Mode the row shows only these mock-ups, never the
-- real consumables, so the user can see and size the thing they are editing.
-- It mirrors the live layout: titled sections side by side (here 4 sections with
-- 3, 2, 2 and 1 icons), each with its own stack counts and bronze/gold icon
-- frames. The real state returns when Edit Mode closes.
local SAMPLE_SECTIONS = {
    { label = "Elixir", items = {
        { icon = "Interface\\Icons\\INV_Potion_01", count = 12 },
        { icon = "Interface\\Icons\\INV_Potion_02", count = 6 },
        { icon = "Interface\\Icons\\INV_Potion_03", count = 3 },
    } },
    { label = "Food", items = {
        { icon = "Interface\\Icons\\INV_Misc_Fish_06", count = 30 },
        { icon = "Interface\\Icons\\INV_Misc_Food_14", count = 15 },
    } },
    { label = "Potion", items = {
        { icon = "Interface\\Icons\\INV_Potion_04", count = 8 },
        { icon = "Interface\\Icons\\INV_Potion_05", count = 2 },
    } },
    { label = "Weapon", items = {
        { icon = "Interface\\Icons\\INV_Stone_SharpeningStone_02", count = 4 },
    } },
}
local sampleSections

local function createSampleContent()
    if sampleSections then
        return
    end
    sampleSections = {}
    for sectionIndex, section in ipairs(SAMPLE_SECTIONS) do
        local entry = { buttons = {} }
        local label = anchor:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetText(section.label .. " (" .. #section.items .. ")")
        label:SetTextColor(1, 0.8, 0.35) -- same gold as the live headers
        label:Hide()
        entry.label = label

        for itemIndex, item in ipairs(section.items) do
            local sample = CreateFrame("Frame", nil, anchor,
                BackdropTemplateMixin and "BackdropTemplate" or nil)
            sample:EnableMouse(false)
            sample:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                edgeSize = 10,
                insets = { left = 2, right = 2, top = 2, bottom = 2 },
            })
            sample:SetBackdropColor(0, 0, 0, 0.8)
            sample:SetBackdropBorderColor(0.80, 0.58, 0.32) -- bronze, like the real icons
            sample.Icon = sample:CreateTexture(nil, "ARTWORK")
            sample.Icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
            -- Real icons leave room for the bronze backdrop; inset the art the same way.
            sample.Icon:SetPoint("TOPLEFT", BORDER_INSET, -BORDER_INSET)
            sample.Icon:SetPoint("BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
            sample.Icon:SetTexture(item.icon)
            sample.Count = sample:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
            sample.Count:SetPoint("BOTTOMRIGHT", -3, 3)
            sample.Count:SetText(item.count > 1 and item.count or "")
            -- The default "Gold border" indication draws four inset strips; show
            -- them on the mock icons too so Edit Mode matches the live row.
            for stripIndex = 1, 4 do
                local strip = sample:CreateTexture(nil, "OVERLAY")
                strip:SetTexture("Interface\\Buttons\\WHITE8X8")
                strip:SetVertexColor(1, 0.78, 0.3)
                strip:SetAlpha(0.9)
                if stripIndex == 1 then
                    strip:SetPoint("TOPLEFT", sample, "TOPLEFT", BORDER_INSET, -BORDER_INSET)
                    strip:SetPoint("TOPRIGHT", sample, "TOPRIGHT", -BORDER_INSET, -BORDER_INSET)
                    strip:SetHeight(1)
                elseif stripIndex == 2 then
                    strip:SetPoint("BOTTOMLEFT", sample, "BOTTOMLEFT", BORDER_INSET, BORDER_INSET)
                    strip:SetPoint("BOTTOMRIGHT", sample, "BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
                    strip:SetHeight(1)
                elseif stripIndex == 3 then
                    strip:SetPoint("TOPLEFT", sample, "TOPLEFT", BORDER_INSET, -BORDER_INSET)
                    strip:SetPoint("BOTTOMLEFT", sample, "BOTTOMLEFT", BORDER_INSET, BORDER_INSET)
                    strip:SetWidth(1)
                else
                    strip:SetPoint("TOPRIGHT", sample, "TOPRIGHT", -BORDER_INSET, -BORDER_INSET)
                    strip:SetPoint("BOTTOMRIGHT", sample, "BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
                    strip:SetWidth(1)
                end
            end
            sample:Hide()
            entry.buttons[itemIndex] = sample
        end
        sampleSections[sectionIndex] = entry
    end
end

local function updateSampleContent(show)
    if not anchor then
        return
    end
    createSampleContent()
    local size = db and (db.iconSize or ICON_SIZE) or ICON_SIZE
    local x, width = 0, 0
    for _, section in ipairs(sampleSections) do
        local label = section.label
        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, 0)
        label:SetShown(show)
        local iconX = x
        for _, sample in ipairs(section.buttons) do
            sample:SetSize(size, size)
            sample:ClearAllPoints()
            sample:SetPoint("TOPLEFT", anchor, "TOPLEFT", iconX, -LABEL_HEIGHT)
            sample:SetShown(show)
            iconX = iconX + size + ICON_GAP
        end
        -- Same width rule as RefreshUnsafe: header or icon row, whichever is wider.
        local iconWidth = iconX - x - ICON_GAP
        local columnWidth = math.max(label:GetStringWidth(), iconWidth)
        x = x + columnWidth + COLUMN_GAP
        width = x - COLUMN_GAP
    end
    if show then
        anchor:SetSize(width, LABEL_HEIGHT + size + 6)
    end
end

-- The Edit Mode selection box, drawn with the default UI's own nine-slice art
-- (Textures/Editmode, extracted from the client's Edit Mode textures) so the
-- element reads exactly like Blizzard's: a translucent blue box with a border
-- while unselected, a brighter additive glow plus the "Click to edit" hint
-- while hovered, and the yellow box with the element's name once selected.
local ELEMENT_NAME = "Consume Check"
local EDIT_ART = "Interface\\AddOns\\ConsumeCheck\\Textures\\Editmode\\"
-- Blizzard's nine-slice art carries the visible border line 6 px inside each
-- 16 px corner/edge piece. Expanding the box by that padding puts the line
-- flush with the element; the center wash is inset back to the element bounds.
local EDIT_BORDER_PADDING = 6

-- Texcoords are Blizzard's, per piece and per kit: { file, left, right, top,
-- bottom }. Corners and horizontal edges live in editmodeui, vertical edges
-- in editmodeuivertical, and the translucent washes are standalone files.
local EDIT_KITS = {
    highlight = {
        -- Corners in the atlas all face like TopLeft; mirror the others so the
        -- art points outward on every corner.
        TopLeftCorner = { "editmodeui", 0.03125, 0.53125, 0.285156, 0.347656 },
        TopRightCorner = { "editmodeui", 0.53125, 0.03125, 0.285156, 0.347656 },
        BottomLeftCorner = { "editmodeui", 0.03125, 0.53125, 0.347656, 0.285156 },
        BottomRightCorner = { "editmodeui", 0.53125, 0.03125, 0.347656, 0.285156 },
        TopEdge = { "editmodeui", 0, 0.5, 0.0742188, 0.136719 },
        BottomEdge = { "editmodeui", 0, 0.5, 0.00390625, 0.0664062 },
        LeftEdge = { "editmodeuivertical", 0.0078125, 0.132812, 0, 1 },
        RightEdge = { "editmodeuivertical", 0.148438, 0.273438, 0, 1 },
        Center = { "editmodeuihighlightbackground", 0, 1, 0, 1 },
    },
    selected = {
        TopLeftCorner = { "editmodeui", 0.03125, 0.53125, 0.355469, 0.417969 },
        TopRightCorner = { "editmodeui", 0.53125, 0.03125, 0.355469, 0.417969 },
        BottomLeftCorner = { "editmodeui", 0.03125, 0.53125, 0.417969, 0.355469 },
        BottomRightCorner = { "editmodeui", 0.53125, 0.03125, 0.417969, 0.355469 },
        TopEdge = { "editmodeui", 0, 0.5, 0.214844, 0.277344 },
        BottomEdge = { "editmodeui", 0, 0.5, 0.144531, 0.207031 },
        LeftEdge = { "editmodeuivertical", 0.289062, 0.414062, 0, 1 },
        RightEdge = { "editmodeuivertical", 0.429688, 0.554688, 0, 1 },
        Center = { "editmodeuiselectedbackground", 0, 1, 0, 1 },
    },
}

-- The client's own localized hint when it has the retail string, English
-- otherwise.
local function clickToEditText()
    local text = _G.HUD_EDIT_MODE_INSTRUCTIONS_CLICK_TO_EDIT
    return type(text) == "string" and text or "Click to edit"
end

-- Builds one nine-slice box. Same-side anchors on the edges so their
-- thickness comes from the art (16px) instead of being stretched away.
local function buildSelectionBox(parent)
    local box = CreateFrame("Frame", nil, parent)
    box:EnableMouse(false)
    local pieces = {}
    local function piece(name)
        local tex = box:CreateTexture(nil, "ARTWORK")
        pieces[name] = tex
        return tex
    end
    local tl = piece("TopLeftCorner")
    tl:SetSize(16, 16)
    tl:SetPoint("TOPLEFT")
    local tr = piece("TopRightCorner")
    tr:SetSize(16, 16)
    tr:SetPoint("TOPRIGHT")
    local bl = piece("BottomLeftCorner")
    bl:SetSize(16, 16)
    bl:SetPoint("BOTTOMLEFT")
    local br = piece("BottomRightCorner")
    br:SetSize(16, 16)
    br:SetPoint("BOTTOMRIGHT")
    local top = piece("TopEdge")
    top:SetPoint("TOPLEFT", tl, "TOPRIGHT")
    top:SetPoint("BOTTOMRIGHT", tr, "BOTTOMLEFT")
    local bottom = piece("BottomEdge")
    bottom:SetPoint("TOPLEFT", bl, "TOPRIGHT")
    bottom:SetPoint("BOTTOMRIGHT", br, "BOTTOMLEFT")
    local left = piece("LeftEdge")
    left:SetPoint("TOPLEFT", tl, "BOTTOMLEFT")
    left:SetPoint("BOTTOMRIGHT", bl, "TOPRIGHT")
    local right = piece("RightEdge")
    right:SetPoint("TOPLEFT", tr, "BOTTOMLEFT")
    right:SetPoint("BOTTOMRIGHT", br, "TOPRIGHT")
    local center = piece("Center")
    center:SetPoint("TOPLEFT", box, "TOPLEFT", EDIT_BORDER_PADDING, -EDIT_BORDER_PADDING)
    center:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -EDIT_BORDER_PADDING, EDIT_BORDER_PADDING)

    -- The label Blizzard draws inside the box: the element's name once
    -- selected, the click-to-edit hint while hovered.
    box.Label = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightLarge")
    box.Label:SetAllPoints(box)
    if type(box.Label.SetIgnoreParentScale) == "function" then
        box.Label:SetIgnoreParentScale(true)
    end
    box.Label:Hide()
    box.pieces = pieces

    function box:ApplyKit(kind)
        local kit = EDIT_KITS[kind] or EDIT_KITS.highlight
        for name, info in pairs(kit) do
            local tex = pieces[name]
            tex:SetTexture(EDIT_ART .. info[1])
            tex:SetTexCoord(info[2], info[3], info[4], info[5])
        end
    end
    return box
end

-- The hovered element's name tooltip, like the default elements show at the
-- cursor while unselected. Everything is probed so clients and headless runs
-- without GameTooltip simply skip it.
local function showHoverTooltip()
    if elementSelected then
        return
    end
    local tooltip = _G.GameTooltip
    if type(tooltip) == "table" and type(tooltip.SetOwner) == "function" then
        pcall(function()
            tooltip:SetOwner(anchor, "ANCHOR_CURSOR")
            tooltip:SetText(ELEMENT_NAME)
            tooltip:Show()
        end)
    end
end

local function hideHoverTooltip()
    local tooltip = _G.GameTooltip
    if type(tooltip) ~= "table" or type(tooltip.Hide) ~= "function" then
        return
    end
    -- Only hide the Edit Mode hover tooltip this addon owns. updateDisplay runs
    -- on every refresh (15 s ticker, bag/aura/item events), so an unguarded
    -- Hide closed item tooltips while the player was still hovering them.
    if type(tooltip.IsOwned) == "function" then
        if not (anchor and tooltip:IsOwned(anchor)) then
            return
        end
    elseif type(tooltip.GetOwner) == "function" then
        if not (anchor and tooltip:GetOwner() == anchor) then
            return
        end
    else
        return
    end
    pcall(tooltip.Hide, tooltip)
end

-- Applies the Edit Mode visuals: the selection box (blue while unselected,
-- yellow once selected, like every default element), the additive hover glow,
-- the in-box label, and the sample content.
updateDisplay = function()
    if not (anchor and db) then
        return
    end
    local inEdit = editModeActive and not combatActive()
    local hover = inEdit and anchor.hovering == true
    if inEdit then
        anchor.selection:ApplyKit(elementSelected and "selected" or "highlight")
    end
    anchor.selection:SetShown(inEdit)
    -- The additive glow Blizzard shows over a hovered element, selected or not.
    anchor.hoverBox:SetShown(hover)
    -- The label shows while selected (the element's name) or while hovered
    -- (the click-to-edit hint), exactly like the default elements.
    local showLabel = inEdit and (elementSelected or hover)
    anchor.selection.Label:SetShown(showLabel)
    if showLabel then
        anchor.selection.Label:SetText(elementSelected and ELEMENT_NAME or clickToEditText())
    end
    if not inEdit then
        hideHoverTooltip()
    end
    -- Edit Mode shows only the mock-ups: the real icons and their section
    -- headers step aside while the element is being placed.
    for index = 1, shownButtons do
        local button = buttons[index]
        button:SetShown(not inEdit)
        if inEdit then
            button:EnableMouse(false)
        elseif not combatActive() then
            -- RefreshUnsafe disables the real buttons while Edit Mode is open;
            -- restore clicks as soon as Edit Mode closes.
            button:EnableMouse(true)
        end
    end
    for index = 1, shownLabels do
        headerLabels[index]:SetShown(not inEdit)
    end
    local realContent = lastMissingCount > 0 and not db.hidden and not restingHidden()
    updateSampleContent(inEdit)
    if inEdit then
        anchor:Show()
    else
        local holdWidth, holdHeight = animationHoldingRect and animationHoldingRect()
        if holdWidth then
            anchor:SetSize(holdWidth, holdHeight or realHeight)
            anchor:Show()
        else
            anchor:SetSize(realWidth, realHeight)
            anchor:SetShown(realContent)
        end
    end
end

-- A click and a drag both press the mouse; deciding late is the trick.
-- GetCenter does not change when StartMoving rewrites the anchor, so an
-- actual pointer move is only visible in the center coordinates.
local function movedSinceDragStart(self)
    local origin = self.dragOrigin
    if not origin then
        return false
    end
    local centerX, centerY = self:GetCenter()
    if centerX and centerY and origin.centerX and origin.centerY then
        return math.abs(centerX - origin.centerX) > 3
            or math.abs(centerY - origin.centerY) > 3
    end
    local point, _, _, x, y = self:GetPoint()
    return point ~= origin.point
        or math.abs((tonumber(x) or 0) - origin.x) > 3
        or math.abs((tonumber(y) or 0) - origin.y) > 3
end

-- Alert system, modeled on BuffTap's: a sound when missing items appear, gated by a
-- minimum interval so it never spams, plus a pulsing glow on the icons. Sounds are
-- game sound kits only, resolved through the client's own table.

local ALERT_SOUNDS = {
    { key = "ding",    name = "Ding (game)",     id = 12867 },
    { key = "ready",   name = "Ready check",     constant = "READY_CHECK" },
    { key = "raid",    name = "Raid warning",    constant = "RAID_WARNING" },
    { key = "click",   name = "Interface click", constant = "IG_MAINMENU_OPTION_CHECKBOX_ON" },
    { key = "whisper", name = "Whisper ping",    constant = "TELL_MESSAGE" },
    { key = "alarm1",  name = "Alarm clock 1",   constant = "ALARM_CLOCK_WARNING_1" },
    { key = "alarm3",  name = "Alarm clock 3",   constant = "ALARM_CLOCK_WARNING_3" },
    { key = "quest",   name = "Quest complete",  constant = "IG_QUEST_LIST_COMPLETE" },
}
local DEFAULT_ALERT = "ding"

local function ResolveSoundID(sound)
    if sound.id and sound.id > 0 then
        return sound.id
    end
    if sound.constant and SOUNDKIT and SOUNDKIT[sound.constant] then
        return SOUNDKIT[sound.constant]
    end
    return nil
end

local function AlertKeyValid(key)
    for _, sound in ipairs(ALERT_SOUNDS) do
        if sound.key == key and ResolveSoundID(sound) then
            return true
        end
    end
    return false
end

local function AlertSoundName(key)
    for _, sound in ipairs(ALERT_SOUNDS) do
        if sound.key == key then
            return sound.name
        end
    end
    return key
end

-- Plays one sound kit on the chosen channel. Falls back to the Ding like BuffTap.
local function PlaySoundID(id)
    local channel = db.soundChannel == "SFX" and "SFX" or "Master"
    local ok, played = pcall(PlaySound, id, channel)
    if (not ok or played == false) and id ~= 12867 then
        pcall(PlaySound, 12867, channel)
    end
end

local function SelectedSoundID()
    for _, sound in ipairs(ALERT_SOUNDS) do
        if sound.key == db.alertKey then
            return ResolveSoundID(sound) or 12867
        end
    end
    return 12867
end

local lastAlertSound = 0
local alertHoldUntil = 0 -- no sounds right after loading, like BuffTap's loading pause

-- The real alert: gated by the switches, the loading pause and the minimum interval.
local function PlayAlert()
    -- No ding while the row is hidden or resting away either.
    if not db.alertSound or db.hidden or restingHidden() then
        return false
    end
    local now = GetTime()
    if now < alertHoldUntil or now - lastAlertSound < (db.soundInterval or 5) then
        return false
    end
    lastAlertSound = now
    PlaySoundID(SelectedSoundID())
    return true
end

-- Previews ignore the interval, so the options window and /ccheck test always play.
local function PreviewAlert()
    if not db.alertSound then
        print(CHAT_PREFIX .. "alert sounds are off. /ccheck alert turns them on.")
        return
    end
    PlaySoundID(SelectedSoundID())
end

local function OnButtonEnter(button)
    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(button.itemID)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Left-click: use", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Right-click: hide this item", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Select this element in Edit Mode to", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("configure it (/ccheck options opens it too)", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Drag to move; Edit Mode snaps to the grid (or use X/Y sliders)", 0.7, 0.7, 0.7)
    GameTooltip:Show()
end

-- Bronze border colors: normal and mouse-over.
local BORDER_COLOR = { 0.80, 0.58, 0.32 }
local BORDER_HOVER_COLOR = { 1.00, 0.78, 0.45 }
local CLICK_SOUND = SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON or 856

local function SetPressed(button, pressed)
    -- Pressed look: move the icon down a bit and make it darker.
    local offset = pressed and 1 or 0
    button.Icon:ClearAllPoints()
    button.Icon:SetPoint("TOPLEFT", BORDER_INSET + offset, -BORDER_INSET - offset)
    button.Icon:SetPoint("BOTTOMRIGHT", -BORDER_INSET + offset, BORDER_INSET - offset)
    local shade = pressed and 0.6 or 1
    button.Icon:SetVertexColor(shade, shade, shade)
end

local function SetBorderColor(button, color)
    button:SetBackdropBorderColor(color[1], color[2], color[3])
end

-- ── Use / removal animations ────────────────────────────────────────────
-- Consumable clicks and row changes play short, original effects. All visuals
-- live on a non-secure layer above the icons, so the click burst is safe in
-- combat. Layout motion (icon reflow, entry/exit fades) only runs out of
-- combat, where secure button positions may legally change.
-- Wrapped in a function so these implementation locals stay out of the main
-- chunk, which sits near Lua's 200-local ceiling.
local Anim = (function()
local FX_PATH = "Interface\\AddOns\\ConsumeCheck\\Textures\\Fx\\"
local FX_RING = "fx_ring.tga"
local FX_GLINT = "fx_glint.tga"
local FX_MOTE = "fx_mote.tga"
local FX_STREAK = "fx_streak.tga"
local FX_COLOR_GOLD = { 1.00, 0.79, 0.32 }
local FX_COLOR_HOT = { 1.00, 0.93, 0.66 }
local FX_COLOR_WHITE = { 1.00, 0.98, 0.91 }
local FX_DEFAULT_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

local fxLayer, fxDriver
local activeEffects = {}
local freeSprites, freeGhosts, freeLabelGhosts = {}, {}, {}
local layoutAnim
local anchorHoldUntil, anchorHoldWidth, anchorHoldHeight
local animationNeedsRefresh = false
local animationBroken = false
local StepAnimations, StepLayoutAnimation

local function clamp01(value)
    if value < 0 then
        return 0
    elseif value > 1 then
        return 1
    end
    return value
end

local function smoothRange(edge0, edge1, value)
    if edge0 == edge1 then
        return value >= edge1 and 1 or 0
    end
    local t = clamp01((value - edge0) / (edge1 - edge0))
    return t * t * (3 - 2 * t)
end

local function easeOutCubic(t)
    t = clamp01(t)
    local inverse = 1 - t
    return 1 - inverse * inverse * inverse
end

-- Small overshoot so entering icons land with a little weight.
local function easeOutSoftBack(t)
    t = clamp01(t)
    local c1 = 1.15
    local c3 = c1 + 1
    local x = t - 1
    return 1 + c3 * x * x * x + c1 * x * x
end

local function EnsureAnimationSystem()
    if fxDriver then
        return fxLayer ~= nil
    end
    if not anchor then
        return false
    end
    local ok = pcall(function()
        fxLayer = CreateFrame("Frame", nil, anchor)
        fxLayer:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
        fxLayer:SetSize(1, 1)
        fxLayer:EnableMouse(false)
        fxLayer:SetFrameLevel((anchor:GetFrameLevel() or 1) + 20)
        fxLayer:Hide()
        fxDriver = CreateFrame("Frame", nil, UIParent)
        fxDriver:Hide()
        fxDriver:SetScript("OnUpdate", function(_, elapsed)
            local success, err = pcall(StepAnimations, elapsed)
            if not success and not animationBroken then
                animationBroken = true
                print(CHAT_PREFIX .. "animation error: " .. tostring(err))
                if fxLayer then
                    fxLayer:Hide()
                end
                if fxDriver then
                    fxDriver:Hide()
                end
            end
        end)
    end)
    if not ok then
        fxLayer, fxDriver = nil, nil
        return false
    end
    return true
end

local function WakeAnimations()
    if not EnsureAnimationSystem() then
        return false
    end
    if fxLayer and not fxLayer:IsShown() then
        fxLayer:Show()
    end
    if fxDriver and not fxDriver:IsShown() then
        fxDriver:Show()
    end
    return true
end

local function AddEffect(effect)
    activeEffects[#activeEffects + 1] = effect
    WakeAnimations()
end

local function ReleaseSprite(sprite)
    if not sprite then
        return
    end
    local tex = sprite.tex
    if tex then
        tex:Hide()
        tex:ClearAllPoints()
    end
    sprite.texture = nil
    freeSprites[#freeSprites + 1] = sprite
end

local function HideSprite(sprite)
    if sprite and sprite.tex then
        sprite.tex:Hide()
    end
end

local function AcquireSprite()
    local sprite = table.remove(freeSprites)
    if not sprite then
        sprite = { tex = fxLayer:CreateTexture(nil, "OVERLAY") }
    end
    return sprite
end

local function SetSpriteImage(sprite, texture, blend, wrapped)
    if sprite.texture ~= texture or sprite.blend ~= blend or sprite.wrapped ~= wrapped then
        sprite.texture, sprite.blend, sprite.wrapped = texture, blend, wrapped
        local tex = sprite.tex
        if wrapped then
            local ok = pcall(tex.SetTexture, tex, texture, "CLAMP", "CLAMP", "LINEAR")
            if not ok then
                pcall(tex.SetTexture, tex, texture)
            end
        else
            pcall(tex.SetTexture, tex, texture)
        end
        if tex.SetBlendMode then
            tex:SetBlendMode(blend)
        end
    end
end

local function PlaceSprite(sprite, x, y, width, height, color, alpha, rotation)
    local tex = sprite.tex
    tex:ClearAllPoints()
    tex:SetPoint("CENTER", fxLayer, "TOPLEFT", x, -y)
    tex:SetSize(width, height)
    tex:SetVertexColor(color[1], color[2], color[3])
    tex:SetAlpha(clamp01(alpha))
    if tex.SetRotation then
        pcall(tex.SetRotation, tex, rotation or 0)
    end
    tex:Show()
end

local function DrawFxSprite(sprite, file, x, y, width, height, color, alpha, rotation)
    SetSpriteImage(sprite, FX_PATH .. file, "ADD", true)
    sprite.tex:SetTexCoord(0, 1, 0, 1)
    PlaceSprite(sprite, x, y, width, height, color, alpha, rotation)
end

local function DrawIconShard(sprite, texture, u0, v0, u1, v1, x, y, width, height, alpha, rotation)
    SetSpriteImage(sprite, texture, "BLEND", false)
    sprite.tex:SetTexCoord(u0, u1, v0, v1)
    PlaceSprite(sprite, x, y, width, height, FX_COLOR_WHITE, alpha, rotation)
end

local function AcquireGhost()
    local ghost = table.remove(freeGhosts)
    if ghost then
        return ghost
    end
    local template = BackdropTemplateMixin and "BackdropTemplate" or nil
    ghost = CreateFrame("Frame", nil, fxLayer, template)
    ghost:EnableMouse(false)
    ghost:SetFrameLevel((anchor:GetFrameLevel() or 1) + 22)
    if ghost.SetBackdrop then
        ghost:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 10,
            insets = { left = 2, right = 2, top = 2, bottom = 2 },
        })
        ghost:SetBackdropColor(0, 0, 0, 0.8)
        ghost:SetBackdropBorderColor(0.80, 0.58, 0.32, 1)
    else
        local background = ghost:CreateTexture(nil, "BACKGROUND")
        setFlatColor(background, 0, 0, 0, 0.8)
        background:SetAllPoints()
    end
    ghost.Icon = ghost:CreateTexture(nil, "ARTWORK")
    ghost.Icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    ghost.Icon:SetPoint("TOPLEFT", BORDER_INSET, -BORDER_INSET)
    ghost.Icon:SetPoint("BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
    ghost.Count = ghost:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    ghost.Count:SetPoint("BOTTOMRIGHT", -3, 3)
    ghost.Flash = ghost:CreateTexture(nil, "OVERLAY")
    ghost.Flash:SetTexture("Interface\\Buttons\\WHITE8X8")
    if ghost.Flash.SetBlendMode then
        ghost.Flash:SetBlendMode("ADD")
    end
    ghost.Flash:SetVertexColor(1, 0.92, 0.72, 0.55)
    ghost.Flash:SetPoint("TOPLEFT", BORDER_INSET, -BORDER_INSET)
    ghost.Flash:SetPoint("BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
    ghost.Flash:SetAlpha(0)
    ghost:Hide()
    return ghost
end

local function ReleaseGhost(ghost)
    if not ghost then
        return
    end
    ghost:Hide()
    freeGhosts[#freeGhosts + 1] = ghost
end

local function RepositionGhost(ghost, cx, cy)
    ghost:ClearAllPoints()
    ghost:SetPoint("CENTER", fxLayer, "TOPLEFT", cx, -cy)
end

local function ConfigureGhost(ghost, iconTexture, count, cx, cy, size, alpha, scale)
    ghost:SetSize(size, size)
    RepositionGhost(ghost, cx, cy)
    if ghost.SetScale then
        ghost:SetScale(scale or 1)
    end
    pcall(ghost.Icon.SetTexture, ghost.Icon, iconTexture or FX_DEFAULT_ICON)
    ghost.Icon:SetVertexColor(1, 1, 1)
    if ghost.Icon.SetDesaturated then
        ghost.Icon:SetDesaturated(combatActive())
    end
    ghost.Count:SetText(count or "")
    ghost.Flash:SetAlpha(0)
    ghost:SetAlpha(alpha or 1)
    ghost:Show()
end

local function AcquireLabelGhost()
    local label = table.remove(freeLabelGhosts)
    if label then
        return label
    end
    label = fxLayer:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    label:SetTextColor(1, 0.8, 0.35)
    return label
end

local function ReleaseLabelGhost(label)
    if not label then
        return
    end
    label:Hide()
    freeLabelGhosts[#freeLabelGhosts + 1] = label
end

local function PlaceButtonAt(button, x, y)
    if not button then
        return
    end
    button:ClearAllPoints()
    button:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, y)
end

local function PlaceLabelAt(label, x)
    if not label then
        return
    end
    label:ClearAllPoints()
    label:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, 0)
end

-- A quick golden pop on click: the icon lunges forward, rings expand, a star
-- glint flashes, and a few sparks fly out. Safe in combat because only the
-- non-secure effect layer is touched.
local function PlayUseBurst(button)
    if not db or db.animations == false or editModeActive or not button then
        return
    end
    if not EnsureAnimationSystem() then
        return
    end
    local icon = button.iconTexture
    if (not icon or icon == "") and button.Icon and button.Icon.GetTexture then
        icon = button.Icon:GetTexture()
    end
    if not icon or icon == "" then
        icon = FX_DEFAULT_ICON
    end
    local count = button.Count and button.Count:GetText() or ""
    local _, _, px, py = button:GetPoint()
    px = tonumber(px) or button.layoutX or 0
    py = tonumber(py) or button.layoutY or -LABEL_HEIGHT
    local width = button:GetWidth() or (db.iconSize or ICON_SIZE)
    local height = button:GetHeight() or width
    local cx, cy = px + width / 2, -py + height / 2
    local scale = width / 32

    local ghost = AcquireGhost()
    ConfigureGhost(ghost, icon, count, cx, cy, width, 1, 1)
    local ring1, ring2 = AcquireSprite(), AcquireSprite()
    local glint1, glint2 = AcquireSprite(), AcquireSprite()
    local particles = {}
    for i = 1, 12 do
        local angle = math.random() * math.pi * 2
        particles[#particles + 1] = {
            sprite = AcquireSprite(),
            kind = "mote",
            angle = angle,
            distance = width * (0.55 + math.random() * 0.95),
            rise = width * (0.10 + math.random() * 0.28),
            life = 0.34 + math.random() * 0.22,
            delay = math.random() * 0.03,
            size = (2.4 + math.random() * 4.2) * scale,
            alpha = 0.75 + math.random() * 0.25,
            phase = math.random() * math.pi * 2,
            color = (i % 3 == 0) and FX_COLOR_HOT or FX_COLOR_GOLD,
        }
    end
    for i = 1, 5 do
        local angle = (i - 1) * (math.pi * 2 / 5) + math.random() * 0.5
        particles[#particles + 1] = {
            sprite = AcquireSprite(),
            kind = "streak",
            angle = angle,
            distance = width * (0.95 + math.random() * 0.55),
            life = 0.26 + math.random() * 0.10,
            delay = 0.01 + math.random() * 0.02,
            length = width * (0.36 + math.random() * 0.26),
            thick = math.max(1.8, 3.2 * scale),
            alpha = 0.85,
            color = (i % 2 == 0) and FX_COLOR_HOT or FX_COLOR_WHITE,
        }
    end

    AddEffect({
        t = 0,
        duration = 0.60,
        update = function(_, t)
            local ghostProgress = clamp01(t / 0.24)
            if ghostProgress < 1 then
                local eased = easeOutCubic(ghostProgress)
                ghost:SetScale(1 + 0.26 * eased)
                ghost:SetAlpha((1 - ghostProgress) ^ 1.25)
                ghost.Flash:SetAlpha(0.55 * (1 - ghostProgress) ^ 2)
            elseif ghost:IsShown() then
                ghost:Hide()
            end

            local ringProgress = clamp01(t / 0.44)
            if ringProgress < 1 then
                local span = width * (0.85 + 2.35 * easeOutCubic(ringProgress))
                local alpha = 0.85 * smoothRange(0, 0.10, ringProgress) * (1 - ringProgress) ^ 1.6
                DrawFxSprite(ring1, FX_RING, cx, cy, span, span, FX_COLOR_GOLD, alpha, 0)
            else
                HideSprite(ring1)
            end
            local ringTime2 = t - 0.06
            local ringProgress2 = clamp01(ringTime2 / 0.40)
            if ringTime2 > 0 and ringProgress2 < 1 then
                local span = width * (0.70 + 2.05 * easeOutCubic(ringProgress2))
                local alpha = 0.55 * smoothRange(0, 0.12, ringProgress2) * (1 - ringProgress2) ^ 1.8
                DrawFxSprite(ring2, FX_RING, cx, cy, span, span, FX_COLOR_WHITE, alpha, 0)
            else
                HideSprite(ring2)
            end

            local glintProgress = clamp01(t / 0.40)
            if glintProgress < 1 then
                local eased = easeOutCubic(glintProgress)
                local span = width * (0.72 + 1.42 * eased)
                local alpha = 0.95 * smoothRange(0, 0.12, glintProgress) * (1 - glintProgress) ^ 1.55
                DrawFxSprite(glint1, FX_GLINT, cx, cy, span, span, FX_COLOR_WHITE, alpha, -0.35 + 0.8 * eased)
                local span2 = width * (0.42 + 0.95 * eased)
                local alpha2 = 0.70 * smoothRange(0, 0.14, glintProgress) * (1 - glintProgress) ^ 1.7
                DrawFxSprite(glint2, FX_GLINT, cx, cy, span2, span2, FX_COLOR_GOLD, alpha2, 0.5 - 0.9 * eased)
            else
                HideSprite(glint1)
                HideSprite(glint2)
            end

            for _, particle in ipairs(particles) do
                local localTime = t - particle.delay
                local progress = clamp01(localTime / particle.life)
                if localTime <= 0 or progress >= 1 then
                    HideSprite(particle.sprite)
                elseif particle.kind == "mote" then
                    local eased = easeOutCubic(progress)
                    local distance = particle.distance * eased
                    local x = cx + math.cos(particle.angle) * distance
                    local y = cy + math.sin(particle.angle) * distance - particle.rise * progress * progress
                    local twinkle = 0.75 + 0.25 * math.sin(particle.phase + progress * 12)
                    local alpha = smoothRange(0, 0.10, progress) * (1 - progress) ^ 1.35
                        * particle.alpha * twinkle
                    local size = particle.size * (0.75 + 0.45 * (1 - progress))
                    DrawFxSprite(particle.sprite, FX_MOTE, x, y, size, size, particle.color, alpha, 0)
                else
                    local eased = easeOutCubic(progress)
                    local distance = particle.distance * eased
                    local x = cx + math.cos(particle.angle) * distance
                    local y = cy + math.sin(particle.angle) * distance - width * 0.12 * progress * progress
                    local alpha = (1 - progress) ^ 1.45 * particle.alpha
                    local length = particle.length * (1 - 0.35 * progress)
                    DrawFxSprite(particle.sprite, FX_STREAK, x, y, length, particle.thick,
                        particle.color, alpha, -particle.angle)
                end
            end
        end,
        finish = function()
            ReleaseGhost(ghost)
            ReleaseSprite(ring1)
            ReleaseSprite(ring2)
            ReleaseSprite(glint1)
            ReleaseSprite(glint2)
            for _, particle in ipairs(particles) do
                ReleaseSprite(particle.sprite)
            end
        end,
    })
end

-- The icon leaves by shattering into nine spinning pieces while a ring flashes
-- and golden embers drift upward. Returns the effect's total time so the row
-- can stay shown while the last item fades.
local function SpawnExitEffect(old, cx, cy, delay)
    if not EnsureAnimationSystem() then
        return 0
    end
    local icon = old.icon
    if not icon or icon == "" then
        icon = FX_DEFAULT_ICON
    end
    local size = old.w or old.h or 32
    local scale = size / 32
    local ghost = AcquireGhost()
    ConfigureGhost(ghost, icon, old.count or "", cx, cy, size, 1, 1)
    local ring = AcquireSprite()
    local glint = AcquireSprite()

    local shards = {}
    local cell = 1 / 3
    local iconMin, iconMax = 0.07, 0.93
    local pieceSize = size / 3 + 0.8
    for row = 0, 2 do
        for col = 0, 2 do
            local u0 = iconMin + (iconMax - iconMin) * (col * cell)
            local u1 = iconMin + (iconMax - iconMin) * ((col + 1) * cell)
            local v0 = iconMin + (iconMax - iconMin) * (row * cell)
            local v1 = iconMin + (iconMax - iconMin) * ((row + 1) * cell)
            local dx, dy = col - 1, row - 1
            if dx == 0 and dy == 0 then
                local angle = math.random() * math.pi * 2
                dx, dy = math.cos(angle) * 0.35, math.sin(angle) * 0.35 - 0.45
            else
                local length = math.sqrt(dx * dx + dy * dy)
                dx, dy = dx / length, dy / length
            end
            local jitter = (math.random() - 0.5) * 0.35
            local cosJ, sinJ = math.cos(jitter), math.sin(jitter)
            shards[#shards + 1] = {
                sprite = AcquireSprite(),
                u0 = u0, v0 = v0, u1 = u1, v1 = v1,
                x = cx + (col - 1) * (size / 3),
                y = cy + (row - 1) * (size / 3),
                dirX = dx * cosJ - dy * sinJ,
                dirY = dx * sinJ + dy * cosJ,
                travel = size * (0.30 + math.random() * 0.42),
                lift = size * (0.18 + math.random() * 0.30),
                spin = (math.random() - 0.5) * 4.2,
                life = 0.44 + math.random() * 0.10,
                delay = math.random() * 0.02,
            }
        end
    end

    local embers = {}
    for i = 1, 14 do
        embers[#embers + 1] = {
            sprite = AcquireSprite(),
            x = cx + (math.random() - 0.5) * size * 0.72,
            y = cy + (math.random() - 0.5) * size * 0.60,
            rise = size * (0.55 + math.random() * 0.95),
            sway = size * (0.04 + math.random() * 0.11),
            phase = math.random() * math.pi * 2,
            life = 0.48 + math.random() * 0.38,
            delay = math.random() * 0.09,
            size = (2.1 + math.random() * 3.6) * scale,
            alpha = 0.72 + math.random() * 0.28,
            color = (i % 3 == 0) and FX_COLOR_WHITE
                or ((i % 2 == 0) and FX_COLOR_HOT or FX_COLOR_GOLD),
        }
    end

    local effect = {
        t = 0,
        delay = delay or 0,
        duration = 1.02,
        update = function(_, t)
            local ghostProgress = clamp01(t / 0.26)
            if ghostProgress < 1 then
                local eased = easeOutCubic(ghostProgress)
                ghost:SetScale(1 + 0.10 * eased)
                RepositionGhost(ghost, cx, cy - 4 * eased)
                ghost:SetAlpha((1 - ghostProgress) ^ 1.15)
                ghost.Flash:SetAlpha(0.55 * (1 - ghostProgress) ^ 2)
            elseif ghost:IsShown() then
                ghost:Hide()
            end

            local ringProgress = clamp01(t / 0.46)
            if ringProgress < 1 then
                local span = size * (0.95 + 2.05 * easeOutCubic(ringProgress))
                local alpha = 0.78 * smoothRange(0, 0.08, ringProgress) * (1 - ringProgress) ^ 1.55
                DrawFxSprite(ring, FX_RING, cx, cy, span, span, FX_COLOR_GOLD, alpha, 0)
            else
                HideSprite(ring)
            end

            local glintProgress = clamp01(t / 0.42)
            if glintProgress < 1 then
                local eased = easeOutCubic(glintProgress)
                local span = size * (0.55 + 1.25 * eased)
                local alpha = 0.88 * smoothRange(0, 0.10, glintProgress) * (1 - glintProgress) ^ 1.65
                DrawFxSprite(glint, FX_GLINT, cx, cy, span, span, FX_COLOR_WHITE, alpha, 0.25 + 0.65 * eased)
            else
                HideSprite(glint)
            end

            for _, shard in ipairs(shards) do
                local localTime = t - shard.delay
                local progress = clamp01(localTime / shard.life)
                if localTime <= 0 or progress >= 1 then
                    HideSprite(shard.sprite)
                else
                    local eased = easeOutCubic(progress)
                    local x = shard.x + shard.dirX * shard.travel * eased
                    local y = shard.y + shard.dirY * shard.travel * eased - shard.lift * progress * progress
                    local alpha = (1 - progress) ^ 1.15
                    local piece = pieceSize * (1 - 0.32 * progress)
                    DrawIconShard(shard.sprite, icon, shard.u0, shard.v0, shard.u1, shard.v1,
                        x, y, piece, piece, alpha, shard.spin * progress)
                end
            end

            for _, ember in ipairs(embers) do
                local localTime = t - ember.delay
                local progress = clamp01(localTime / ember.life)
                if localTime <= 0 or progress >= 1 then
                    HideSprite(ember.sprite)
                else
                    local eased = easeOutCubic(progress)
                    local x = ember.x + math.sin(ember.phase + progress * 6.2) * ember.sway
                    local y = ember.y - ember.rise * eased
                    local alpha = smoothRange(0, 0.12, progress) * (1 - progress) ^ 1.55 * ember.alpha
                    local sizeNow = ember.size * (0.78 + 0.22 * math.sin(ember.phase + progress * 14))
                    DrawFxSprite(ember.sprite, FX_MOTE, x, y, sizeNow, sizeNow, ember.color, alpha, 0)
                end
            end
        end,
        finish = function()
            ReleaseGhost(ghost)
            ReleaseSprite(ring)
            ReleaseSprite(glint)
            for _, shard in ipairs(shards) do
                ReleaseSprite(shard.sprite)
            end
            for _, ember in ipairs(embers) do
                ReleaseSprite(ember.sprite)
            end
        end,
    }
    AddEffect(effect)
    return effect.delay + effect.duration
end

local function SpawnLabelGhost(text, x, delay)
    if not text or text == "" or not EnsureAnimationSystem() then
        return 0
    end
    local ghost = AcquireLabelGhost()
    ghost:SetText(text)
    ghost:SetAlpha(1)
    ghost:ClearAllPoints()
    ghost:SetPoint("TOPLEFT", fxLayer, "TOPLEFT", x, 0)
    ghost:Show()
    local effect = {
        t = 0,
        delay = delay or 0,
        duration = 0.26,
        update = function(_, t)
            local progress = clamp01(t / 0.26)
            local eased = easeOutCubic(progress)
            ghost:ClearAllPoints()
            ghost:SetPoint("TOPLEFT", fxLayer, "TOPLEFT", x, 4 * eased)
            ghost:SetAlpha((1 - progress) ^ 1.2)
        end,
        finish = function()
            ReleaseLabelGhost(ghost)
        end,
    }
    AddEffect(effect)
    return effect.delay + effect.duration
end

-- Captures where every visible icon and header is right now, before Refresh
-- rewrites them. Reading GetPoint also picks up mid-flight positions when a
-- new refresh lands while an earlier slide is still moving.
local function CaptureLayoutState()
    local state = {
        buttons = {},
        order = {},
        labels = {},
        labelOrder = {},
        anchorW = anchor:GetWidth() or 0,
        anchorH = anchor:GetHeight() or 0,
    }
    for index = 1, shownButtons do
        local button = buttons[index]
        if button and button:IsShown() and button.itemID then
            local _, _, pointX, pointY = button:GetPoint()
            pointX = tonumber(pointX) or button.layoutX or 0
            pointY = tonumber(pointY) or button.layoutY or -LABEL_HEIGHT
            local width = button:GetWidth() or (db and db.iconSize) or ICON_SIZE
            local height = button:GetHeight() or width
            state.buttons[button.itemID] = {
                id = button.itemID,
                x = pointX,
                y = pointY,
                w = width,
                h = height,
                icon = button.iconTexture or (button.Icon and button.Icon:GetTexture()) or FX_DEFAULT_ICON,
                count = button.Count and button.Count:GetText() or "",
            }
            state.order[#state.order + 1] = button.itemID
        end
    end
    for index = 1, shownLabels do
        local label = headerLabels[index]
        if label and label:IsShown() and label.category then
            local _, _, pointX = label:GetPoint()
            pointX = tonumber(pointX) or label.layoutX or 0
            state.labels[label.category] = {
                category = label.category,
                x = pointX,
                text = label:GetText() or "",
            }
            state.labelOrder[#state.labelOrder + 1] = label.category
        end
    end
    return state
end

StepLayoutAnimation = function(dt)
    local anim = layoutAnim
    if not anim then
        return
    end
    anim.time = anim.time + dt
    local time = anim.time
    for _, entry in ipairs(anim.buttons) do
        local button = entry.button
        if button then
            local localTime = time - (entry.delay or 0)
            if localTime < 0 then
                -- Keep the initial state set by StartLayoutAnimation.
            elseif localTime >= (entry.duration or 0.30) then
                if not entry.done then
                    entry.done = true
                    PlaceButtonAt(button, entry.toX, entry.toY)
                    if button.SetAlpha then
                        button:SetAlpha(1)
                    end
                end
            else
                local progress = localTime / (entry.duration or 0.30)
                if entry.kind == "enter" then
                    local eased = easeOutSoftBack(progress)
                    PlaceButtonAt(button, entry.toX, entry.toY - 6 * (1 - eased))
                    if button.SetAlpha then
                        button:SetAlpha(smoothRange(0, 0.7, progress))
                    end
                else
                    local eased = easeOutCubic(progress)
                    PlaceButtonAt(button,
                        entry.fromX + (entry.toX - entry.fromX) * eased,
                        entry.fromY + (entry.toY - entry.fromY) * eased)
                    if button.SetAlpha then
                        button:SetAlpha(1)
                    end
                end
            end
        end
    end
    for _, entry in ipairs(anim.labels) do
        local label = entry.label
        if label then
            local localTime = time - (entry.delay or 0)
            if localTime < 0 then
                -- Keep the initial state.
            elseif localTime >= (entry.duration or 0.30) then
                if not entry.done then
                    entry.done = true
                    PlaceLabelAt(label, entry.toX)
                    if label.SetAlpha then
                        label:SetAlpha(1)
                    end
                end
            else
                local progress = localTime / (entry.duration or 0.30)
                if entry.kind == "enter" then
                    PlaceLabelAt(label, entry.toX)
                    if label.SetAlpha then
                        label:SetAlpha(smoothRange(0, 1, progress))
                    end
                else
                    local eased = easeOutCubic(progress)
                    PlaceLabelAt(label, entry.fromX + (entry.toX - entry.fromX) * eased)
                    if label.SetAlpha then
                        label:SetAlpha(1)
                    end
                end
            end
        end
    end
    if time >= anim.total then
        for _, entry in ipairs(anim.buttons) do
            if entry.button then
                PlaceButtonAt(entry.button, entry.toX, entry.toY)
                if entry.button.SetAlpha then
                    entry.button:SetAlpha(1)
                end
            end
        end
        for _, entry in ipairs(anim.labels) do
            if entry.label then
                PlaceLabelAt(entry.label, entry.toX)
                if entry.label.SetAlpha then
                    entry.label:SetAlpha(1)
                end
            end
        end
        layoutAnim = nil
    end
end

StepAnimations = function(elapsed)
    local dt = tonumber(elapsed) or 0
    if dt < 0 then
        dt = 0
    elseif dt > 0.1 then
        dt = 0.1
    end
    if layoutAnim then
        StepLayoutAnimation(dt)
    end
    for index = #activeEffects, 1, -1 do
        local effect = activeEffects[index]
        effect.t = effect.t + dt
        local localTime = effect.t - (effect.delay or 0)
        if localTime > 0 and effect.update then
            effect.update(effect, localTime)
        end
        if effect.t >= (effect.delay or 0) + effect.duration then
            table.remove(activeEffects, index)
            if effect.finish then
                effect.finish(effect)
            end
        end
    end
    local now = GetTime()
    if not layoutAnim and #activeEffects == 0 then
        if anchorHoldUntil and now < anchorHoldUntil then
            -- Keep the driver alive until the exit hold expires.
        else
            if anchorHoldUntil then
                anchorHoldUntil, anchorHoldWidth, anchorHoldHeight = nil, nil, nil
                if updateDisplay then
                    updateDisplay()
                end
            end
            if fxLayer then
                fxLayer:Hide()
            end
            if fxDriver then
                fxDriver:Hide()
            end
        end
    end
end

local function CancelLayoutAnimation(snapButtons)
    local anim = layoutAnim
    layoutAnim = nil
    if not anim then
        return
    end
    -- Header labels are plain fontstrings, safe to settle at any time.
    for _, entry in ipairs(anim.labels or {}) do
        if entry.label then
            PlaceLabelAt(entry.label, entry.toX)
            if entry.label.SetAlpha then
                entry.label:SetAlpha(1)
            end
        end
    end
    if snapButtons then
        for _, entry in ipairs(anim.buttons or {}) do
            if entry.button then
                PlaceButtonAt(entry.button, entry.toX, entry.toY)
                if entry.button.SetAlpha then
                    entry.button:SetAlpha(1)
                end
            end
        end
    end
end

local function ClearEffects()
    while #activeEffects > 0 do
        local effect = table.remove(activeEffects)
        if effect.finish then
            pcall(effect.finish, effect)
        end
    end
end

local function StopAllAnimations(snapButtons)
    ClearEffects()
    CancelLayoutAnimation(snapButtons)
    anchorHoldUntil, anchorHoldWidth, anchorHoldHeight = nil, nil, nil
    if fxLayer then
        fxLayer:Hide()
    end
    if fxDriver then
        fxDriver:Hide()
    end
end

local function StopAnimationsForEditMode()
    animationNeedsRefresh = false
    StopAllAnimations(true)
end

local function OnCombatStartAnimations()
    local hadLayout = layoutAnim ~= nil
    StopAllAnimations(false)
    if hadLayout then
        animationNeedsRefresh = true
    end
end

local function OnCombatEndAnimations()
    local needsRefresh = animationNeedsRefresh
    animationNeedsRefresh = false
    return needsRefresh
end

-- While the last missing item dissolves, keep the anchor shown at its old size
-- so the exit effect has something to live on; it hides once the hold expires.
animationHoldingRect = function()
    if not anchorHoldUntil or not anchorHoldWidth then
        return nil
    end
    if GetTime() >= anchorHoldUntil then
        return nil
    end
    if realWidth > 0 or not db or db.hidden or restingHidden() or editModeActive or combatActive() then
        return nil
    end
    return anchorHoldWidth, anchorHoldHeight or realHeight
end

-- Starts exit, entrance and reflow motion after Refresh has written the new
-- layout. The item set must actually differ: pure size changes snap instantly.
local function StartLayoutAnimation(previous, options)
    if not (previous and options and db) then
        return
    end
    if options.initial or not options.canAnimate or db.animations == false then
        return
    end
    if editModeActive or combatActive() then
        return
    end

    local newButtons = {}
    local added, moved = {}, {}
    for index = 1, shownButtons do
        local button = buttons[index]
        if button and button.itemID then
            newButtons[button.itemID] = button
            local old = previous.buttons[button.itemID]
            local toX = button.layoutX or 0
            local toY = button.layoutY or -LABEL_HEIGHT
            if not old then
                added[#added + 1] = { button = button, toX = toX, toY = toY, index = index }
            elseif math.abs((old.x or 0) - toX) > 0.5 or math.abs((old.y or 0) - toY) > 0.5 then
                moved[#moved + 1] = {
                    button = button,
                    fromX = old.x or 0,
                    fromY = old.y or toY,
                    toX = toX,
                    toY = toY,
                    index = index,
                }
            end
        end
    end
    local removed = {}
    for _, id in ipairs(previous.order or {}) do
        local old = previous.buttons[id]
        if old and not newButtons[id] then
            removed[#removed + 1] = old
        end
    end
    if #removed == 0 and #added == 0 then
        return
    end
    if #removed + #added > 14 then
        return
    end

    local newLabels = {}
    local addedLabels, movedLabels = {}, {}
    for index = 1, shownLabels do
        local label = headerLabels[index]
        if label and label.category then
            newLabels[label.category] = label
            local old = previous.labels[label.category]
            local toX = label.layoutX or 0
            if not old then
                addedLabels[#addedLabels + 1] = { label = label, toX = toX, index = index }
            elseif math.abs((old.x or 0) - toX) > 0.5 then
                movedLabels[#movedLabels + 1] = {
                    label = label,
                    fromX = old.x or toX,
                    toX = toX,
                    index = index,
                }
            end
        end
    end
    local removedLabels = {}
    for _, category in ipairs(previous.labelOrder or {}) do
        local old = previous.labels[category]
        if old and not newLabels[category] then
            removedLabels[#removedLabels + 1] = old
        end
    end

    local maxHold = 0
    for index, old in ipairs(removed) do
        local delay = math.min(0.14, (index - 1) * 0.035)
        local cx = (old.x or 0) + (old.w or ICON_SIZE) / 2
        local cy = -(old.y or -LABEL_HEIGHT) + (old.h or old.w or ICON_SIZE) / 2
        local endTime = SpawnExitEffect(old, cx, cy, delay) or 0
        if endTime > maxHold then
            maxHold = endTime
        end
    end
    for index, old in ipairs(removedLabels) do
        local delay = math.min(0.10, (index - 1) * 0.025)
        local endTime = SpawnLabelGhost(old.text, old.x or 0, delay) or 0
        if endTime > maxHold then
            maxHold = endTime
        end
    end

    local buttonEntries = {}
    for _, entry in ipairs(moved) do
        PlaceButtonAt(entry.button, entry.fromX, entry.fromY)
        if entry.button.SetAlpha then
            entry.button:SetAlpha(1)
        end
        buttonEntries[#buttonEntries + 1] = {
            button = entry.button,
            kind = "move",
            fromX = entry.fromX,
            fromY = entry.fromY,
            toX = entry.toX,
            toY = entry.toY,
            delay = 0.03 + math.min(0.08, (entry.index - 1) * 0.012),
            duration = 0.30,
        }
    end
    for index, entry in ipairs(added) do
        local delay = 0.05 + math.min(0.12, (index - 1) * 0.03)
        PlaceButtonAt(entry.button, entry.toX, entry.toY - 6)
        if entry.button.SetAlpha then
            entry.button:SetAlpha(0)
        end
        buttonEntries[#buttonEntries + 1] = {
            button = entry.button,
            kind = "enter",
            toX = entry.toX,
            toY = entry.toY,
            delay = delay,
            duration = 0.32,
        }
    end
    local labelEntries = {}
    for _, entry in ipairs(movedLabels) do
        PlaceLabelAt(entry.label, entry.fromX)
        if entry.label.SetAlpha then
            entry.label:SetAlpha(1)
        end
        labelEntries[#labelEntries + 1] = {
            label = entry.label,
            kind = "move",
            fromX = entry.fromX,
            toX = entry.toX,
            delay = 0.02,
            duration = 0.30,
        }
    end
    for _, entry in ipairs(addedLabels) do
        PlaceLabelAt(entry.label, entry.toX)
        if entry.label.SetAlpha then
            entry.label:SetAlpha(0)
        end
        labelEntries[#labelEntries + 1] = {
            label = entry.label,
            kind = "enter",
            toX = entry.toX,
            delay = 0.04,
            duration = 0.26,
        }
    end

    local total = 0
    for _, entry in ipairs(buttonEntries) do
        local finishAt = (entry.delay or 0) + (entry.duration or 0)
        if finishAt > total then
            total = finishAt
        end
    end
    for _, entry in ipairs(labelEntries) do
        local finishAt = (entry.delay or 0) + (entry.duration or 0)
        if finishAt > total then
            total = finishAt
        end
    end
    if #buttonEntries > 0 or #labelEntries > 0 then
        layoutAnim = { time = 0, total = total, buttons = buttonEntries, labels = labelEntries }
    end

    if (options.newMissing or 0) <= 0 and (#removed > 0 or #removedLabels > 0) then
        local holdDuration = math.max(total, maxHold)
        if holdDuration > 0 then
            anchorHoldWidth = (previous.anchorW and previous.anchorW > 0) and previous.anchorW
                or (anchor:GetWidth() or 0)
            anchorHoldHeight = (previous.anchorH and previous.anchorH > 0) and previous.anchorH
                or (anchor:GetHeight() or 0)
            anchorHoldUntil = GetTime() + holdDuration + 0.06
        end
    end
    if #activeEffects > 0 or layoutAnim or (anchorHoldUntil and GetTime() < anchorHoldUntil) then
        WakeAnimations()
    end
end

return {
    PlayUseBurst = PlayUseBurst,
    CaptureLayoutState = CaptureLayoutState,
    CancelLayoutAnimation = CancelLayoutAnimation,
    StartLayoutAnimation = StartLayoutAnimation,
    StopForEditMode = StopAnimationsForEditMode,
    OnCombatStart = OnCombatStartAnimations,
    OnCombatEnd = OnCombatEndAnimations,
    StopAll = StopAllAnimations,
}
end)()

local function OnButtonPostClick(button, mouseButton, down)
    if mouseButton == "LeftButton" and down then
        PlaySound(CLICK_SOUND)
        if db and db.animations ~= false and not editModeActive then
            Anim.PlayUseBurst(button)
        end
    end
    if mouseButton == "RightButton" and not down then
        db.ignored[button.itemID] = true
        local name = GetItemInfoCompat(button.itemID) or ("item " .. button.itemID)
        print(CHAT_PREFIX .. "hiding " .. name .. ". Use /ccheck options to show it again.")
        pendingRefresh = true
        if not InCombatLockdown() then
            anchor.Refresh()
        end
        UpdateOptions()
    end
end

local function GetButton(index)
    local button = buttons[index]
    if button then
        return button
    end

    -- Newer clients need BackdropTemplate for SetBackdrop. Older clients have it on every frame.
    local template = BackdropTemplateMixin and "SecureActionButtonTemplate,BackdropTemplate" or "SecureActionButtonTemplate"
    button = CreateFrame("Button", "ConsumeCheckButton" .. index, anchor, template)
    button:SetSize(ICON_SIZE, ICON_SIZE)
    button:RegisterForClicks("AnyUp", "AnyDown")
    button:SetAttribute("type1", "item")

    -- Classic tooltip edge, colored bronze.
    button:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 10,
        insets = { left = 2, right = 2, top = 2, bottom = 2 },
    })
    button:SetBackdropColor(0, 0, 0, 0.8)
    SetBorderColor(button, BORDER_COLOR)

    button.Icon = button:CreateTexture(nil, "ARTWORK")
    button.Icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    SetPressed(button, false)

    button.Count = button:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
    button.Count:SetPoint("BOTTOMRIGHT", -3, 3)

    -- Indication textures, reused for every refresh; ApplyEffect turns them on and off.
    -- button.Pulse is a soft gold overlay (glow); the border strips form the gold
    -- inset border drawn just inside the icon.
    button.Pulse = button:CreateTexture(nil, "OVERLAY")
    button.Pulse:SetTexture("Interface\\Buttons\\WHITE8X8")
    button.Pulse:SetBlendMode("ADD")
    button.Pulse:SetVertexColor(1, 0.78, 0.3)
    button.Pulse:SetPoint("TOPLEFT", BORDER_INSET, -BORDER_INSET)
    button.Pulse:SetPoint("BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
    button.Pulse:SetAlpha(0)
    button.PulseGroup = button.Pulse:CreateAnimationGroup()
    button.PulseGroup:SetLooping("REPEAT")
    local pulseUp = button.PulseGroup:CreateAnimation("Alpha")
    pulseUp:SetFromAlpha(0)
    pulseUp:SetToAlpha(0.45)
    pulseUp:SetDuration(0.55)
    pulseUp:SetSmoothing("IN")
    local pulseDown = button.PulseGroup:CreateAnimation("Alpha")
    pulseDown:SetFromAlpha(0.45)
    pulseDown:SetToAlpha(0)
    pulseDown:SetDuration(0.55)
    pulseDown:SetSmoothing("OUT")

    -- The gold inset border: four thin strips drawn just inside the icon's edges.
    -- Each strip carries its own alpha loop, used by the "pulsing border" indication.
    local function MakeBorderStrip()
        local strip = button:CreateTexture(nil, "OVERLAY")
        strip:SetTexture("Interface\\Buttons\\WHITE8X8")
        strip:SetVertexColor(1, 0.78, 0.3)
        strip:SetAlpha(0)
        local group = strip:CreateAnimationGroup()
        group:SetLooping("REPEAT")
        local borderUp = group:CreateAnimation("Alpha")
        borderUp:SetFromAlpha(0.35)
        borderUp:SetToAlpha(1)
        borderUp:SetDuration(0.7)
        borderUp:SetSmoothing("IN")
        local borderDown = group:CreateAnimation("Alpha")
        borderDown:SetFromAlpha(1)
        borderDown:SetToAlpha(0.35)
        borderDown:SetDuration(0.7)
        borderDown:SetSmoothing("OUT")
        strip.EffectGroup = group
        return strip
    end

    button.BorderStrips = {}
    for stripIndex = 1, 4 do
        local strip = MakeBorderStrip()
        if stripIndex == 1 then -- top
            strip:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER_INSET, -BORDER_INSET)
            strip:SetPoint("TOPRIGHT", button, "TOPRIGHT", -BORDER_INSET, -BORDER_INSET)
            strip:SetHeight(1)
        elseif stripIndex == 2 then -- bottom
            strip:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", BORDER_INSET, BORDER_INSET)
            strip:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
            strip:SetHeight(1)
        elseif stripIndex == 3 then -- left
            strip:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER_INSET, -BORDER_INSET)
            strip:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", BORDER_INSET, BORDER_INSET)
            strip:SetWidth(1)
        else -- right
            strip:SetPoint("TOPRIGHT", button, "TOPRIGHT", -BORDER_INSET, -BORDER_INSET)
            strip:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
            strip:SetWidth(1)
        end
        button.BorderStrips[stripIndex] = strip
    end

    button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    button:GetHighlightTexture():SetPoint("TOPLEFT", BORDER_INSET, -BORDER_INSET)
    button:GetHighlightTexture():SetPoint("BOTTOMRIGHT", -BORDER_INSET, BORDER_INSET)
    button:SetScript("OnEnter", function(self)
        SetBorderColor(self, BORDER_HOVER_COLOR)
        OnButtonEnter(self)
    end)
    button:SetScript("OnLeave", function(self)
        SetBorderColor(self, BORDER_COLOR)
        SetPressed(self, false)
        GameTooltip_Hide()
    end)
    button:SetScript("OnMouseDown", function(self)
        SetPressed(self, true)
    end)
    button:SetScript("OnMouseUp", function(self)
        SetPressed(self, false)
    end)
    button:SetScript("PostClick", OnButtonPostClick)

    buttons[index] = button
    return button
end

local lastMissing = nil

-- Section labels on the alert frame, one per category, reused between refreshes.
local function GetHeaderLabel(index)
    local label = headerLabels[index]
    if not label then
        label = anchor:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        label:SetTextColor(1, 0.8, 0.35) -- gold, to match the border indication
        headerLabels[index] = label
    end
    return label
end

-- Missing-buff indications, shown while an item's icon is on screen.
local EFFECTS = {
    { key = "none",        name = "None" },
    { key = "border",      name = "Gold border" },
    { key = "borderpulse", name = "Pulsing border" },
    { key = "glow",        name = "Soft glow" },
    { key = "pulse",       name = "Heartbeat glow" },
}
local SIZES = { 20, 24, 28, 32, 36, 40, 48 }

-- The supported size nearest to a raw slider value.
local function NearestSize(value)
    local best = SIZES[1]
    for _, candidate in ipairs(SIZES) do
        if math.abs(candidate - value) < math.abs(best - value) then
            best = candidate
        end
    end
    return best
end

local function EffectName(key)
    for _, effect in ipairs(EFFECTS) do
        if effect.key == key then
            return effect.name
        end
    end
    return key
end

-- Turns every indication off, so switching effects leaves nothing behind.
local function StopEffect(button)
    if button.Pulse then
        button.Pulse:SetAlpha(0)
    end
    if button.PulseGroup then
        button.PulseGroup:Stop()
    end
    for _, strip in ipairs(button.BorderStrips or {}) do
        strip:SetAlpha(0)
        if strip.EffectGroup then
            strip.EffectGroup:Stop()
        end
    end
end

-- Applies db.indication to one icon. Runs on every refresh, so switching the
-- effect or the size updates the icons the next time anything refreshes.
local function ApplyEffect(button)
    StopEffect(button)
    local indication = db.indication or "border"
    if indication == "border" then
        for _, strip in ipairs(button.BorderStrips or {}) do
            strip:SetAlpha(0.9)
        end
    elseif indication == "borderpulse" then
        for _, strip in ipairs(button.BorderStrips or {}) do
            strip.EffectGroup:Play()
        end
    elseif indication == "glow" then
        button.Pulse:SetAlpha(0.3)
    elseif indication == "pulse" then
        if button.PulseGroup then
            button.PulseGroup:Play()
        end
    end
end

local function RefreshUnsafe()
    -- Secure buttons cannot change in combat. Try again when combat ends.
    if InCombatLockdown() then
        pendingRefresh = true
        return
    end
    pendingRefresh = false

    local size = db.iconSize or ICON_SIZE
    local previousLayout = Anim.CaptureLayoutState()
    local wasInitial = lastMissing == nil
    local wasVisible = anchor:IsShown() and not editModeActive
        and not db.hidden and not restingHidden()
    -- Snapshot already read any in-flight positions; drop the old slide before
    -- the loops below rewrite every icon in place.
    Anim.CancelLayoutAnimation(false)
    local missing = FindMissingItems()

    -- Sections sit side by side: one column per category, header above its icons.
    -- Entries arrive sorted by category then name, so each column is one run.
    local groups = {}
    local lastCategory = nil
    for _, entry in ipairs(missing) do
        if entry.category ~= lastCategory then
            lastCategory = entry.category
            table.insert(groups, { category = entry.category, entries = {} })
        end
        table.insert(groups[#groups].entries, entry)
    end

    local x = 0
    local width = 0
    local labelIndex = 0
    local buttonIndex = 0
    for _, group in ipairs(groups) do
        labelIndex = labelIndex + 1
        local label = GetHeaderLabel(labelIndex)
        label:SetText((categoryName[group.category] or group.category)
            .. " (" .. #group.entries .. ")")
        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, 0)
        label.category = group.category
        label.layoutX = x
        if label.SetAlpha then
            label:SetAlpha(1)
        end
        label:SetShown(not editModeActive)
        -- The column is as wide as its label or its icon row, whichever is wider.
        local columnWidth = label:GetStringWidth()
        local iconX = x
        for _, entry in ipairs(group.entries) do
            buttonIndex = buttonIndex + 1
            local button = GetButton(buttonIndex)
            button.itemID = entry.id
            if IsWeaponItem(entry.id) and entry.weaponSlot then
                -- Use the stone, then apply it to the matching weapon slot.
                button:SetAttribute("type1", "macro")
                button:SetAttribute("macrotext1", "/use item:" .. entry.id .. "\n/use " .. entry.weaponSlot)
            else
                button:SetAttribute("type1", "item")
                button:SetAttribute("item", "item:" .. entry.id)
            end
            local iconTexture = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(entry.id)
                or select(5, GetItemInfoInstantCompat(entry.id))
            button.iconTexture = iconTexture
            button.Icon:SetTexture(iconTexture)
            local count = GetItemCountCompat(entry.id) or 0
            button.Count:SetText(count > 1 and count or "")
            button:SetSize(size, size)
            -- In Edit Mode the real icons stay hidden (mock-ups stand in) and
            -- stop eating input, so the whole frame drags freely.
            button:EnableMouse(not editModeActive)
            button:ClearAllPoints()
            button:SetPoint("TOPLEFT", anchor, "TOPLEFT", iconX, -LABEL_HEIGHT)
            button.layoutX = iconX
            button.layoutY = -LABEL_HEIGHT
            if button.SetAlpha then
                button:SetAlpha(1)
            end
            iconX = iconX + size + ICON_GAP
            -- iconX is absolute: measure the icon row from the section's own
            -- start, or every later section would grow by its offset.
            if iconX - x - ICON_GAP > columnWidth then
                columnWidth = iconX - x - ICON_GAP
            end
            ApplyEffect(button)
            button:SetShown(not editModeActive)
        end
        x = x + columnWidth + COLUMN_GAP
        if x - COLUMN_GAP > width then
            width = x - COLUMN_GAP
        end
    end

    for index = buttonIndex + 1, #buttons do
        buttons[index]:Hide()
        StopEffect(buttons[index])
    end
    for index = labelIndex + 1, #headerLabels do
        headerLabels[index]:Hide()
    end
    shownButtons, shownLabels = buttonIndex, labelIndex

    realWidth, realHeight = width, LABEL_HEIGHT + size + 6
    anchor:SetSize(realWidth, realHeight)
    lastMissingCount = #missing
    -- Show nothing when every buff is active, the row is hidden, or the row is
    -- resting away — except in Edit Mode, where the element stays visible,
    -- showing only the mock-ups.
    anchor:SetShown((#missing > 0 and not db.hidden and not restingHidden())
        or (editModeActive and not InCombatLockdown()))

    -- Sound the alert only when the set of missing items changed, so the 15-second
    -- ticker never re-dings while nothing changed. Dead players have bigger problems.
    local missingIDs = {}
    for index, entry in ipairs(missing) do
        missingIDs[index] = entry.id
    end
    local changed = lastMissing == nil or #lastMissing ~= #missingIDs
    if lastMissing and not changed then
        for index, itemID in ipairs(missingIDs) do
            if lastMissing[index] ~= itemID then
                changed = true
                break
            end
        end
    end
    lastMissing = missingIDs
    if changed and #missing > 0 and not UnitIsDeadOrGhost("player") then
        PlayAlert()
    end

    -- Legacy position formats are converted to CENTER offsets immediately,
    -- but the anchor migration to LEFT waits until the loading hold passes so
    -- bags and auras are settled. A transient wide row right after login used
    -- to bake a far-left edge into the saved LEFT offset.
    if db.position then
        local p = db.position
        local cx, cy = centerOffsetFromAnchor(p[1], p[3], p[4])
        db.point, db.x, db.y = "CENTER", cx, cy
        db.position = nil
        applyLayout()
    end
    if db.layoutVersion ~= LAYOUT_VERSION then
        local settled = type(GetTime) ~= "function" or GetTime() >= (alertHoldUntil or 0)
        if settled then
            if db.point == "LEFT" then
                -- 1.4.13 could save a left edge measured against an unstable
                -- row width. Recenter once, keeping the saved vertical spot.
                db.x, db.y = anchorOffsetFromCenter("LEFT", 0, db.y)
            else
                local leftX, leftY = anchorOffsetFromPoint("LEFT", db.point, db.x, db.y)
                db.point, db.x, db.y = "LEFT", leftX, leftY
            end
            db.layoutVersion = LAYOUT_VERSION
            applyLayout()
        end
    end
    Anim.StartLayoutAnimation(previousLayout, {
        initial = wasInitial,
        canAnimate = wasVisible and not editModeActive and not db.hidden
            and not restingHidden() and not combatActive(),
        newMissing = #missing,
    })
    updateDisplay()
    relayoutInEditMode()
end

local Refresh = Safe(RefreshUnsafe)

-- Many events fire together (bags, auras). Wait a moment and refresh once.
local function QueueRefresh()
    if refreshQueued then
        return
    end
    refreshQueued = true
    C_Timer.After(0.3, function()
        refreshQueued = false
        Refresh()
    end)
end

-- The row frame. Edit Mode treats it like one of Blizzard's movable elements:
-- dragging is always allowed while Edit Mode is open (even when the position
-- is locked, like Blizzard movers); outside it, db.locked blocks dragging.
local function CreateAnchor()
    anchor = CreateFrame("Frame", "ConsumeCheckFrame", UIParent)
    anchor:SetMovable(true)
    anchor:EnableMouse(true)
    anchor:RegisterForDrag("LeftButton")
    anchor:SetClampedToScreen(true)
    anchor:SetFrameStrata("MEDIUM")

    -- Edit Mode affordances in the default UI's own look: the blue highlight
    -- box every unselected element gets, the additive hover glow with the
    -- "Click to edit" hint, and the yellow box with the element's name once
    -- selected. Built from the same art the default elements use.
    -- The sample frames are child frames, so the selection and hover boxes
    -- need higher frame levels to tint the mock-up icons instead of sitting
    -- behind them.
    local overlayLevel = anchor:GetFrameLevel() + 10
    anchor.selection = buildSelectionBox(anchor)
    anchor.selection:SetPoint("TOPLEFT", anchor, "TOPLEFT", -EDIT_BORDER_PADDING, EDIT_BORDER_PADDING)
    anchor.selection:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", EDIT_BORDER_PADDING, -EDIT_BORDER_PADDING)
    anchor.selection:SetFrameLevel(overlayLevel)
    anchor.selection:ApplyKit("highlight")
    anchor.selection:Hide()

    -- Blizzard's MouseOverHighlight: the same nine-slice, ADD-blended at 0.4
    -- alpha, shown while the pointer is over the element in Edit Mode.
    anchor.hoverBox = buildSelectionBox(anchor)
    anchor.hoverBox:SetPoint("TOPLEFT", anchor, "TOPLEFT", -EDIT_BORDER_PADDING, EDIT_BORDER_PADDING)
    anchor.hoverBox:SetPoint("BOTTOMRIGHT", anchor, "BOTTOMRIGHT", EDIT_BORDER_PADDING, -EDIT_BORDER_PADDING)
    anchor.hoverBox:SetFrameLevel(overlayLevel + 1)
    anchor.hoverBox:ApplyKit("highlight")
    anchor.hoverBox:SetAlpha(0.4)
    for _, tex in pairs(anchor.hoverBox.pieces) do
        if tex.SetBlendMode then
            tex:SetBlendMode("ADD")
        end
    end
    anchor.hoverBox:Hide()

    createSampleContent()
    applyLayout()

    anchor:SetScript("OnDragStart", function(self)
        if combatActive() or not db then
            return
        end
        if db.locked and not editModeActive then
            return
        end
        local point, _, _, x, y = self:GetPoint()
        local centerX, centerY = self:GetCenter()
        self.dragOrigin = {
            point = point, x = tonumber(x) or 0, y = tonumber(y) or 0,
            centerX = centerX, centerY = centerY,
        }
        self.dragging = true
        self.wasDragged = nil
        self:StartMoving()
        updateSnapPreview()
    end)

    anchor:SetScript("OnDragStop", function(self)
        self.dragging = false
        hideSnapPreview()
        self:StopMovingOrSizing()
        if combatActive() or not db then
            return
        end
        local wasDragged = movedSinceDragStart(self)
        -- Persist the raw anchor first, so the drag is never lost even if
        -- snapping is skipped.
        local point, _, _, x, y = self:GetPoint()
        local chosen = validPoint(db.point) and db.point or "LEFT"
        db.point = chosen
        db.x, db.y = anchorOffsetFromPoint(chosen, point, x, y)
        if editModeActive then
            snapToGrid()
        end
        self.dragOrigin = nil
        if wasDragged then
            self.wasDragged = true
        end
        UpdateOptions()
    end)

    -- While dragging, the guide lines track the pointer in real time.
    anchor:SetScript("OnUpdate", function(self)
        if self.dragging and editModeActive then
            updateSnapPreview()
        end
    end)

    anchor:SetScript("OnMouseUp", function(self, button)
        if button ~= "LeftButton" then
            AddCursorItem()
            return
        end
        -- A drag release, not a click: never opens the settings window.
        if self.wasDragged or movedSinceDragStart(self) then
            self.wasDragged = nil
            return
        end
        -- Edit Mode may have opened before our hooks existed: re-check.
        if not editModeActive and editModeIsOpen() then
            syncEditMode()
        end
        openEditPanel()
    end)

    anchor:SetScript("OnReceiveDrag", AddCursorItem)

    -- Hover states, exactly like the default elements: the glow plus the
    -- click-to-edit hint while unselected, the name tooltip at the cursor.
    anchor:SetScript("OnEnter", function(self)
        if not (editModeActive and not combatActive()) then
            return
        end
        self.hovering = true
        showHoverTooltip()
        updateDisplay()
    end)
    anchor:SetScript("OnLeave", function(self)
        if not self.hovering then
            return -- never hovered in Edit Mode; leave item tooltips alone
        end
        self.hovering = nil
        hideHoverTooltip()
        updateDisplay()
    end)

    anchor.Refresh = Refresh
    anchor:Hide()
end

-- The general options window: one checkbox per buff item, plus the sound,
-- display and position controls. In Edit Mode it doubles as the element's
-- settings window, so it is styled like an element panel and shown only while
-- the element is selected.

local OPTIONS_ROW_HEIGHT = 24
local OPTIONS_MIN_WIDTH = 300
local optionsFrame
local itemRows = {}
local headerRows = {}
local editWidgets = {}
local PANEL_DEFAULTS = { x = 0, y = -170, scale = 1, locked = false }

-- Tracked items in the bags plus all added and hidden items, grouped by category.
local function CollectOptionItems()
    local seen, items = {}, {}
    local function addItem(itemID)
        if not seen[itemID] and GetTrackInfo(itemID) then
            seen[itemID] = true
            table.insert(items, { id = itemID, category = GetItemCategory(itemID) or "added" })
        end
    end
    for bag = 0, BAG_SCAN_MAX do
        for slot = 1, GetBagSlotCount(bag) do
            local itemID = GetSlotItemID(bag, slot)
            if itemID then
                addItem(itemID)
            end
        end
    end
    for _, list in ipairs({ db.custom, db.ignored }) do
        for itemID in pairs(list) do
            addItem(itemID)
        end
    end

    local names = {}
    for _, entry in ipairs(items) do
        names[entry.id] = GetItemInfoCompat(entry.id) or ("Item " .. entry.id)
    end
    table.sort(items, function(a, b)
        local orderA = categoryOrder[a.category] or #CATEGORIES + 1
        local orderB = categoryOrder[b.category] or #CATEGORIES + 1
        if orderA ~= orderB then
            return orderA < orderB
        end
        if names[a.id] ~= names[b.id] then
            return names[a.id] < names[b.id]
        end
        return a.id < b.id
    end)
    return items, names
end

local function GetItemRow(index)
    local row = itemRows[index]
    if row then
        return row
    end

    row = CreateFrame("CheckButton", nil, optionsFrame.Content, "UICheckButtonTemplate")
    row:SetSize(OPTIONS_ROW_HEIGHT, OPTIONS_ROW_HEIGHT)
    row:SetPoint("TOPLEFT", 0, -(index - 1) * OPTIONS_ROW_HEIGHT)

    row.Icon = row:CreateTexture(nil, "ARTWORK")
    row.Icon:SetSize(OPTIONS_ROW_HEIGHT - 4, OPTIONS_ROW_HEIGHT - 4)
    row.Icon:SetPoint("LEFT", row, "RIGHT", 4, 0)

    row.Label = row:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    row.Label:SetPoint("LEFT", row.Icon, "RIGHT", 6, 0)

    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row:SetScript("OnClick", function(self, mouseButton)
        if mouseButton == "RightButton" then
            -- Right-click removes an item you added. The right-click also toggled the box, so undo that.
            self:SetChecked(not self:GetChecked())
            if db.custom[self.itemID] then
                db.custom[self.itemID] = nil
                db.ignored[self.itemID] = nil
                print(CHAT_PREFIX .. "removed " .. (GetItemInfoCompat(self.itemID) or ("item " .. self.itemID)) .. " from the list.")
                UpdateOptions()
            end
        else
            db.ignored[self.itemID] = (not self:GetChecked()) or nil
        end
        Refresh()
    end)

    itemRows[index] = row
    return row
end

-- Category section labels, sitting between the item rows on the same 24px grid.
-- The label anchors to one corner and sizes itself to its text: dual anchors on
-- this 1px-wide frame would collapse the text region and render nothing.
local function GetHeaderRow(index)
    local header = headerRows[index]
    if header then
        return header
    end

    header = CreateFrame("Frame", nil, optionsFrame.Content)
    header:SetSize(1, OPTIONS_ROW_HEIGHT)
    header:SetPoint("TOPLEFT", 0, -(index - 1) * OPTIONS_ROW_HEIGHT)
    header.Label = header:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    header.Label:SetPoint("TOPLEFT", 2, -7)

    headerRows[index] = header
    return header
end

-- Creates one of the two position sliders. Dragging a slider moves the frame
-- by exact pixels; the labels show the stored LEFT offset and vertical center.
local function CreatePositionSlider(name, key)
    local slider = CreateFrame("Slider", "ConsumeCheck" .. name .. "Slider", optionsFrame, "OptionsSliderTemplate")
    slider:SetSize(124, 17)
    slider:SetValueStep(1)
    if slider.Low then
        slider.Low:Hide()
    end
    if slider.High then
        slider.High:Hide()
    end
    slider.Label = slider:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    slider.Label:SetPoint("BOTTOM", slider, "TOP", 0, 2)
    slider.Label:SetText(name)
    slider:SetScript("OnValueChanged", function(self, value)
        local this = math.floor((value or 0) + 0.5)
        self.Label:SetText(name .. ": " .. this)
        if self.skip then
            return -- the label sync below, not a user drag
        end
        if InCombatLockdown() or not (anchor and anchor:IsShown()) then
            return
        end
        if key == "x" then
            db.x = this
        else
            db.y = this
        end
        applyLayout()
    end)
    return slider
end

-- Syncs the X and Y sliders with the stored position (after dragging, Edit
-- Mode snapping, or /ccheck move). Disabled while the frame is hidden.
local function UpdateSliders()
    if not (optionsFrame and optionsFrame:IsShown()) then
        return
    end
    local shown = anchor:IsShown()
    optionsFrame.XSlider:SetEnabled(shown)
    optionsFrame.YSlider:SetEnabled(shown)
    if not shown then
        optionsFrame.XSlider.Label:SetText("X (frame hidden)")
        return
    end
    local screenW = math.floor(UIParent:GetWidth() or 1280)
    local screenH = math.floor(UIParent:GetHeight() or 720)
    local point = validPoint(db.point) and db.point or "LEFT"
    local minX, maxX
    if point:find("LEFT") then
        minX, maxX = 0, screenW
    elseif point:find("RIGHT") then
        minX, maxX = -screenW, 0
    else
        minX, maxX = -math.floor(screenW / 2), math.floor(screenW / 2)
    end
    local minY, maxY
    if point:find("TOP") then
        minY, maxY = -screenH, 0
    elseif point:find("BOTTOM") then
        minY, maxY = 0, screenH
    else
        minY, maxY = -math.floor(screenH / 2), math.floor(screenH / 2)
    end
    optionsFrame.XSlider:SetMinMaxValues(minX, maxX)
    optionsFrame.YSlider:SetMinMaxValues(minY, maxY)
    optionsFrame.XSlider.skip = true
    optionsFrame.XSlider:SetValue(math.max(minX, math.min(maxX, db.x)))
    optionsFrame.XSlider.skip = nil
    optionsFrame.YSlider.skip = true
    optionsFrame.YSlider:SetValue(math.max(minY, math.min(maxY, db.y)))
    optionsFrame.YSlider.skip = nil
    optionsFrame.XSlider.Label:SetText(("X: %d"):format(math.floor(db.x + 0.5)))
    optionsFrame.YSlider.Label:SetText(("Y: %d"):format(math.floor(db.y + 0.5)))
end

function UpdateOptions()
    if not (optionsFrame and optionsFrame:IsShown()) then
        return
    end

    local items, names = CollectOptionItems()

    -- Count per category for the section labels, then render: a header whenever
    -- the category changes, one item row after it, all on the same 24px grid.
    local categoryCount = {}
    for _, entry in ipairs(items) do
        categoryCount[entry.category] = (categoryCount[entry.category] or 0) + 1
    end

    local displayIndex = 0
    local lastCategory = nil
    -- Each section measures its header and item rows; the widest section sets
    -- the window width, so long item names are never cut off.
    local widestSection = 0
    for _, entry in ipairs(items) do
        if entry.category ~= lastCategory then
            lastCategory = entry.category
            displayIndex = displayIndex + 1
            local header = GetHeaderRow(displayIndex)
            header.Label:SetText((categoryName[entry.category] or entry.category)
                .. " (" .. (categoryCount[entry.category] or 0) .. ")")
            header:Show()
            widestSection = math.max(widestSection, 2 + header.Label:GetStringWidth())
        end
        displayIndex = displayIndex + 1
        local row = GetItemRow(displayIndex)
        row.itemID = entry.id
        row:SetChecked(not db.ignored[entry.id])
        row.Icon:SetTexture(select(5, GetItemInfoInstantCompat(entry.id)))
        row.Label:SetText(db.custom[entry.id] and (names[entry.id] .. " |cff808080(added, right-click to remove)|r") or names[entry.id])
        row:Show()
        -- Checkbox + gap + icon + gap + label, the row's full extent.
        local rowWidth = OPTIONS_ROW_HEIGHT + 4 + (OPTIONS_ROW_HEIGHT - 4) + 6
            + row.Label:GetStringWidth()
        widestSection = math.max(widestSection, rowWidth)
    end

    -- Rows below the rendered list could belong to either pool.
    for index = displayIndex + 1, math.max(#itemRows, #headerRows) do
        if itemRows[index] then
            itemRows[index]:Hide()
        end
        if headerRows[index] then
            headerRows[index]:Hide()
        end
    end

    optionsFrame.Empty:SetShown(#items == 0)
    -- Dynamic width: the widest section plus the 14px content padding on each
    -- side, never narrower than the controls need, never wider than the screen.
    local width = math.max(OPTIONS_MIN_WIDTH, widestSection + 28)
    optionsFrame:SetWidth(math.min(width, (UIParent:GetWidth() or 1280) - 40))
    optionsFrame.AlertToggle:SetChecked(db.alertSound)
    optionsFrame.AnimCheck:SetChecked(db.animations ~= false)
    optionsFrame.SoundButton:SetText("Sound: " .. AlertSoundName(db.alertKey))
    optionsFrame.EffectButton:SetText("Effect: " .. EffectName(db.indication))
    -- Keep the size slider synced; its label updates via OnValueChanged.
    optionsFrame.SizeSlider.skip = true
    optionsFrame.SizeSlider:SetValue(db.iconSize or ICON_SIZE)
    optionsFrame.SizeSlider.skip = nil
    optionsFrame.ChannelButton:SetText("Channel: " .. db.soundChannel)
    UpdateSliders()
    if updateAnchorButtons then
        updateAnchorButtons()
    end
    optionsFrame:SetHeight(math.max(displayIndex, 1) * OPTIONS_ROW_HEIGHT + 294)
end

-- Add the item on the cursor to the tracked list.
function AddCursorItem()
    local kind, itemID = GetCursorInfo()
    if kind ~= "item" or not itemID then
        return
    end
    ClearCursor()
    db.custom[itemID] = true
    db.ignored[itemID] = nil
    local name = GetItemInfoCompat(itemID) or ("item " .. itemID)
    if IsWeaponItem(itemID) or GetItemSpellCompat(itemID) then
        print(CHAT_PREFIX .. "added " .. name .. ".")
    else
        print(CHAT_PREFIX .. "added " .. name .. ", but it has no use effect, so it can never show.")
    end
    Refresh()
    UpdateOptions()
end

local function CreateOptions()
    -- Styled like the element panels (dark, tooltip-style border) rather than
    -- a plain UIPanel: this window is the element's settings window in Edit
    -- Mode, and there is no second window to stay consistent with.
    optionsFrame = CreateFrame("Frame", "ConsumeCheckOptions", UIParent,
        BackdropTemplateMixin and "BackdropTemplate" or nil)
    optionsFrame:SetSize(OPTIONS_MIN_WIDTH, 292)
    optionsFrame:SetFrameStrata("DIALOG")
    optionsFrame:SetClampedToScreen(true)
    optionsFrame:SetMovable(true)
    optionsFrame:EnableMouse(true)
    optionsFrame:RegisterForDrag("LeftButton")
    optionsFrame:SetScript("OnDragStart", function(self)
        if not combatActive() then
            self:StartMoving()
        end
    end)
    optionsFrame:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local point, _, _, x, y = self:GetPoint()
        db.panelPoint = validPoint(point) and point or "CENTER"
        db.panelX = tonumber(x) or 0
        db.panelY = tonumber(y) or 0
    end)
    optionsFrame:SetScript("OnShow", UpdateOptions)
    tinsert(UISpecialFrames, "ConsumeCheckOptions") -- Escape closes it.

    if BackdropTemplateMixin and optionsFrame.SetBackdrop then
        optionsFrame:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 10,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        optionsFrame:SetBackdropColor(0, 0, 0, 0.85)
    else
        -- No BackdropTemplate on this client: a flat background and a 1px edge.
        local background = optionsFrame:CreateTexture(nil, "BACKGROUND")
        background:SetAllPoints()
        setFlatColor(background, 0, 0, 0, 0.85)
        local function edgeStrip(cornerA, cornerB, width, height)
            local strip = optionsFrame:CreateTexture(nil, "BACKGROUND")
            setFlatColor(strip, 0.5, 0.5, 0.6, 1)
            strip:SetPoint(cornerA, optionsFrame, cornerA, 0, 0)
            strip:SetPoint(cornerB, optionsFrame, cornerB, 0, 0)
            if width then
                strip:SetWidth(width)
            end
            if height then
                strip:SetHeight(height)
            end
        end
        edgeStrip("TOPLEFT", "TOPRIGHT", nil, 1)
        edgeStrip("BOTTOMLEFT", "BOTTOMRIGHT", nil, 1)
        edgeStrip("TOPLEFT", "BOTTOMLEFT", 1, nil)
        edgeStrip("TOPRIGHT", "BOTTOMRIGHT", 1, nil)
    end

    optionsFrame.Title = optionsFrame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    optionsFrame.Title:SetPoint("TOPLEFT", 14, -10)
    optionsFrame.Title:SetText("Consume Check")

    -- Dropping an item anywhere on the window adds it to the list.
    optionsFrame.DropHint = optionsFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    optionsFrame.DropHint:SetPoint("TOPRIGHT", -40, -10)
    optionsFrame.DropHint:SetText("Drop items here to add")

    optionsFrame.Hint = optionsFrame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    optionsFrame.Hint:SetPoint("TOPLEFT", 14, -30)
    optionsFrame.Hint:SetText("Drag the element; it snaps to the grid.")

    optionsFrame.CloseButton = CreateFrame("Button", "ConsumeCheckEditPanelClose", optionsFrame, "UIPanelCloseButton")
    optionsFrame.CloseButton:SetPoint("TOPRIGHT", -6, -6)
    optionsFrame.CloseButton:SetScript("OnClick", function()
        deselectElement()
    end)

    optionsFrame.Content = CreateFrame("Frame", nil, optionsFrame)
    optionsFrame.Content:SetPoint("TOPLEFT", 14, -44)
    optionsFrame.Content:SetPoint("BOTTOMRIGHT", -14, 242)

    optionsFrame.Empty = optionsFrame.Content:CreateFontString(nil, "OVERLAY", "GameFontDisable")
    optionsFrame.Empty:SetPoint("TOPLEFT", 4, -4)
    optionsFrame.Empty:SetText("No tracked items in your bags.")

    optionsFrame:SetScript("OnReceiveDrag", AddCursorItem)
    optionsFrame:SetScript("OnMouseUp", AddCursorItem)

    -- Alert settings, in the style of BuffTap's alert options. The sound
    -- controls live here so everything is configured from this one window.
    optionsFrame.AlertToggle = CreateFrame("CheckButton", nil, optionsFrame, "UICheckButtonTemplate")
    optionsFrame.AlertToggle:SetPoint("BOTTOMLEFT", 6, 184)
    local alertLabel = optionsFrame.AlertToggle:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    alertLabel:SetPoint("LEFT", optionsFrame.AlertToggle, "RIGHT", 2, 0)
    alertLabel:SetText("Alert sound")
    optionsFrame.AlertToggle:SetScript("OnClick", function(self)
        db.alertSound = self:GetChecked()
        print(CHAT_PREFIX .. (db.alertSound and "alert sounds on." or "alert sounds off."))
        if db.alertSound then
            PreviewAlert()
        end
    end)

    -- Left-click cycles through the sounds and previews each new choice.
    optionsFrame.SoundButton = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
    optionsFrame.SoundButton:SetSize(128, 22)
    optionsFrame.SoundButton:SetPoint("BOTTOMRIGHT", -10, 184)
    optionsFrame.SoundButton:SetNormalFontObject("GameFontHighlightSmall")
    optionsFrame.SoundButton:SetScript("OnClick", function()
        local index = 1
        for position, sound in ipairs(ALERT_SOUNDS) do
            if sound.key == db.alertKey then
                index = position
                break
            end
        end
        for _ = 1, #ALERT_SOUNDS do
            index = index % #ALERT_SOUNDS + 1
            if ResolveSoundID(ALERT_SOUNDS[index]) then
                db.alertKey = ALERT_SOUNDS[index].key
                PreviewAlert()
                UpdateOptions()
                return
            end
        end
    end)

    -- The indication on each missing-buff icon, cycled with left-clicks.
    optionsFrame.EffectButton = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
    optionsFrame.EffectButton:SetSize(128, 22)
    optionsFrame.EffectButton:SetPoint("BOTTOMLEFT", 6, 156)
    optionsFrame.EffectButton:SetNormalFontObject("GameFontHighlightSmall")
    optionsFrame.EffectButton:SetScript("OnClick", function()
        local index = 1
        for position, effect in ipairs(EFFECTS) do
            if effect.key == (db.indication or "border") then
                index = position
                break
            end
        end
        db.indication = EFFECTS[index % #EFFECTS + 1].key
        Refresh()
        UpdateOptions()
    end)

    -- Icon size as a slider; raw values snap to the supported sizes.
    local sizeName = "ConsumeCheckSizeSlider"
    optionsFrame.SizeSlider = CreateFrame("Slider", sizeName, optionsFrame, "OptionsSliderTemplate")
    optionsFrame.SizeSlider:SetSize(124, 17)
    optionsFrame.SizeSlider:SetPoint("BOTTOMRIGHT", -8, 94)
    local sizeLow, sizeHigh = _G[sizeName .. "Low"], _G[sizeName .. "High"]
    if sizeLow then
        sizeLow:Hide()
    end
    if sizeHigh then
        sizeHigh:Hide()
    end
    optionsFrame.SizeSlider:SetMinMaxValues(SIZES[1], SIZES[#SIZES])
    optionsFrame.SizeSlider:SetValueStep(1)
    optionsFrame.SizeSlider.Label = optionsFrame.SizeSlider:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    optionsFrame.SizeSlider.Label:SetPoint("BOTTOM", optionsFrame.SizeSlider, "TOP", 0, 2)
    optionsFrame.SizeSlider:SetScript("OnValueChanged", function(self, value)
        local size = NearestSize(tonumber(value) or db.iconSize or ICON_SIZE)
        self.Label:SetText(("Size: %d"):format(size))
        if self.skip then
            return -- a load() sync, not a user drag
        end
        db.iconSize = size
        Refresh()
    end)
    function optionsFrame.SizeSlider:load()
        self.skip = true
        self:SetValue(db.iconSize or ICON_SIZE)
        self.skip = nil
    end

    optionsFrame.ChannelButton = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
    optionsFrame.ChannelButton:SetSize(128, 22)
    optionsFrame.ChannelButton:SetPoint("BOTTOMLEFT", 6, 212)
    optionsFrame.ChannelButton:SetNormalFontObject("GameFontHighlightSmall")
    optionsFrame.ChannelButton:SetScript("OnClick", function()
        db.soundChannel = db.soundChannel == "Master" and "SFX" or "Master"
        PreviewAlert()
        UpdateOptions()
    end)

    -- A one-click preview of the alert sound.
    optionsFrame.TestButton = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
    optionsFrame.TestButton:SetSize(128, 22)
    optionsFrame.TestButton:SetPoint("BOTTOMRIGHT", -10, 212)
    optionsFrame.TestButton:SetNormalFontObject("GameFontHighlightSmall")
    optionsFrame.TestButton:SetText("Test sound")
    optionsFrame.TestButton:SetScript("OnClick", function()
        PreviewAlert()
    end)

    -- Scale slider. The template's *Low/*High/*Text globals exist only on
    -- named sliders; guard every lookup.
    local scaleName = "ConsumeCheckEditScaleSlider"
    optionsFrame.ScaleSlider = CreateFrame("Slider", scaleName, optionsFrame, "OptionsSliderTemplate")
    optionsFrame.ScaleSlider:SetSize(150, 17)
    optionsFrame.ScaleSlider:SetPoint("BOTTOMLEFT", 8, 94)
    local low, high = _G[scaleName .. "Low"], _G[scaleName .. "High"]
    if low then
        low:Hide()
    end
    if high then
        high:Hide()
    end
    optionsFrame.ScaleSlider:SetMinMaxValues(0.5, 2)
    optionsFrame.ScaleSlider:SetValueStep(0.05)
    optionsFrame.ScaleSlider.Label = optionsFrame.ScaleSlider:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    optionsFrame.ScaleSlider.Label:SetPoint("BOTTOM", optionsFrame.ScaleSlider, "TOP", 0, 2)
    optionsFrame.ScaleSlider:SetScript("OnValueChanged", function(self, value)
        value = math.max(0.5, math.min(2, tonumber(value) or db.scale))
        -- The label tracks every change, user drag or load() sync alike.
        self.Label:SetText(("Scale: %.2f"):format(value))
        if self.skip then
            return -- a load() sync, not a user drag
        end
        db.scale = value
        applyLayout()
        updateDisplay()
        relayoutInEditMode()
    end)
    function optionsFrame.ScaleSlider:load()
        self.skip = true
        self:SetValue(db.scale)
        self.skip = nil
        self.Label:SetText(("Scale: %.2f"):format(db.scale))
    end

    -- Locking blocks dragging outside Edit Mode only; in Edit Mode the
    -- element always drags, like Blizzard's own movers.
    optionsFrame.LockCheck = CreateFrame("CheckButton", "ConsumeCheckEditLock", optionsFrame, "UICheckButtonTemplate")
    optionsFrame.LockCheck:SetPoint("BOTTOMLEFT", 6, 68)
    local lockLabel = optionsFrame.LockCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    lockLabel:SetPoint("LEFT", optionsFrame.LockCheck, "RIGHT", 2, 0)
    lockLabel:SetText("Lock position")
    optionsFrame.LockCheck:SetScript("OnClick", function(self)
        db.locked = self:GetChecked() == true
    end)
    function optionsFrame.LockCheck:load()
        self:SetChecked(db.locked)
    end

    -- Rest-zone hiding: the row vanishes in inns and major cities. Edit Mode
    -- ignores it, so the element can still be seen and placed there.
    optionsFrame.RestCheck = CreateFrame("CheckButton", "ConsumeCheckEditRest", optionsFrame, "UICheckButtonTemplate")
    optionsFrame.RestCheck:SetPoint("BOTTOMLEFT", 150, 68)
    local restLabel = optionsFrame.RestCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    restLabel:SetPoint("LEFT", optionsFrame.RestCheck, "RIGHT", 2, 0)
    restLabel:SetText("Hide in rest zones")
    optionsFrame.RestCheck:SetScript("OnClick", function(self)
        db.hideInRest = self:GetChecked() == true
        Refresh()
    end)
    function optionsFrame.RestCheck:load()
        self:SetChecked(db.hideInRest)
    end

    optionsFrame.ResetButton = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
    optionsFrame.ResetButton:SetSize(90, 22)
    optionsFrame.ResetButton:SetPoint("BOTTOMRIGHT", -8, 156)
    optionsFrame.ResetButton:SetNormalFontObject("GameFontHighlightSmall")
    optionsFrame.ResetButton:SetText("Reset")
    optionsFrame.ResetButton:SetScript("OnClick", function()
        db.scale = PANEL_DEFAULTS.scale
        db.locked = PANEL_DEFAULTS.locked
        db.point = validPoint(db.point) and db.point or "LEFT"
        db.x, db.y = defaultAnchorOffsets()
        applyLayout()
        updateDisplay()
        refreshEditWidgets()
        UpdateOptions()
        relayoutInEditMode()
    end)

    -- Use/removal effects, on by default.
    optionsFrame.AnimCheck = CreateFrame("CheckButton", "ConsumeCheckEditAnim", optionsFrame, "UICheckButtonTemplate")
    optionsFrame.AnimCheck:SetPoint("BOTTOMLEFT", 6, 130)
    local animLabel = optionsFrame.AnimCheck:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    animLabel:SetPoint("LEFT", optionsFrame.AnimCheck, "RIGHT", 2, 0)
    animLabel:SetText("Animations")
    optionsFrame.AnimCheck:SetScript("OnClick", function(self)
        db.animations = self:GetChecked() == true
        if not db.animations then
            if combatActive() then
                Anim.OnCombatStart()
            else
                Anim.StopAll(true)
                updateDisplay()
            end
        end
    end)
    function optionsFrame.AnimCheck:load()
        self:SetChecked(db.animations ~= false)
    end

    -- Position by pixels: one slider per axis, synced with dragging.
    optionsFrame.XSlider = CreatePositionSlider("X", "x")
    optionsFrame.XSlider:SetPoint("BOTTOMLEFT", 8, 8)
    optionsFrame.YSlider = CreatePositionSlider("Y", "y")
    optionsFrame.YSlider:SetPoint("BOTTOMRIGHT", -8, 8)

    -- Anchor chooser: Left grows right, Center grows both ways, Right grows left.
    optionsFrame.AnchorLabel = optionsFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    optionsFrame.AnchorLabel:SetPoint("BOTTOMLEFT", optionsFrame, "BOTTOMLEFT", 8, 45)
    optionsFrame.AnchorLabel:SetText("Anchor")
    optionsFrame.AnchorButtons = {}
    for index, info in ipairs({ { "LEFT", "Left" }, { "CENTER", "Center" }, { "RIGHT", "Right" } }) do
        local button = CreateFrame("Button", nil, optionsFrame, "UIPanelButtonTemplate")
        button:SetSize(44, 20)
        button:SetPoint("BOTTOMLEFT", optionsFrame, "BOTTOMLEFT", 60 + (index - 1) * 48, 40)
        button:SetNormalFontObject("GameFontHighlightSmall")
        button:SetText(info[2])
        button.point = info[1]
        button:SetScript("OnClick", function()
            setAnchorPoint(info[1])
        end)
        optionsFrame.AnchorButtons[index] = button
    end
    updateAnchorButtons = function()
        if not (optionsFrame and optionsFrame.AnchorButtons) then
            return
        end
        local current = validPoint(db and db.point) and db.point or "LEFT"
        for _, button in ipairs(optionsFrame.AnchorButtons) do
            local active = button.point == current
            if button.SetEnabled then
                button:SetEnabled(not active)
            elseif active then
                button:Disable()
            else
                button:Enable()
            end
        end
    end

    editWidgets = { optionsFrame.ScaleSlider, optionsFrame.SizeSlider, optionsFrame.LockCheck, optionsFrame.RestCheck, optionsFrame.AnimCheck }
    optionsFrame:Hide()
end

-- ── Edit Mode: selection and the element settings window ────────────────
-- The general options window is visible if and only if elementSelected is
-- true, and selection only happens inside Edit Mode: entering Edit Mode,
-- selecting a different element, leaving Edit Mode and entering combat all
-- close it.

local editHooksInstalled = false
local editSecureHooksInstalled = false
local editSelectionHooksInstalled = false

-- The config window opens with the element's selection and closes with it.
local function hideConfigWindows()
    if optionsFrame then
        optionsFrame:Hide()
    end
end

-- Re-anchors the window where it was last dragged to.
positionEditPanel = function()
    if not optionsFrame then
        return
    end
    optionsFrame:ClearAllPoints()
    optionsFrame:SetPoint(db.panelPoint, UIParent, db.panelPoint, db.panelX, db.panelY)
end

-- Every widget gets a load() that re-reads from db; called on window open,
-- after any slash command that changes db, and after reset.
refreshEditWidgets = function()
    if not optionsFrame then
        return
    end
    for _, widget in ipairs(editWidgets) do
        if type(widget.load) == "function" then
            widget:load()
        end
    end
end

-- A click (not a drag) on the element while Edit Mode is open. Outside Edit
-- Mode there is no settings window at all, like Blizzard's element panels.
openEditPanel = function()
    if combatActive() or not db or not editModeActive then
        return
    end
    elementSelected = true
    -- Selecting hides the hover tooltip, like the default elements.
    hideHoverTooltip()
    if not optionsFrame then
        CreateOptions()
    end
    positionEditPanel()
    refreshEditWidgets()
    optionsFrame:Show() -- OnShow refreshes the items list
    if type(optionsFrame.Raise) == "function" then
        optionsFrame:Raise()
    end
    updateDisplay()
end

deselectElement = function()
    if not elementSelected then
        return -- no-op if already deselected
    end
    elementSelected = false
    hideConfigWindows()
    hideHoverTooltip()
    updateDisplay()
end

setEditMode = function(active)
    -- Refuse to enter while in combat or before the database is loaded.
    if not db or combatActive() then
        active = false
    end
    if active == editModeActive then
        -- No state change: still enforce "config windows hidden while nothing
        -- is selected".
        if not elementSelected then
            hideConfigWindows()
        end
        return
    end
    editModeActive = active
    -- Nothing is selected until the element is clicked, on either transition.
    elementSelected = false
    hideConfigWindows()
    if active then
        Anim.StopForEditMode()
        snapToGrid()
        updateDisplay()
    else
        hideSnapPreview()
        updateDisplay()
    end
end

-- Installs the Edit Mode hooks once, lazily and idempotently, then polls the
-- real state so Edit Mode being open before our hooks existed is caught.
syncEditMode = function()
    local manager = _G.EditModeManagerFrame
    if type(manager) == "table" then
        if not editHooksInstalled then
            editHooksInstalled = true
            -- The manager's OnShow/OnHide is the primary signal.
            pcall(manager.HookScript, manager, "OnShow", function() setEditMode(true) end)
            pcall(manager.HookScript, manager, "OnHide", function() setEditMode(false) end)
        end
        if not editSecureHooksInstalled then
            editSecureHooksInstalled = true
            -- Belt and braces: some flows never fire OnShow/OnHide.
            if type(manager.EnterEditMode) == "function" then
                pcall(hooksecurefunc, manager, "EnterEditMode", function() setEditMode(true) end)
            end
            if type(manager.ExitEditMode) == "function" then
                pcall(hooksecurefunc, manager, "ExitEditMode", function() setEditMode(false) end)
            end
        end
        if not editSelectionHooksInstalled then
            editSelectionHooksInstalled = true
            -- Their elements selecting deselects ours, like theirs.
            if type(manager.SelectSystem) == "function" then
                pcall(hooksecurefunc, manager, "SelectSystem", function(_, systemFrame)
                    if systemFrame ~= anchor then
                        deselectElement()
                    end
                end)
            end
            if type(manager.ClearSelectedSystem) == "function" then
                pcall(hooksecurefunc, manager, "ClearSelectedSystem", function()
                    deselectElement()
                end)
            end
        end
    end
    setEditMode(editModeIsOpen())
end

-- Opens Blizzard's Edit Mode and selects our element in one step. This is the
-- only route to the config windows that does not start with the user opening
-- Edit Mode by hand, mirroring the Lightning Shield addon. The WoW: Forever
-- client may have a partial Edit Mode, so every entry point is defensive; the
-- worst case is a chat hint telling the user to open it manually.
enterEditModeAndSelect = function()
    if combatActive() then
        print(CHAT_PREFIX .. "you are in combat. Try again after combat.")
        return false
    end
    if not db then
        return false
    end
    local manager = _G.EditModeManagerFrame
    if type(manager) ~= "table" then
        print(CHAT_PREFIX .. "this client has no Edit Mode, so there are no settings windows.")
        return false
    end
    if not editModeIsOpen() then
        -- Retail's manager enters Edit Mode from OnShow; older builds expose
        -- EnterEditMode directly instead.
        if type(manager.Show) == "function" then
            pcall(manager.Show, manager)
        elseif type(manager.EnterEditMode) == "function" then
            pcall(manager.EnterEditMode, manager)
        end
    end
    syncEditMode()
    if editModeActive then
        openEditPanel()
    else
        print(CHAT_PREFIX .. "could not open Edit Mode; open it from the main menu and click the Consume Check element.")
    end
    return editModeActive
end

SLASH_CONSUMECHECK1 = "/ccheck"
SlashCmdList.CONSUMECHECK = function(msg)
    msg = strtrim(msg or ""):lower()

    -- All configuration goes through Edit Mode: both commands open it and
    -- select the element; they are aliases for the same window now that
    -- there is one general options window.
    if msg == "options" or msg == "config" then
        enterEditModeAndSelect()
        return
    end

    -- The alert settings are not secure either, so they also work in combat.
    if msg == "test" then
        PreviewAlert()
        return
    end

    if msg == "sound" or msg:find("^sound ") then
        local key = strtrim(msg:sub(6))
        if key == "" then
            local parts = {}
            for _, sound in ipairs(ALERT_SOUNDS) do
                if ResolveSoundID(sound) then
                    parts[#parts + 1] = sound.key .. (sound.key == db.alertKey and " (current)" or "")
                end
            end
            print(CHAT_PREFIX .. "sounds: " .. table.concat(parts, ", "))
        elseif AlertKeyValid(key) then
            db.alertKey = key
            print(CHAT_PREFIX .. "alert sound: " .. AlertSoundName(key) .. ".")
            PreviewAlert()
            UpdateOptions()
        else
            print(CHAT_PREFIX .. "no such sound: " .. key .. ". /ccheck sound lists them.")
        end
        return
    end

    if msg == "interval" or msg:find("^interval ") then
        local value = tonumber(strtrim(msg:sub(9)))
        if value then
            db.soundInterval = math.max(5, math.min(60, math.floor(value)))
            print(CHAT_PREFIX .. "sounds at most every " .. db.soundInterval .. " seconds.")
        else
            print(CHAT_PREFIX .. "sounds at most every " .. db.soundInterval .. " seconds. Usage: /ccheck interval <5-60>")
        end
        return
    end

    if msg == "channel" or msg:find("^channel ") then
        local value = strtrim(msg:sub(8)):upper()
        if value == "SFX" or value == "MASTER" then
            db.soundChannel = value == "SFX" and "SFX" or "Master"
            print(CHAT_PREFIX .. "sounds play on the " .. db.soundChannel:lower() .. " channel.")
            PreviewAlert()
            UpdateOptions()
        else
            print(CHAT_PREFIX .. "usage: /ccheck channel <Master|SFX>")
        end
        return
    end

    if msg == "alert" then
        db.alertSound = not db.alertSound
        print(CHAT_PREFIX .. (db.alertSound and "alert sounds on." or "alert sounds off."))
        if db.alertSound then
            PreviewAlert()
        end
        UpdateOptions()
        return
    end

    if msg == "anim" or msg == "animations" then
        db.animations = db.animations == false
        print(CHAT_PREFIX .. (db.animations and "animations on." or "animations off."))
        if not db.animations then
            if combatActive() then
                Anim.OnCombatStart()
            else
                Anim.StopAll(true)
                updateDisplay()
            end
        end
        UpdateOptions()
        return
    end

    if msg == "effect" or msg:find("^effect ") then
        local key = strtrim(msg:sub(7))
        if key == "" then
            local parts = {}
            for _, effect in ipairs(EFFECTS) do
                parts[#parts + 1] = effect.key .. (effect.key == (db.indication or "border") and " (current)" or "")
            end
            print(CHAT_PREFIX .. "effects: " .. table.concat(parts, ", "))
        else
            for _, effect in ipairs(EFFECTS) do
                if effect.key == key then
                    db.indication = effect.key
                    print(CHAT_PREFIX .. "indication: " .. effect.name .. ".")
                    Refresh()
                    UpdateOptions()
                    return
                end
            end
            print(CHAT_PREFIX .. "no such effect: " .. key .. ". /ccheck effect lists them.")
        end
        return
    end

    if msg == "size" or msg:find("^size ") then
        local value = tonumber(strtrim(msg:sub(5)))
        if value then
            -- Snap to the nearest size the options window offers.
            local best = NearestSize(value)
            db.iconSize = best
            print(CHAT_PREFIX .. "icon size: " .. best .. ".")
            Refresh()
            UpdateOptions()
        else
            print(CHAT_PREFIX .. "icon size: " .. (db.iconSize or ICON_SIZE) .. ". Usage: /ccheck size <20-48>")
        end
        return
    end

    if InCombatLockdown() then
        print(CHAT_PREFIX .. "you are in combat. Try again after combat.")
        return
    end

    if msg == "reset" then
        wipe(db.ignored)
        print(CHAT_PREFIX .. "all hidden items show again.")
        UpdateOptions()
    elseif msg == "move" then
        db.point = validPoint(db.point) and db.point or "LEFT"
        db.x, db.y = defaultAnchorOffsets()
        applyLayout()
        refreshEditWidgets()
        print(CHAT_PREFIX .. "frame moved back to the center.")
    elseif msg == "debug" then
        PrintDebug()
        return
    elseif msg == "" then
        db.hidden = not db.hidden
        print(CHAT_PREFIX .. (db.hidden and "frame hidden." or "frame shown."))
    else
        print(CHAT_PREFIX .. "/ccheck (show/hide), /ccheck config or /ccheck options (the Edit Mode options window), /ccheck reset (show hidden items), /ccheck move (reset position), /ccheck debug (list consumables), /ccheck sound <name> (alert sound), /ccheck test (preview), /ccheck interval <5-60>, /ccheck alert (on/off), /ccheck anim (animations on/off), /ccheck effect <name> (indication), /ccheck size <20-48>, /ccheck channel <Master|SFX>")
    end
    Refresh()
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON_NAME then
            return
        end
        ConsumeCheckDB = ConsumeCheckDB or {}
        db = ConsumeCheckDB
        db.ignored = db.ignored or {}
        db.custom = db.custom or {}
        -- Alert defaults, matching BuffTap's alerting: on, Ding, Master, 5 s minimum.
        db.alertSound = db.alertSound ~= false
        db.alertKey = AlertKeyValid(db.alertKey) and db.alertKey or DEFAULT_ALERT
        local interval = tonumber(db.soundInterval) or 5
        db.soundInterval = math.max(5, math.min(60, math.floor(interval)))
        db.soundChannel = db.soundChannel == "SFX" and "SFX" or "Master"
        -- Indication and size. Older builds only had a pulse switch: keep "off"
        -- as none, everything else becomes the gold inset border.
        if db.indication == nil then
            db.indication = db.pulse == false and "none" or "border"
        end
        db.pulse = nil
        local indicationValid = {}
        for _, effect in ipairs(EFFECTS) do
            indicationValid[effect.key] = true
        end
        if not indicationValid[db.indication] then
            db.indication = "border"
        end
        local sizeValid = {}
        for _, value in ipairs(SIZES) do
            sizeValid[value] = true
        end
        if not sizeValid[db.iconSize] then
            db.iconSize = 32
        end
        -- Edit Mode / position defaults, coerced rather than trusting the
        -- saved file.
        db.point = validPoint(db.point) and db.point or "CENTER"
        db.x = tonumber(db.x) or 0
        db.y = tonumber(db.y) or -170
        db.layoutVersion = tonumber(db.layoutVersion)
        db.scale = tonumber(db.scale) or 1
        db.scale = math.max(0.5, math.min(2, db.scale))
        db.locked = db.locked == true
        db.hideInRest = db.hideInRest == true
        db.animations = db.animations ~= false
        db.panelPoint = validPoint(db.panelPoint) and db.panelPoint or "CENTER"
        db.panelX = tonumber(db.panelX) or -300
        db.panelY = tonumber(db.panelY) or 120
        CreateAnchor()
        if db.position then
            -- Position saved by an older version: keep the old anchor for now;
            -- the first refresh converts it to the stored LEFT anchor.
            anchor:ClearAllPoints()
            anchor:SetPoint(db.position[1], UIParent, db.position[2], db.position[3], db.position[4])
        end
        -- No load message: the addon starts silently. /ccheck lists the commands.

        self:UnregisterEvent("ADDON_LOADED")
        self:RegisterEvent("PLAYER_LOGIN")
        self:RegisterEvent("PLAYER_ENTERING_WORLD")
        self:RegisterEvent("PLAYER_REGEN_DISABLED")
        self:RegisterEvent("BAG_UPDATE_DELAYED")
        self:RegisterEvent("GET_ITEM_INFO_RECEIVED")
        self:RegisterEvent("PLAYER_REGEN_ENABLED")
        -- Rest-zone changes (entering/leaving an inn or major city).
        self:RegisterEvent("PLAYER_UPDATE_RESTING")
        self:RegisterUnitEvent("UNIT_AURA", "player")
        -- Weapon enchants are not auras. This event fires when one is added or removed.
        self:RegisterUnitEvent("UNIT_INVENTORY_CHANGED", "player")
        -- Backup check: weapon enchants can run out with no event.
        C_Timer.NewTicker(15, QueueRefresh)
        syncEditMode()
    elseif event == "PLAYER_LOGIN" then
        syncEditMode()
    elseif event == "PLAYER_ENTERING_WORLD" then
        -- Like BuffTap's loading pause: stay quiet for a moment after each load,
        -- so the login buff check does not ding in your ears.
        alertHoldUntil = GetTime() + 3
        QueueRefresh()
        if db and db.layoutVersion ~= LAYOUT_VERSION then
            -- Retry the delayed LEFT-anchor migration once the hold has passed.
            C_Timer.After(3.2, QueueRefresh)
        end
        syncEditMode()
    elseif event == "PLAYER_REGEN_DISABLED" then
        -- Entering combat while Edit Mode is somehow open: treat it as closed.
        editModeActive = false
        elementSelected = false
        hideSnapPreview()
        hideConfigWindows()
        Anim.OnCombatStart()
        updateDisplay()
        -- The icons stay visible but greyed out while in combat.
        for _, button in ipairs(buttons) do
            if button:IsShown() and button.Icon then
                button.Icon:SetDesaturated(true)
            end
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        for _, button in ipairs(buttons) do
            if button:IsShown() and button.Icon then
                button.Icon:SetDesaturated(false)
            end
            if not editModeActive then
                button:EnableMouse(true)
            end
        end
        if pendingRefresh or Anim.OnCombatEnd() then
            Refresh()
        end
        syncEditMode()
    else
        QueueRefresh()
        if event ~= "UNIT_AURA" then
            UpdateOptions()
        end
    end
end)
