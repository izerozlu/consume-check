# Consume Check

**See the consumables in your bags whose buff you're missing — and rebuff with one click.**

ConsumeCheck is a World of Warcraft addon for the **WoW: Forever** client (versions 1.60.2 and 1.60.1; `Interface: 16002, 16001`). It watches your bags and shows only the potions, elixirs, flasks, food, scrolls, and weapon stones whose buff you do **not** currently have, grouped by type so you can rebuff without digging through your inventory.

## Features

### Missing Buffs, One Row

- Scans your bags and shows tracked consumables whose buff is not active
- Groups items side by side into **Elixir**, **Flask**, **Food**, **Potion**, **Scroll**, **Weapon**, and **Custom** sections, with a count in each header
- **Left-click** an icon to use the item (secure action buttons) with a quick golden burst; when the item leaves the row its icon shatters into embers and the remaining icons slide into place
- **Right-click** an icon to hide it from the row
- **Drop** an item on the row or the options window to add it as a **Custom** item
- Stacks show their count on the icon, and clicking still uses the item normally

### Smart Rules

- **Well Fed rule**: any active "Well Fed" aura covers all stat foods, so food disappears from the row once you're fed
- **Weapon stones** match your equipped weapons: sharpening stones show only for an eligible unenchanted bladed weapon, weightstones only for a blunt weapon, and clicking applies the stone to the matching slot
- Drinks and healing/mana potions are ignored because they don't grant a lasting buff
- Works with both modern `C_*` APIs and the legacy globals used by the Forever client

### BuffTap-Style Alerts

- **Alert sound** when the set of missing items appears or changes — not on every refresh
- **8 selectable game sounds**: `ding`, `ready`, `raid`, `click`, `whisper`, `alarm1`, `alarm3`, `quest`
- **5 icon indications**: `none`, `border`, `borderpulse`, `glow`, `pulse`
- **Master** or **SFX** sound channel
- Configurable **5–60 second** minimum interval between sounds
- **3 second silence** after login/reload so the first scan doesn't ding in your ears
- Never sounds while dead, hidden, or (when enabled) resting in an inn or city

### Built for Edit Mode

- The row behaves like a default Edit Mode element: drag it, and it snaps to the same guidance grid with red snap lines
- Shows **only mock-up content** while Edit Mode is open, never real item icons — laid out like the live row, with section headers, counts, and borders
- The settings window includes an **Anchor** row, so you can choose **Left** (grows right), **Center** (grows both ways), or **Right** (grows left)
- Blue highlight box when unselected, hover glow with "Click to edit", and a yellow selected box with the element name
- Its settings window opens only while the element is selected; Escape closes it
- `/ccheck options` opens Edit Mode and selects the element in one step
- Works even when the client's Edit Mode is partial: all Blizzard Edit Mode calls are guarded

### Full Control

- **Show/hide individual items** with a checkbox in the options list
- **Alerts**: toggle the sound, cycle sounds, test the current sound, pick the channel, and choose the icon indication
- **Icon size**: 20–48 px, snapped to 20 / 24 / 28 / 32 / 36 / 40 / 48
- **Animations**: toggle the use/removal effects (on by default)
- **Position**: user-selectable Left/Center/Right anchor that grows from the chosen edge as content changes, with X/Y sliders, drag in Edit Mode, or reset to default (legacy saved positions convert once the login UI settles)
- **Scale**: 0.5–2.0
- **Lock position** (outside Edit Mode only)
- **Hide in rest zones** (inns and major cities)
- **Custom items**: right-click a custom item in the options list to remove it
- **Reset** restores position, scale, and lock settings
- Settings are saved per character in `ConsumeCheckDB`

### Safe by Design

- **Combat-safe**: secure button attributes are never changed in combat; refreshes wait for combat to end, and icons are greyed out while you fight. The click burst uses a non-secure effect layer, so it still plays in combat
- **Silent login**: no chat messages on load; chat output only happens for your actions and errors
- **Defensive**: every Blizzard-owned API and Edit Mode hook is type-checked or `pcall`-guarded
- **Single-file addon** with no dependencies — no Ace, no libraries, no build step required to use it

## Requirements

- The **WoW: Forever** client (versions 1.60.2 and 1.60.1; `Interface: 16002, 16001`)
- No other addons required

## Installation

1. Copy the `ConsumeCheck` folder into `Interface/AddOns`, or extract `ConsumeCheck.zip` there.
2. Enable **Consume Check** in the in-game addon list and `/reload`.
3. Open Edit Mode and click the row, or run `/ccheck options`, to configure it.

## Commands

All chat commands use `/ccheck`. Everything can also be changed from the Edit Mode settings window.

| Command | Description |
| --- | --- |
| `/ccheck` | Show or hide the row. |
| `/ccheck options` or `/ccheck config` | Open Edit Mode and select the element's settings window. |
| `/ccheck reset` | Show all items you previously hid again. |
| `/ccheck move` | Move the element back to its default position. |
| `/ccheck debug` | List every consumable in your bags and explain why it is shown or not. |
| `/ccheck test` | Preview the current alert sound. |
| `/ccheck alert` | Toggle alert sounds on or off. |
| `/ccheck anim` | Toggle use/removal animations on or off. |
| `/ccheck interval <5-60>` | Set the minimum seconds between alert sounds. |
| `/ccheck channel <Master\|SFX>` | Choose the sound channel. |
| `/ccheck sound [name]` | List sounds, or pick one: `ding`, `ready`, `raid`, `click`, `whisper`, `alarm1`, `alarm3`, `quest`. |
| `/ccheck effect [name]` | List indications, or pick one: `none`, `border`, `borderpulse`, `glow`, `pulse`. |
| `/ccheck size <20-48>` | Set the icon size (snaps to the nearest supported size). |

## Files

| Path | Purpose |
| --- | --- |
| `ConsumeCheck.toc` | Addon manifest (`Interface: 16002, 16001`, version, icon, per-character SavedVariables). |
| `ConsumeCheck.lua` | All addon code in a single file. |
| `Textures/Editmode/*.blp` | Blizzard Edit Mode nine-slice textures used for the selection and hover boxes. |
| `Textures/Fx/*.tga` | Original animation sprites for the use burst and removal dissolve. |
| `assets/image.jpeg` | Project listing icon for GitHub/CurseForge (not loaded by the game). |
| `AGENTS.md` | Development guide, invariants, and publishing rules. |
| `build.mjs` | Version bump and publish archive builder. |
| `ConsumeCheck.zip` | Publish archive containing only runtime files (git-ignored). |
| `README.md` | Repository landing page. |
| `DESCRIPTION.md` | CurseForge project description source. |
| `CHANGELOG.md` | Release changelog. |

## Development

There is no automated test suite; verify changes in-game with `/reload` and
`/ccheck debug`.

Build the publish archive (requires Node):

```sh
node build.mjs               # bump patch and build
node build.mjs minor         # bump minor
node build.mjs major         # bump major
node build.mjs --to 1.4.5    # set an exact version
node build.mjs --dry-run     # preview the version change
```

The script bumps `## Version:` in the `.toc`, rebuilds `ConsumeCheck.zip` from scratch, and verifies the archive contains only `ConsumeCheck.toc`, `ConsumeCheck.lua`, the four files under `Textures/Editmode/`, and the four files under `Textures/Fx/` inside a `ConsumeCheck/` folder. Assets, docs, the build script, git metadata, and the previous archive stay out.
