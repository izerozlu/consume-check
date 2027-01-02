# Changelog

## 1.4.19 - Game Version 1.60.2

_2027-01-02_

### Added

- **Consumable animations**: clicking a consumable plays a quick golden pop with expanding rings, a star glint, and flying sparks. When the item leaves the row, its icon shatters into spinning shards and rising embers while the remaining icons and headers slide smoothly into place.
- Added an **Animations** checkbox in the settings window and `/ccheck anim` to toggle the effects. The click burst runs on a non-secure effect layer and still plays in combat; reflow animations only run out of combat.

## 1.4.18 - Game Version 1.60.2

_2027-01-02_

### Fixed

- **Disappearing item tooltips**: routine refreshes (15-second backup check, bag/aura/item events) no longer hide the item tooltip you are hovering; only ConsumeCheck's own Edit Mode hover tooltip is closed

## 1.4.17 - Game Version 1.60.2

_2026-01-01_

### Changed

- **Anchor chooser** moved from the separate attached popup into the **Consume Check settings window** as an inline **Anchor: Left / Center / Right** row above the position sliders.

## 1.4.16 - Game Version 1.60.2

_2026-01-01_

### Added

- **Anchor chooser**: selecting the ConsumeCheck mock-up in Edit Mode now shows a small modal attached to it with **Left**, **Center**, and **Right** anchor choices. The row keeps its current position while switching; future width changes grow right from Left, both ways from Center, and left from Right.

## 1.4.15 - Game Version 1.60.2

_2026-01-01_

### Fixed

- **Weapon stones (Heavy Sharpening Stone)**: weapon stones are now recognized by name even when the client gives them a non-consumable item class, and bag scanning includes an extra bag/reagent slot when the client exposes one, so missing stones show reliably

## 1.4.14 - Game Version 1.60.2

_2026-01-01_

### Fixed

- **Left anchor migration**: legacy `CENTER` saves now convert to the left anchor only after bags and auras settle after login, instead of baking in a transient full-row width that could place the row far to the left
- Saves already migrated to a bad far-left edge by 1.4.13 are recentered once, keeping their saved vertical position

## 1.4.13 - Game Version 1.60.2

_2026-01-01_

### Changed

- **Left anchoring**: the row is now anchored by its left edge so width changes (live content, mock-up, icon size) grow to the right instead of shifting the left edge. Existing saved positions are migrated automatically.

## 1.4.12 — Game Version 1.60.2

_2026-12-28_

### Fixed

- **Edit Mode selection border**: the blue/yellow border line now sits flush against the element edge, accounting for the transparent padding inside Blizzard's nine-slice art while keeping the center wash inside the element bounds

## 1.4.11 — Game Version 1.60.2

_2026-12-28_

### Fixed

- **Edit Mode left anchoring**: the mock row now shares the live row's left edge instead of shifting left because its width differs; dragging and snapping in Edit Mode keep both rows aligned on exit

## 1.4.10 — Game Version 1.60.2

_2026-12-28_

### Fixed

- **Edit Mode selection and hover borders** now sit flush against the element instead of extending 2 px outside it

## 1.4.9 — Game Version 1.60.2

_2026-12-28_

### Fixed

- **Clicks after Edit Mode**: closing Edit Mode immediately re-enables the real item buttons instead of leaving them visible but unclickable until the next refresh
- Edit Mode selection, hover, and mock-up frames no longer intercept mouse input

## 1.4.8 — Game Version 1.60.2

_2026-12-28_

### Changed

- **Edit Mode mock-up**: shows four categories with **3, 2, 2 and 1** icons — Elixir, Food, Potion, and Weapon — so section widths match the live row

### Fixed

- **Edit Mode overlay corners**: top-right, bottom-right, and bottom-left corner art now faces the correct direction

## 1.4.7 — Game Version 1.60.2

_2026-12-28_

### Fixed

- **Edit Mode layering**: the blue/yellow Edit Mode selection box and hover glow now draw above the mock-up icons, like Blizzard elements

## 1.4.6 — Game Version 1.60.2

_2026-12-28_

### Changed

- **Edit Mode mock-up**: now mirrors the live row with side-by-side **Food (1)** and **Weapon (1)** sections, headers, stack counts, icon insets, and the gold border indication instead of four generic potion icons

## 1.4.5 — Game Version 1.60.2

_2026-12-28_

### Fixed

- **Weapon stone matching**: sharpening stones now show only while an eligible bladed weapon is equipped, weightstones only for blunt weapons, and special stones follow their own weapon restrictions
- Clicking a weapon stone applies it to the matching eligible weapon slot (main hand or off hand)
- `/ccheck debug` explains why each weapon stone is shown or hidden based on the equipped weapons

## 1.4.4 — Game Version 1.60.2

_2026-12-24_

### Added

- Support for game version **1.60.2** (`## Interface: 16002, 16001`); game version 1.60.1 remains supported
- README, CurseForge description, and release archive updated for both game versions

## 1.4.3 — Initial Public Release

_2026-12-24_

### Added

- **Missing-buff row**: scans your bags and shows consumables whose buff is not active, grouped side by side into Elixir, Flask, Food, Potion, Scroll, Weapon, and Custom sections with counts in each header
- **One-click use**: left-click an icon to use the item through secure action buttons; right-click an icon to hide that item
- **Custom items**: drop an item onto the row or the options window to add it as a Custom item; right-click a custom item in the options list to remove it
- **Well Fed rule**: any active "Well Fed" aura covers all stat foods so they leave the row until the aura is gone
- **Weapon stones**: sharpening stones and weightstones show only while a weapon has no temporary enchant and apply to the unenchanted weapon when clicked
- **BuffTap-style alerts**: 8 selectable game sounds, Master/SFX channel, 5–60 second minimum interval, 3 second silence after login, and alerts only when the missing set changes (never while dead, hidden, or resting)
- **Icon indications**: none, gold border, pulsing border, soft glow, and heartbeat glow
- **Edit Mode integration**: draggable element, grid snapping with red guide lines, mock-up content while editing, blue highlight box, hover glow with "Click to edit", yellow selected box, and an element settings window
- **Settings window**: per-item show/hide checkboxes, alert sound and channel controls, sound preview, indication and icon-size controls, X/Y position sliders, scale, lock position, hide in rest zones, and reset
- **Slash commands**: `/ccheck`, `/ccheck options` / `config`, `/ccheck reset`, `/ccheck move`, `/ccheck debug`, `/ccheck test`, `/ccheck alert`, `/ccheck interval`, `/ccheck channel`, `/ccheck sound`, `/ccheck effect`, and `/ccheck size`
- **Combat-safe and silent**: refreshes wait for combat to end, icons grey out while in combat, and the addon prints nothing on login or reload
