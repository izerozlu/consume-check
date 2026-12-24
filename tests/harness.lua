-- Headless acceptance tests for ConsumeCheck's Edit Mode integration.
-- Run from anywhere with:  luajit tests/harness.lua   (or lua5.1+)
--
-- Mocks just enough of the WoW UI (Region/Frame API with recorded calls and
-- real geometry math, an EditModeManagerFrame with an active flag and
-- Grid.gridSpacing, hooksecurefunc, InCombatLockdown, bags/items/auras) to
-- drive the addon's real code, then asserts:
--   1. Element visible on Edit Mode open, even with the row empty and the
--      position locked; Edit Mode shows only mock-ups, never the real icons.
--   2. Drag while locked succeeds in Edit Mode, fails outside it.
--   3. Off-grid drag lands grid-aligned; stored anchor is CENTER.
--   4. Corner-anchor drag (TOPLEFT) is re-anchored to CENTER and aligned.
--   5. Snap overlay: hidden at rest; both guides near lines; vertical-only
--      when only X is near; hidden after stop; guides keep real thickness
--      and land on screen (WoW's positive-Y-is-up anchor convention).
--   6. Click opens the panel; panel hidden on Edit Mode open until clicked;
--      SelectSystem(otherFrame) closes it; leaving Edit Mode closes it;
--      drag-release does not open it. Selection states use the default UI's
--      own art: blue box unselected, yellow box with the name selected.
--   7. Resizing via the panel slider keeps the row grid-aligned.
--   8. Combat: no drag, no sound, panel hidden, icons greyed but visible;
--      restored after PLAYER_REGEN_ENABLED.
--   9. Rest zones: the row hides while resting when the option is on, comes
--      back after, and Edit Mode shows the element regardless.
--   10. Hover in Edit Mode: the additive glow shows, the label reads the
--      client's click-to-edit hint, the name tooltip opens at the cursor,
--      and all of it clears on leave or Edit Mode exit.
--   11. Bar sections size to their own consumables: each column is as wide
--      as its label or icon row, the next section starts right after it,
--      and the row shrinks when items leave the bags.
--   12. Options window width follows the listed items: it widens to fit the
--      widest section's rows and narrows back when they leave.
--   Extra: one general options window (items, sounds, position), opened via
--   /ccheck config or /ccheck options through Edit Mode; a click outside Edit
--   Mode opens nothing.

local HERE = (arg and arg[0] or ""):match("^(.*)[/\\]") or "."
local ADDON_FILE
for _, candidate in ipairs({
    HERE .. "/../ConsumeCheck.lua", -- run as tests/harness.lua from the addon folder
    "ConsumeCheck.lua",             -- run from the addon folder
    "../ConsumeCheck.lua",          -- run from inside tests/
}) do
    local file = io.open(candidate, "r")
    if file then
        file:close()
        ADDON_FILE = candidate
        break
    end
end
assert(ADDON_FILE, "cannot find ConsumeCheck.lua next to tests/harness.lua")

local MOCK = {
    combat = false,
    resting = false,
    time = 1000,
    log = {},
    sounds = 0,
    frames = {}, -- named frames
    all = {},     -- every created mock, in creation order
    registered = {},
    cvars = {},
    bags = { [0] = {} }, -- bag -> slot -> itemID
}

-- ── The mock widget ─────────────────────────────────────────────────────

local UIParent -- forward declaration, used inside the geometry methods

-- Fields the addon reads before ever writing them. Reads of these return nil
-- instead of a recorded method stub, like a real frame would.
local VALUE_FIELDS = {
    dragging = true, wasDragged = true, dragOrigin = true, moving = true,
    skip = true, Low = true, High = true, Text = true, itemID = true,
    Icon = true, Count = true, Label = true, Title = true, Empty = true,
    Pulse = true, PulseGroup = true, BorderStrips = true, EffectGroup = true,
    highlightTexture = true, texture = true,
}

local Mock = {}
local NewMock -- forward declaration

Mock.__index = function(self, key)
    local method = Mock[key]
    if method ~= nil then
        return method
    end
    if VALUE_FIELDS[key] then
        return nil
    end
    if key == "TitleText" then
        -- BasicFrameTemplateWithInset gives the frame this fontstring child.
        local child = NewMock("FontString", nil, self)
        rawset(self, key, child)
        return child
    end
    -- Unhandled widget API calls become recorded no-ops.
    local name = key
    Mock[key] = function(owner) owner.calls[#owner.calls + 1] = name end
    return Mock[key]
end

function Mock:Init(kind, name, parent)
    self.kind = kind
    self.name = name
    self.parent = parent
    self.scripts = {}
    self.hookScripts = {}
    self.calls = {}
    self.shown = false
    self.width, self.height = 0, 0
    self.scale = 1
    self.alpha = 1
    self.desaturated = false
    self.text = ""
    self.textColor = nil
    self.value = nil
    self.checked = false
    self.point = nil
    self.points = {} -- every SetPoint, in order; stretch math below
    self.enabled = true
    self.min, self.max = 0, 100
    self.dragging = false
    self.wasDragged = false
    self.moving = false
    return self
end

-- Anchor geometry: SetPoint(point, relRegion, relPoint, x, y) places the
-- frame's `point` corner at the relRegion's `relPoint` position plus the
-- offsets. Coordinates here are top-down (origin: UIParent's top-left).
local function offsetX(point, w)
    if point:find("RIGHT") then return w end
    if point:find("LEFT") then return 0 end
    return w / 2
end
local function offsetY(point, h)
    if point:find("TOP") then return 0 end
    if point:find("BOTTOM") then return h end
    return h / 2
end

function Mock:SetPoint(point, relative, relativePoint, x, y)
    if type(relative) == "number" then -- SetPoint(point, x, y) form
        x, y, relative, relativePoint = relative, relativePoint, self.parent, point
    end
    self.point = { point, relative or self.parent, relativePoint or point,
        tonumber(x) or 0, tonumber(y) or 0 }
    self.points[#self.points + 1] = self.point
end

function Mock:ClearAllPoints() self.point = nil self.points = {} end

function Mock:GetPoint()
    local p = self.point
    if not p then
        return "CENTER", self.parent, "CENTER", 0, 0
    end
    return p[1], p[2], p[3], p[4], p[5]
end

function Mock:GetLeft()
    local p = self.point
    if not p then return nil end
    local rel = p[2]
    local relLeft = (rel == UIParent) and 0 or (rel.GetLeft and rel:GetLeft() or 0)
    local relX = offsetX(p[3], rel and rel:GetWidth() or 0) + relLeft
    return relX + p[4] - offsetX(p[1], self:GetWidth())
end

function Mock:GetTop()
    local p = self.point
    if not p then return nil end
    local rel = p[2]
    local relTop = (rel == UIParent) and 0 or (rel.GetTop and rel:GetTop() or 0)
    local relY = offsetY(p[3], rel and rel:GetHeight() or 0) + relTop
    return relY + p[5] - offsetY(p[1], self:GetHeight())
end

function Mock:GetCenter()
    local left, top = self:GetLeft(), self:GetTop()
    if not left or not top then return nil end
    return left + self:GetWidth() / 2, top + self:GetHeight() / 2
end

-- Real frames stretch between opposite-side anchors; a region whose anchors
-- sit on the same side keeps its SetWidth/SetHeight instead. Model the
-- stretch so guide lines that collapse to zero thickness are caught.
function Mock:EffectiveWidth()
    local leftP, rightP
    for _, p in ipairs(self.points) do
        local name = p[1]
        if name:find("LEFT") and not leftP then
            leftP = p
        elseif name:find("RIGHT") and not rightP then
            rightP = p
        end
    end
    if leftP and rightP and leftP[2] == rightP[2] then
        local relW = leftP[2]:GetWidth() or 0
        local left = offsetX(leftP[3], relW) + leftP[4]
        local right = offsetX(rightP[3], relW) + rightP[4]
        return right - left
    end
    return self.width
end

function Mock:EffectiveHeight()
    local topP, bottomP
    for _, p in ipairs(self.points) do
        local name = p[1]
        if name:find("TOP") and not topP then
            topP = p
        elseif name:find("BOTTOM") and not bottomP then
            bottomP = p
        end
    end
    if topP and bottomP and topP[2] == bottomP[2] then
        local relH = topP[2]:GetHeight() or 0
        local top = offsetY(topP[3], relH) + topP[5]
        local bottom = offsetY(bottomP[3], relH) + bottomP[5]
        return bottom - top
    end
    return self.height
end

function Mock:SetSize(w, h) self.width, self.height = w, h end
function Mock:SetWidth(w) self.width = w end
function Mock:SetHeight(h) self.height = h end
function Mock:GetWidth() return self.width end
function Mock:GetHeight() return self.height end
function Mock:SetScale(s) self.scale = tonumber(s) or 1 end
function Mock:GetScale() return self.scale end
function Mock:SetAllPoints(region)
    local r = region or self.parent
    if r then
        self.width, self.height = r:GetWidth(), r:GetHeight()
    end
end

function Mock:RunScript(name)
    local fn = self.scripts[name]
    if fn then fn(self) end
    local hooks = self.hookScripts[name]
    if hooks then
        for _, hook in ipairs(hooks) do hook(self) end
    end
end

function Mock:Show() self.shown = true self:RunScript("OnShow") end
function Mock:Hide() self.shown = false self:RunScript("OnHide") end
function Mock:SetShown(v) if v then self:Show() else self:Hide() end end
function Mock:IsShown() return self.shown end
function Mock:IsVisible() return self.shown end

function Mock:SetScript(name, fn) self.scripts[name] = fn end
function Mock:GetScript(name) return self.scripts[name] end
function Mock:HookScript(name, fn)
    local list = self.hookScripts[name]
    if list then list[#list + 1] = fn else self.hookScripts[name] = { fn } end
end

-- WoW's StartMoving rewrites a CENTER anchor into corner anchors.
function Mock:StartMoving()
    self.moving = true
    local left, top = self:GetLeft(), self:GetTop()
    if left and top then
        self:ClearAllPoints()
        self:SetPoint("TOPLEFT", UIParent, "TOPLEFT", left, top)
    end
end

function Mock:StopMovingOrSizing() self.moving = false end

function Mock:SetValue(v)
    self.value = v
    local fn = self.scripts.OnValueChanged
    if fn then fn(self, v) end
end
function Mock:GetValue() return self.value end
function Mock:SetMinMaxValues(lo, hi) self.min, self.max = lo, hi end

function Mock:SetChecked(v) self.checked = v == true or v == 1 end
function Mock:GetChecked() return self.checked end

function Mock:SetText(t) self.text = tostring(t) end
function Mock:GetText() return self.text end
function Mock:GetStringWidth() return #self.text * 6 end
function Mock:SetTextColor(r, g, b, a) self.textColor = { r, g, b, a } end

function Mock:SetTexture(tex) self.texture = tex end
function Mock:SetTexCoord(l, r, t, b) self.texcoord = { l, r, t, b } end
function Mock:SetBlendMode(m) self.blendMode = m end
function Mock:SetColorTexture(r, g, b, a) self.texture = { r, g, b, a } end
function Mock:SetDesaturated(v) self.desaturated = v == true end
function Mock:SetAlpha(a) self.alpha = a end

function Mock:SetHighlightTexture(tex)
    if type(tex) ~= "table" then
        tex = NewMock("Texture", nil, self)
    end
    self.highlightTexture = tex
end
function Mock:GetHighlightTexture() return self.highlightTexture end

function Mock:CreateTexture() return NewMock("Texture", nil, self) end
function Mock:CreateFontString() return NewMock("FontString", nil, self) end
function Mock:CreateAnimationGroup() return NewMock("AnimationGroup", nil, self) end
function Mock:CreateAnimation() return NewMock("Animation", nil, self) end

function Mock:RegisterEvent(event) MOCK.registered[event] = true end
function Mock:UnregisterEvent(event) MOCK.registered[event] = nil end
function Mock:RegisterUnitEvent(event) MOCK.registered[event] = true end

NewMock = function(kind, name, parent)
    local m = setmetatable({}, Mock)
    m:Init(kind, name, parent)
    MOCK.all[#MOCK.all + 1] = m
    if name then
        MOCK.frames[name] = m
    end
    return m
end

-- ── Global WoW API mocks ────────────────────────────────────────────────

UIParent = NewMock("Frame", "UIParent")
UIParent.width, UIParent.height = 1280, 720
UIParent.shown = true
UIParent.point = { "TOPLEFT", UIParent, "TOPLEFT", 0, 0 }
function UIParent:GetLeft() return 0 end
function UIParent:GetTop() return 0 end
function UIParent:GetEffectiveScale() return 1 end
_G.UIParent = UIParent

function _G.CreateFrame(kind, name, parent, template)
    return NewMock(kind or "Frame", name, parent)
end

function _G.hooksecurefunc(table, name, hook)
    local original = table[name]
    table[name] = function(...)
        if original then original(...) end
        return hook(...)
    end
end

function _G.InCombatLockdown() return MOCK.combat end
function _G.IsResting() return MOCK.resting end
function _G.GetCVar(name) return MOCK.cvars[name] end
function _G.GetTime() return MOCK.time end
function _G.PlaySound() MOCK.sounds = MOCK.sounds + 1 end

function _G.print(...)
    local args = { n = select("#", ...), ... }
    local parts = {}
    for i = 1, args.n do
        parts[#parts + 1] = tostring(args[i])
    end
    local line = table.concat(parts, " ")
    MOCK.log[#MOCK.log + 1] = line
    io.write(line, "\n")
end

_G.C_Timer = {
    After = function(_, fn) fn() end, -- run queued refreshes synchronously
    NewTicker = function() end,       -- never ticks in the harness
}

function _G.strtrim(s)
    s = tostring(s or "")
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function _G.wipe(t) for k in pairs(t) do t[k] = nil end end
_G.tinsert = table.insert

_G.UISpecialFrames = {}
_G.SlashCmdList = {} -- pre-created by WoW's slash command handler
function _G.GameTooltip_Hide() end

-- Minimal GameTooltip: enough for the Edit Mode hover tooltip checks.
local gameTooltip = NewMock("Frame", "GameTooltip")
function gameTooltip:SetOwner(owner) self.owner = owner end
_G.GameTooltip = gameTooltip

-- A fake elixir in the bags (used by test 8): class 0 (consumable),
-- subclass 2 (elixir), so it shows as a missing buff.
local ITEM_INFO = {
    [118] = {
        name = "Mock Elixir",
        icon = "Interface\\Icons\\INV_Potion_01",
        classID = 0, subclassID = 2, spellID = 2333,
    },
}

_G.C_Container = {
    GetContainerNumSlots = function(bag) return MOCK.bags[bag] and 20 or 0 end,
    GetContainerItemID = function(bag, slot)
        return MOCK.bags[bag] and MOCK.bags[bag][slot] or nil
    end,
}

_G.C_Item = {
    GetItemInfoInstant = function(itemID)
        local info = ITEM_INFO[itemID]
        if not info then return nil end
        return info.name, "|Hitem:" .. itemID, 1, 1, info.icon,
            info.classID, info.subclassID, 1, nil, nil
    end,
    GetItemInfo = function(itemID)
        return ITEM_INFO[itemID] and ITEM_INFO[itemID].name or nil
    end,
    GetItemSpell = function(itemID)
        local info = ITEM_INFO[itemID]
        return info and info.name or nil, info and info.spellID or nil
    end,
    GetItemCount = function() return 5 end,
    GetItemIconByID = function(itemID)
        return ITEM_INFO[itemID] and ITEM_INFO[itemID].icon or nil
    end,
}

function _G.GetSpellDescription() return "Increases stats for 30 min." end
function _G.GetSpellInfo(spellID) return "Mock Elixir", nil, spellID end
function _G.UnitBuff() return nil end
function _G.GetWeaponEnchantInfo() return nil, nil, nil, nil, nil end
function _G.GetInventoryItemID() return nil end
function _G.UnitIsDeadOrGhost() return false end
function _G.GetCursorInfo() return nil end
function _G.ClearCursor() end

-- Blizzard's Edit Mode manager mock.
local manager = NewMock("Frame", "EditModeManagerFrame")
manager.active = false
manager.shown = false
manager.Grid = { gridSpacing = 64 }
function manager:IsEditModeActive() return self.active end
function manager:IsShown() return self.shown end
function manager:EnterEditMode()
    self.active = true
    self.shown = true
    self:RunScript("OnShow")
end
function manager:ExitEditMode()
    self.active = false
    self.shown = false
    self:RunScript("OnHide")
end
function manager:SelectSystem(systemFrame) self.selectedSystem = systemFrame end
function manager:ClearSelectedSystem() self.selectedSystem = nil end
-- Retail enters Edit Mode from the frame's OnShow, so :Show() must behave
-- like EnterEditMode here too (the addon calls it from /ccheck config).
function manager:Show() self:EnterEditMode() end
function manager:Hide() self:ExitEditMode() end
_G.EditModeManagerFrame = manager

-- ── Load the addon ──────────────────────────────────────────────────────

local chunk = assert(loadfile(ADDON_FILE))
chunk("ConsumeCheck")
-- ADDON_NAME = ...

local eventFrame
for _, m in ipairs(MOCK.all) do
    if m.scripts.OnEvent then
        eventFrame = m
        break
    end
end
assert(eventFrame, "addon event frame not found")

local function fire(event, ...)
    eventFrame.scripts.OnEvent(eventFrame, event, ...)
end

fire("ADDON_LOADED", "ConsumeCheck")
fire("PLAYER_LOGIN")
fire("PLAYER_ENTERING_WORLD")

-- Only now do the saved variables and the anchor exist.
local db = _G.ConsumeCheckDB
local anchor = MOCK.frames.ConsumeCheckFrame
assert(db, "ADDON_LOADED did not create ConsumeCheckDB")
assert(anchor, "ADDON_LOADED did not create the anchor")

-- ── Assertions ─────────────────────────────────────────────────────────

local failures = 0
local function check(condition, label)
    if condition then
        print("  PASS: " .. label)
    else
        failures = failures + 1
        print("  FAIL: " .. label)
    end
end

-- Must run before any test header is printed: the load sequence itself
-- (ADDON_LOADED, PLAYER_LOGIN, PLAYER_ENTERING_WORLD, first refresh) is silent.
check(#MOCK.log == 0, "addon loads silently (no initial chat messages)")

local function gridAligned(value, spacing)
    local nearest = math.floor(value / spacing + 0.5) * spacing
    return math.abs(nearest - value) < 1e-6
end

-- One of the row's left edge / center / right edge sits on a grid line.
local function rowGridAligned(spacing)
    local half = anchor:GetWidth() * anchor:GetScale() / 2
    return gridAligned(db.x - half, spacing)
        or gridAligned(db.x, spacing)
        or gridAligned(db.x + half, spacing)
end

-- Sample content frames: unnamed Frame children of the anchor with an icon.
local samples = {}
for _, m in ipairs(MOCK.all) do
    if m.parent == anchor and m.kind == "Frame" and m.Icon then
        samples[#samples + 1] = m
    end
end

-- The options window and the snap overlay are created lazily by the addon;
-- look them up live instead of capturing them once.
local function panelFrame()
    return MOCK.frames.ConsumeCheckOptions
end

local function overlayFrame()
    return MOCK.frames.ConsumeCheckSnapLines
end

print("Test 1: Edit Mode open shows the element with sample content, even locked and empty")
db.locked = true
manager:EnterEditMode()
check(anchor:IsShown(), "element visible in Edit Mode")
check(#samples == 4 and samples[1]:IsShown(), "sample content shown")
check(anchor.selection:IsShown(), "selection box shown like a default element")
check(anchor.selection.pieces.Center.texture
    == "Interface\\AddOns\\ConsumeCheck\\Textures\\Editmode\\editmodeuihighlightbackground",
    "unselected box uses the blue highlight art")
check(not anchor.selection.Label:IsShown(), "label hidden while unselected and not hovered")
check(not anchor.hoverBox:IsShown(), "hover glow hidden at rest")
check(not panelFrame() or not panelFrame():IsShown(), "options window hidden until clicked")
check(db.locked == true, "position still locked (drag blocked only outside Edit Mode)")

print("Test 2: dragging while locked works in Edit Mode, not outside it")
manager:ExitEditMode()
anchor.scripts.OnDragStart(anchor)
check(anchor.dragging ~= true and anchor.moving ~= true, "locked drag refused outside Edit Mode")
manager:EnterEditMode()
anchor.scripts.OnDragStart(anchor)
check(anchor.dragging == true and anchor.moving == true, "locked drag allowed in Edit Mode")
anchor.scripts.OnDragStop(anchor)
anchor.scripts.OnMouseUp(anchor, "LeftButton") -- release without moving selects
check(panelFrame():IsShown(), "release without moving selects the element")
manager:ClearSelectedSystem()
check(not panelFrame():IsShown(), "ClearSelectedSystem deselects")
db.locked = false

print("Test 3: off-grid drag lands grid-aligned with a CENTER anchor")
anchor.scripts.OnDragStart(anchor)
anchor:SetPoint("CENTER", UIParent, "CENTER", 100, -170)
anchor.scripts.OnDragStop(anchor)
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(db.point == "CENTER", "stored anchor is CENTER")
check(rowGridAligned(64), "row grid-aligned after drag")

print("Test 4: corner-anchor drag re-anchored to CENTER and aligned")
anchor.scripts.OnDragStart(anchor)
anchor:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 333, 222)
anchor.scripts.OnDragStop(anchor)
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(db.point == "CENTER", "corner anchor converted to CENTER")
check(rowGridAligned(64), "row grid-aligned after corner drag")

print("Test 5: snap guides hidden at rest, live near lines, hidden after stop")
local overlay = overlayFrame()
check(overlay and not overlay:IsShown(), "overlay hidden at rest")
anchor.scripts.OnDragStart(anchor)
anchor:SetPoint("CENTER", UIParent, "CENTER", 62, -30)
anchor.scripts.OnUpdate(anchor, 0)
overlay = overlayFrame()
check(overlay.vertical:IsShown() and overlay.horizontal:IsShown(), "both guides shown near lines")
check(overlay.vertical:EffectiveWidth() > 0, "vertical guide keeps visible width")
check(overlay.vertical:EffectiveHeight() >= UIParent:GetHeight(), "vertical guide spans the screen height")
check(overlay.horizontal:EffectiveHeight() > 0, "horizontal guide keeps visible height")
check(overlay.horizontal:EffectiveWidth() >= UIParent:GetWidth(), "horizontal guide spans the screen width")
-- WoW anchor offsets: positive Y moves UP from the relative point, so the
-- horizontal guide must carry a NEGATIVE offset from the overlay's top edge;
-- a positive one would render above the screen, invisible in game.
local hy = -overlay.horizontal.points[1][5]
check(hy >= 0 and hy <= UIParent:GetHeight(), "horizontal guide lands on screen (WoW Y convention)")
local vx = overlay.vertical.points[1][4]
check(vx >= 0 and vx <= UIParent:GetWidth(), "vertical guide lands on screen")
anchor:SetPoint("CENTER", UIParent, "CENTER", 62, -13)
anchor.scripts.OnUpdate(anchor, 0)
check(overlay.vertical:IsShown() and not overlay.horizontal:IsShown(), "vertical-only when only X is near")
anchor.scripts.OnDragStop(anchor)
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(not overlay:IsShown() and not overlay.vertical:IsShown() and not overlay.horizontal:IsShown(),
    "guides hidden after stop")

print("Test 6: click selects, others deselect, leaving Edit Mode closes the panel")
anchor.scripts.OnMouseUp(anchor, "LeftButton")
local panel = panelFrame()
check(panel:IsShown(), "click opens the settings panel")
check(anchor.selection.pieces.Center.texture
    == "Interface\\AddOns\\ConsumeCheck\\Textures\\Editmode\\editmodeuiselectedbackground",
    "selected box uses the yellow art")
check(anchor.selection.Label:IsShown() and anchor.selection.Label.text == "Consume Check",
    "selected box shows the element name")
manager:SelectSystem(manager, {})
check(not panel:IsShown(), "selecting another element closes the panel")
check(not anchor.selection.Label:IsShown(), "name label gone once deselected")
check(anchor.selection.pieces.Center.texture
    == "Interface\\AddOns\\ConsumeCheck\\Textures\\Editmode\\editmodeuihighlightbackground",
    "deselected box back to the blue highlight art")
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(panel:IsShown(), "click reopens the panel")
manager:ExitEditMode()
check(not panel:IsShown(), "leaving Edit Mode closes the panel")
manager:EnterEditMode()
check(not panel:IsShown(), "panel hidden on Edit Mode open until clicked")
anchor.scripts.OnDragStart(anchor)
anchor:SetPoint("CENTER", UIParent, "CENTER", 10, 10)
anchor.scripts.OnDragStop(anchor)
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(not panel:IsShown(), "drag-release does not open the panel")
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(panel:IsShown(), "plain click after a drag still opens the panel")

print("Test 7: resizing via the panel sliders keeps the row grid-aligned")
local scaleSlider = MOCK.frames.ConsumeCheckEditScaleSlider
scaleSlider.scripts.OnValueChanged(scaleSlider, 1.5)
check(math.abs(db.scale - 1.5) < 1e-9, "slider sets db.scale")
check(anchor:GetScale() == 1.5, "frame scale applied")
check(db.point == "CENTER" and rowGridAligned(64), "row re-snapped grid-aligned at the new scale")
check(scaleSlider.Label.text == "Scale: 1.50", "scale label tracks the slider value")
local sizeSlider = MOCK.frames.ConsumeCheckSizeSlider
check(sizeSlider ~= nil, "size is configured with a slider")
sizeSlider.scripts.OnValueChanged(sizeSlider, 46)
check(db.iconSize == 48, "size slider snaps to the nearest supported size")
check(sizeSlider.Label.text == "Size: 48", "size label tracks the slider value")
check(rowGridAligned(64), "row still grid-aligned after a size change")

print("Test 8: Edit Mode hides real consumables; combat greys icons, restores after")
MOCK.time = 2000 -- clear the login sound pause
MOCK.bags[0][1] = 118 -- a missing elixir appears in the bags
fire("BAG_UPDATE_DELAYED")
local button = MOCK.frames.ConsumeCheckButton1
check(anchor:IsShown(), "element shown in Edit Mode")
check(button and not button:IsShown(), "real consumables hidden in Edit Mode")
check(samples[1]:IsShown(), "mock-ups stand in for the real consumables")
local soundsBefore = MOCK.sounds
MOCK.combat = true
-- Blizzard closes Edit Mode when combat starts.
manager.active = false
manager.shown = false
fire("PLAYER_REGEN_DISABLED")
check(not panel:IsShown(), "panel hidden in combat")
check(not anchor.selection:IsShown(), "edit affordances off in combat")
check(button:IsShown() and button.Icon.desaturated == true, "icon greyed but visible")
check(not samples[1]:IsShown(), "mock-ups hidden once Edit Mode is closed")
anchor.scripts.OnDragStart(anchor)
check(anchor.dragging ~= true, "no drag in combat")
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(not panel:IsShown(), "no selection click in combat")
check(MOCK.sounds == soundsBefore, "no alert sound in combat")
MOCK.combat = false
fire("PLAYER_REGEN_ENABLED")
check(button:IsShown() and button.Icon.desaturated == false, "icon restored after combat")
check(not anchor.selection:IsShown(), "Edit Mode stays closed after combat")
check(anchor:GetWidth() == math.max(#("Elixir (1)") * 6, 32),
    "real layout size restored outside Edit Mode")
check(not panel:IsShown(), "panel stays hidden until the element is clicked again")

print("Test 9: hide in rest zones")
manager:ExitEditMode()
check(anchor:IsShown(), "row with real content visible while not resting")
local restCheck = MOCK.frames.ConsumeCheckEditRest
check(restCheck ~= nil, "rest-zone checkbox exists in the settings panel")
restCheck.checked = true
restCheck.scripts.OnClick(restCheck)
check(db.hideInRest == true, "checkbox turns the option on")
MOCK.resting = true
fire("PLAYER_UPDATE_RESTING")
check(not anchor:IsShown(), "row hidden while resting")
MOCK.resting = false
fire("PLAYER_UPDATE_RESTING")
check(anchor:IsShown(), "row returns after leaving the rest zone")
manager:EnterEditMode()
check(anchor:IsShown(), "element visible in Edit Mode regardless of resting")
MOCK.resting = true
fire("PLAYER_UPDATE_RESTING")
check(anchor:IsShown(), "Edit Mode shows the element even while resting")
manager:ExitEditMode()
check(not anchor:IsShown(), "hidden again once Edit Mode closes")
restCheck.checked = false
restCheck.scripts.OnClick(restCheck)
check(db.hideInRest == false, "checkbox turns the option off")
check(anchor:IsShown(), "row back when the option is off, resting or not")

print("Test 10: hover states match the default elements")
MOCK.resting = false
manager:EnterEditMode()
anchor.scripts.OnEnter(anchor)
check(anchor.hoverBox:IsShown(), "hover glow shown over the element")
check(anchor.hoverBox.pieces.Center.blendMode == "ADD" and anchor.hoverBox.alpha == 0.4,
    "glow is additive at 0.4 alpha, like Blizzard's MouseOverHighlight")
check(anchor.selection.Label:IsShown() and anchor.selection.Label.text == "Click to edit",
    "hover shows the click-to-edit hint")
check(gameTooltip.shown and gameTooltip.text == "Consume Check", "name tooltip opened at the cursor")
anchor.scripts.OnLeave(anchor)
check(not anchor.hoverBox:IsShown() and not anchor.selection.Label:IsShown(),
    "glow and hint gone on leave")
check(not gameTooltip.shown, "tooltip hidden on leave")
-- Selecting while hovered: the label becomes the name, the tooltip closes,
-- and the glow stays while the pointer remains on the element.
anchor.scripts.OnEnter(anchor)
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(panelFrame():IsShown(), "click while hovered selects the element")
check(anchor.selection.Label.text == "Consume Check", "selected while hovered shows the name")
check(not gameTooltip.shown, "tooltip hidden once selected")
check(anchor.hoverBox:IsShown(), "glow stays over a selected element while hovered")
manager:ExitEditMode()
check(not anchor.selection:IsShown() and not anchor.hoverBox:IsShown(),
    "leaving Edit Mode clears all hover visuals")

print("Extra: one general options window, opened through Edit Mode")
MOCK.resting = false
anchor.scripts.OnMouseUp(anchor, "LeftButton")
check(not panelFrame():IsShown(), "clicking outside Edit Mode opens nothing")
SlashCmdList.CONSUMECHECK("config")
check(manager:IsEditModeActive(), "/ccheck config opened Edit Mode")
check(panelFrame():IsShown(), "element selected and the options window shown")
local options = MOCK.frames.ConsumeCheckOptions
check(options and options == panelFrame(), "the item window and the settings window are one")
check(options.AlertToggle ~= nil and options.SoundButton ~= nil and options.ChannelButton ~= nil,
    "sound options live in the options window")
local dragLabelFound = false
for _, m in ipairs(MOCK.all) do
    if m.text == "Drag freely" then
        dragLabelFound = true
    end
end
check(not dragLabelFound, "'Drag freely' removed from the options window")
check(db.moveMode == nil, "move mode setting removed")
MOCK.frames.ConsumeCheckEditPanelClose.scripts.OnClick()
check(not panelFrame():IsShown(), "window close button deselects")
SlashCmdList.CONSUMECHECK("options")
check(panelFrame():IsShown(), "/ccheck options opens the same window")

print("Test 11: bar sections size to their own consumables")
-- The shown section headers, left to right.
local function barHeaders()
    local headers = {}
    for _, m in ipairs(MOCK.all) do
        if m.parent == anchor and m.kind == "FontString" and m.shown
            and m.text:find("%(%d+%)$") then
            headers[#headers + 1] = m
        end
    end
    table.sort(headers, function(a, b) return a.points[1][4] < b.points[1][4] end)
    return headers
end
-- Edit Mode is still open from the previous tests: only mock-ups are visible.
check(#barHeaders() == 0, "section headers hidden while Edit Mode shows mock-ups")
manager:ExitEditMode()
-- More mock items: three elixirs, one flask, two foods, one potion.
ITEM_INFO[2001] = { name = "Mock Elixir of Defense", icon = "Interface\\Icons\\INV_Potion_02",
    classID = 0, subclassID = 2, spellID = 2334 }
ITEM_INFO[2002] = { name = "Mock Elixir of Agility", icon = "Interface\\Icons\\INV_Potion_03",
    classID = 0, subclassID = 2, spellID = 2335 }
ITEM_INFO[3001] = { name = "Mock Flask", icon = "Interface\\Icons\\INV_Potion_04",
    classID = 0, subclassID = 3, spellID = 3333 }
ITEM_INFO[4001] = { name = "Mock Food", icon = "Interface\\Icons\\INV_Potion_05",
    classID = 0, subclassID = 5, spellID = 4444 }
ITEM_INFO[4002] = { name = "Mock Feast", icon = "Interface\\Icons\\INV_Potion_06",
    classID = 0, subclassID = 5, spellID = 4445 }
ITEM_INFO[5001] = { name = "Mock Potion", icon = "Interface\\Icons\\INV_Potion_07",
    classID = 0, subclassID = 1, spellID = 5555 }
MOCK.bags[0] = { [1] = 118, [2] = 2001, [3] = 2002, [4] = 3001,
    [5] = 4001, [6] = 4002, [7] = 5001 }
db.iconSize = 32
fire("BAG_UPDATE_DELAYED")

-- With 32px icons, 4px icon gaps, 12px column gaps and the mock's 6px-per-char
-- font: Elixir (3) = max(60, 3*32+2*4) = 104; Flask (1) = max(54, 32) = 54;
-- Food (2) = max(48, 2*32+4) = 68; Potion (1) = max(60, 32) = 60.
local headers = barHeaders()
check(#headers == 4, "one header per category")
local expectedX = { 0, 104 + 12, 104 + 12 + 54 + 12, 104 + 12 + 54 + 12 + 68 + 12 }
local expectedLabels = { "Elixir (3)", "Flask (1)", "Food (2)", "Potion (1)" }
for index, header in ipairs(headers) do
    check(header.text == expectedLabels[index] and header.points[1][4] == expectedX[index],
        ("section %d (%s) starts right after the previous section's content"):format(
            index, expectedLabels[index]))
end
check(anchor:GetWidth() == 104 + 54 + 68 + 60 + 3 * 12,
    "row width is the sum of the individual section widths")
-- A single-item section whose label is wider than its icon stays label-wide,
-- while a many-item section grows with its icons: the widths are not uniform.
check(headers[2].points[1][4] - headers[1].points[1][4] ~= headers[3].points[1][4] - headers[2].points[1][4],
    "sections with different item counts have different widths")
MOCK.bags[0] = { [1] = 118 }
fire("BAG_UPDATE_DELAYED")
check(anchor:GetWidth() == math.max(#("Elixir (1)") * 6, 32),
    "row shrinks back when the other sections empty")

print("Test 12: options window width follows the listed items")
if not panelFrame():IsShown() then
    SlashCmdList.CONSUMECHECK("options")
end
local options = panelFrame()
check(options:IsShown(), "options window open for the width check")
local baseWidth = options:GetWidth()
check(baseWidth == 300, "short lists keep the minimum width")
ITEM_INFO[6001] = { name = "Mock Elixir of Extremely Long Naming That Overflows",
    icon = "Interface\\Icons\\INV_Potion_08", classID = 0, subclassID = 2, spellID = 6666 }
MOCK.bags[0][2] = 6001
fire("BAG_UPDATE_DELAYED")
-- Row anatomy: 24px checkbox + 4px gap + 20px icon + 6px gap + label,
-- plus the window's 14px content padding on each side.
local expectedWidth = 24 + 4 + 20 + 6 + #ITEM_INFO[6001].name * 6 + 14 + 14
check(options:GetWidth() == expectedWidth, "window widens to fit the widest listed item")
MOCK.bags[0][2] = nil
fire("BAG_UPDATE_DELAYED")
check(options:GetWidth() == baseWidth, "window narrows back when the long item leaves")

local hadErrors = false
for _, line in ipairs(MOCK.log) do
    if line:find("error:", 1, true) then
        hadErrors = true
        print("  addon error: " .. line)
    end
end
check(not hadErrors, "no Lua errors during the run")

print(("%d/%d checks failed"):format(failures, 0))
if failures > 0 then
    os.exit(1)
else
    print("All checks passed.")
end
