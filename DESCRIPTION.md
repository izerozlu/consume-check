# Consume Check

**Your missing buffs, ready to click — without digging through your bags.**

ConsumeCheck is a World of Warcraft addon for the **WoW: Forever** client (versions 1.60.2 and 1.60.1). It scans your bags and shows only the potions, elixirs, flasks, food, scrolls, and weapon stones whose buff you do **not** currently have. They sit in a compact row, grouped by type, so rebuffing takes one click instead of a scavenger hunt.

## What You Get

- **A live missing-buff row** — consumables disappear as soon as their buff is active and come back when it wears off.
- **Sections at a glance** — Elixir, Flask, Food, Potion, Scroll, Weapon, and Custom columns, each with a count in its header.
- **Click to use** — left-click an icon to use the item, with secure action buttons, stack counts on the icon, and a quick golden burst; when the item leaves the row its icon shatters into embers while the remaining icons slide into place.
- **Right-click to hide** — hide an item you never want to see; bring it back from the settings window.
- **Custom items** — drop any item from your bags onto the row or the settings window to track it under Custom.

## Why You'll Like It

- **Well Fed aware** — any active "Well Fed" aura covers all stat foods, so you won't be nagged to eat again.
- **Weapon stones that make sense** — sharpening stones show only for an eligible unenchanted bladed weapon, weightstones only for a blunt weapon, and clicking applies the stone to the matching weapon slot.
- **Looks and feels like the default UI** — full Edit Mode integration with mock-up content matching the live layout, grid snapping, red snap guides, selection highlights, and an element settings window.
- **BuffTap-style alerts** — an optional sound when missing items appear and a visual indication on each icon: gold border, pulsing border, soft glow, or heartbeat glow.
- **Quiet where it should be** — 8 game sounds on the Master or SFX channel, a configurable 5–60 second minimum interval, a 3 second silence after login, and no sounds while dead or hidden. Hide the row in rest zones if you prefer a clean inn screen.
- **Combat-safe** — the addon never touches secure buttons in combat; updates wait until combat ends and icons grey out while you fight. The click burst uses a non-secure effect layer, so it still plays in combat.
- **Silent login** — no chat spam when you log in or reload.
- **No dependencies** — a single Lua file with no Ace or external libraries.

## Edit Mode & Settings

Open Edit Mode and click the Consume Check row, or run `/ccheck options` to jump straight to it. The settings window lets you:

- Show or hide each tracked item with a checkbox
- Cycle the alert sound and preview it with **Test sound**
- Toggle alert sounds, choose **Master** or **SFX**, and set the minimum interval
- Pick the icon indication and icon size (20–48 px), and toggle animations (on by default)
- Position the row with X/Y sliders or drag it in Edit Mode; adjust scale (0.5–2.0)
- Lock the position, hide the row in rest zones, or reset its position and scale
- Right-click a custom item in the list to remove it

## Commands

All commands use `/ccheck`:

- `/ccheck` — show or hide the row
- `/ccheck options` or `/ccheck config` — open Edit Mode and select the element's settings window
- `/ccheck reset` — show hidden items again
- `/ccheck move` — move the row back to its default position
- `/ccheck debug` — list every consumable in your bags and explain why it is shown or not
- `/ccheck test` — preview the alert sound
- `/ccheck alert` — toggle alert sounds
- `/ccheck anim` — toggle use/removal animations
- `/ccheck interval <5-60>` — set the minimum seconds between alert sounds
- `/ccheck channel <Master|SFX>` — choose the sound channel
- `/ccheck sound [name]` — list sounds or pick one (`ding`, `ready`, `raid`, `click`, `whisper`, `alarm1`, `alarm3`, `quest`)
- `/ccheck effect [name]` — list indications or pick one (`none`, `border`, `borderpulse`, `glow`, `pulse`)
- `/ccheck size <20-48>` — set the icon size (snaps to the nearest supported size)

## Compatibility

Built for the **WoW: Forever** client (versions 1.60.2 and 1.60.1; `Interface: 16002 / 16001`), with defensive fallbacks for its mix of old and new APIs. No other addons are required. Settings are saved per character. If Edit Mode is missing or partial on your client, the row keeps working and `/ccheck options` tells you whether the settings window can open.
