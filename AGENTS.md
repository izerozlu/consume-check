# AGENTS.md — ConsumeCheck

Starting point for agents working on this addon. Read this before changing code.

## Overall goal

ConsumeCheck is a World of Warcraft addon that shows the consumables in your bags
whose buff you do **not** have — potions, elixirs, flasks, food, scrolls, and
weapon stones — grouped by type, so you can rebuff with one click. It alerts like
the addon *BuffTap* (sound when missing items appear, visual indication on the
icons) and integrates with Blizzard's *Edit Mode* so the row behaves exactly like
a default UI element: draggable, grid-snapping, with an element settings window.

Target client: **WoW: Forever** (custom client, `## Interface: 16002, 16001`
for game versions 1.60.2 and 1.60.1). It mixes
old and new WoW APIs and may have a partial Edit Mode. All code must stay
defensive: API shims, type checks, and `pcall` around anything Blizzard-owned.

## Files

| Path | Purpose |
| --- | --- |
| `ConsumeCheck.toc` | Addon metadata. Loads only `ConsumeCheck.lua`. SavedVariables **per character**: `ConsumeCheckDB`. Bump `## Version` on behavior changes. |
| `ConsumeCheck.lua` | The entire addon (~4000 lines, single file by design). See code map below. |
| `Textures/Editmode/*.blp` | Blizzard's own Edit Mode nine-slice art, extracted from the client: `editmodeui`, `editmodeuivertical`, `editmodeuihighlightbackground` (blue wash), `editmodeuiselectedbackground` (yellow wash). Used for the selection/hover boxes so the element reads like a default one. **Shipped in the publish archive** because the game loads them. |
| `Textures/Fx/*.tga` | Original procedural animation sprites (`fx_ring`, `fx_glint`, `fx_mote`, `fx_streak`) for the use burst and removal dissolve, drawn additively on the non-secure effect layer. **Shipped in the publish archive** because the game loads them. |
| `assets/image.jpeg` | Addon icon for the GitHub/CurseForge project listing (1024x1024). Site asset only — never loaded by the game, excluded from the publish archive. |
| `build.mjs` | Dev tooling — bumps the version in the `.toc` and builds the publish archive (`node build.mjs`). Not shipped. |
| `ConsumeCheck.zip` | The publish archive — rebuilt before each release, always kept in this folder (git-ignored). |
| `README.md` | Repository landing page (GitHub). Not shipped. |
| `DESCRIPTION.md` | Project description source for the CurseForge page. Not shipped. |
| `CHANGELOG.md` | Release changelog — paste the matching section as release notes. Not shipped. |
| `AGENTS.md` | This file — repo/dev guidance. Not shipped. |

No runtime build step and no dependencies; the addon lives directly in the
client's `Interface/AddOns`, and the user applies changes with `/reload` in
game. Lua 5.1 / LuaJIT-compatible only. Publishing uses Node via `build.mjs`.

## Publishing

### 1. Bump the version

Use semantic versioning. Either edit `## Version:` in `ConsumeCheck.toc` by
hand, or pass the bump level to the build script in step 2 (`node build.mjs
minor`), which rewrites the same line. Write the matching `CHANGELOG.md` entry
by hand and keep the `.toc` version, changelog, and release tag consistent.

### 2. Build the archive

**Use the build script** (requires Node; run it from anywhere — paths resolve
relative to the addon folder):

```sh
node build.mjs               # bump patch (1.4.5 -> 1.4.6) and build
node build.mjs patch         # same as above
node build.mjs minor         # bump minor
node build.mjs major         # bump major
node build.mjs --to 1.4.5    # set an exact version (no bump)
node build.mjs --dry-run     # preview the version change, write nothing
```

It bumps `## Version:` in the `.toc`, rebuilds `ConsumeCheck.zip` from scratch,
and verifies the archive contains exactly the runtime files listed below under
a `ConsumeCheck/` folder, with the zipped `.toc` carrying the new version. A
failed check exits non-zero. Same-version runs (`--to` equal to the current
version) rebuild the archive without touching the `.toc`.

Manual fallback (equivalent zip rule, if Node is unavailable). From the
`AddOns` directory:

```sh
zip -r ConsumeCheck/ConsumeCheck.zip ConsumeCheck \
    -x "ConsumeCheck/ConsumeCheck.zip" \
    -x "ConsumeCheck/assets" \
    -x "ConsumeCheck/assets/*" \
    -x "ConsumeCheck/DESCRIPTION.md" \
    -x "ConsumeCheck/CHANGELOG.md" \
    -x "ConsumeCheck/AGENTS.md" \
    -x "ConsumeCheck/README.md" \
    -x "ConsumeCheck/build.mjs" \
    -x "ConsumeCheck/.git" \
    -x "ConsumeCheck/.git/*" \
    -x "ConsumeCheck/.gitignore" \
    -x "ConsumeCheck/.DS_Store" \
    -x "*.DS_Store"
```

The first exclusion is essential: rebuilding without it would nest the previous
zip inside the new one.

Rule of thumb for what goes in: **everything the game loads at runtime** — the
`.toc`, `.lua`, and the Edit Mode `.blp` textures. Branding/publish assets, dev
docs, and the build script stay out.

### 3. Verify before uploading

```sh
unzip -l ConsumeCheck/ConsumeCheck.zip
```

Expected contents:

```
ConsumeCheck/
ConsumeCheck/ConsumeCheck.toc
ConsumeCheck/ConsumeCheck.lua
ConsumeCheck/Textures/
ConsumeCheck/Textures/Editmode/
ConsumeCheck/Textures/Editmode/editmodeui.blp
ConsumeCheck/Textures/Editmode/editmodeuihighlightbackground.blp
ConsumeCheck/Textures/Editmode/editmodeuiselectedbackground.blp
ConsumeCheck/Textures/Editmode/editmodeuivertical.blp
ConsumeCheck/Textures/Fx/
ConsumeCheck/Textures/Fx/fx_glint.tga
ConsumeCheck/Textures/Fx/fx_mote.tga
ConsumeCheck/Textures/Fx/fx_ring.tga
ConsumeCheck/Textures/Fx/fx_streak.tga
```

Nothing else — no assets, docs, `AGENTS.md`, or build script.

### 4. Where to upload

- **CurseForge / WoWInterface**: upload the zip; use `DESCRIPTION.md` as the
  source for the project description (convert Markdown headings/bullets for the
  CurseForge editor) and paste the matching `CHANGELOG.md` section as the
  file's release notes. The site reads `## Interface:` from the `.toc`.
- **GitHub releases**: attach the same zip to a release named after the
  version.

### Site conventions

- CurseForge descriptions use BBCode or their editor — convert the Markdown in
  `DESCRIPTION.md` accordingly; do not paste raw `#` Markdown.
- Keep the key selling points in the description: Edit Mode integration,
  BuffTap-style alerts, the Well Fed rule, weapon stones, combat safety, and
  silent login.
- The project listing icon lives at `assets/image.jpeg` and is **not** loaded
  by the game, so it stays out of the archive; the `.toc` still uses Blizzard's
  stock `INV_Potion_01` in-game icon. If site assets (banner, screenshots) are
  added later, put them in `assets/`; they stay out of the archive unless the
  `.toc` starts loading one of them.
- Update `DESCRIPTION.md` whenever behavior changes, and keep the top
  `CHANGELOG.md` section consistent with `## Version:` and the release tag.

## Code map (ConsumeCheck.lua, in order)

- **API shims** — `GetNumSlots`, `GetItemInfoCompat`, etc. prefer `C_Container` /
  `C_Item` / `C_Spell` / `C_UnitAuras`, fall back to legacy globals.
- **Item classification** — `GetBuffSpell` (subclass first, item-name fallback for
  old generic consumable data), `HasDuration` (spell description must mention
  min/hour, so healing potions and drinks are excluded), `GetWeaponRequirement` /
  `GetWeaponSlots` / `GetWeaponSlotFor` (temporary weapon enchants matched to
  equipped weapon subclasses), `GetTrackInfo`,
  `GetItemCategory`, `CATEGORIES` (display order + header names).
- **`GetWeaponRequirement`** — weapon-stone IDs plus name fallback (**no classID
  filter**: stones can be Consumable or Trade Goods), bag scan uses
  `BAG_SCAN_MAX = max(NUM_BAG_SLOTS, 5)` with `GetBagSlotCount` pcall for extra
  bag/reagent slots on Forever clients.
- **`FindMissingItems`** — bag scan, dedupe, buff checks by spell ID *and* name,
  the Well-Fed rule, sorted by category then name.
- **`PrintDebugUnsafe`** — `/ccheck debug`: every bag consumable and why it shows.
- **Edit Mode integration** — `getGridSpacing` (read live, never cached),
  `centerOffsetFromAnchor`, `anchorOffsetFromCenter`, `anchorOffsetFromPoint`,
  `defaultAnchorOffsets`, `setAnchorPoint`, `snapAxis`, `snapToGrid`, `applyLayout`,
  anchor chooser in the settings window (`optionsFrame.AnchorButtons`,
  `updateAnchorButtons`),
  snap-guide overlay (`createSnapOverlay` / `updateSnapPreview`),
  sample content (`SAMPLE_SECTIONS`, `updateSampleContent` — 4 mock sections
  with 3/2/2/1 icons, mirroring live headers, spacing, insets, counts, and gold
  border; selection corners are mirrored per corner from the atlas),
  selection boxes (`EDIT_KITS`, `buildSelectionBox`), `updateDisplay`.
- **Alert system** — `ALERT_SOUNDS` (game sound kits only), `PlayAlert`
  (gated by switches, loading pause, min interval, missing-set change),
  `PreviewAlert`.
- **Icon buttons** — `GetButton` (SecureActionButtonTemplate + BackdropTemplate,
  bronze border, gold indication strips, pulse animations), `ApplyEffect` /
  `StopEffect`, `EFFECTS`, `SIZES`.
- **Use/removal animations** — `Anim` (wrapped in a function to keep its locals
  out of Lua's 200-local main chunk limit): non-secure `fxLayer` above the icons;
  `PlayUseBurst` (icon pop, rings, glint, sparks; combat-safe), `SpawnExitEffect`
  (icon shatters into nine spinning pieces plus ring, glint and rising embers),
  `StartLayoutAnimation` (entry/exit staging plus eased reflow of remaining
  icons and header labels), `CaptureLayoutState`, `CancelLayoutAnimation`,
  `StopAllAnimations`, `OnCombatStartAnimations` / `OnCombatEndAnimations`.
  `animationHoldingRect` keeps the anchor shown at its old size while the last
  item's exit effect plays. `db.animations` (default true) gates it; settings
  checkbox and `/ccheck anim` toggle it.
- **`RefreshUnsafe`** — the layout engine: groups missing items into sections,
  places headers + icons, sizes the frame, fires alerts, migrates old positions,
  and hands the old/new snapshot to `Anim.StartLayoutAnimation`.
  Wrapped by `Safe` as `Refresh`; `QueueRefresh` coalesces event storms (0.3 s).
- **Options window** — `CollectOptionItems`, `GetItemRow` / `GetHeaderRow`,
  `UpdateOptions` (list + dynamic width/height), `CreateOptions` (all controls),
  position sliders, `UpdateSliders`.
- **Edit Mode selection** — `openEditPanel`, `deselectElement`, `setEditMode`,
  `syncEditMode` (lazy hooks + polling), `enterEditModeAndSelect` (the
  `/ccheck options` route, modeled on the Lightning Shield addon).
- **Slash commands** — `/ccheck` (see the help line at the end of the handler).
- **Event frame** — `ADDON_LOADED` (db coercion/defaults), login/world events,
  combat regen, `BAG_UPDATE_DELAYED`, `GET_ITEM_INFO_RECEIVED`,
  `PLAYER_UPDATE_RESTING`, `UNIT_AURA`, `UNIT_INVENTORY_CHANGED`, plus a 15 s
  backup ticker (weapon enchants can expire with no event).

## Features

- Tracks buff consumables in bags; excludes items whose buff is active, hidden
  items (`db.ignored`), and (optionally) everything while in a rest zone.
- **Well Fed rule**: any "Well Fed" aura covers *all* stat foods (BuffTap's
  no-replacing-food rule), because every food grants its own spell ID.
- Weapon stones show only when an eligible weapon type is equipped without a
  temporary enchant (sharpening stones for bladed weapons, weightstones for
  blunt, special stones by their own restriction); clicking uses a
  `/use item:... /use <slot>` macro on the matching eligible weapon slot.
- Sections side by side with singular headers: **Elixir, Flask, Food, Potion,
  Scroll, Weapon, Custom** (counts appended, e.g. `Elixir (3)`). Each section's
  width = max(header label, icon row); the options window width follows its
  widest listed section (min 300 px, max screen − 40).
- Left-click uses an item (secure buttons); right-click hides it. Drop an item
  on the row or the options window to add it as **Custom**; right-click a custom
  item in the options list to remove it.
- Alerts: 8 selectable game sounds, Master/SFX channel, 5–60 s minimum interval,
  3 s silence after each load, ding only when the missing set *changes*, never
  while dead/hidden/resting. Icon indications: none / gold border / pulsing
  border / soft glow / heartbeat glow. Icon sizes 20–48 (slider snaps).
- Edit Mode: drag anytime it is open (even when locked), grid snapping with red
  guide lines, **only mock-up content shown while editing** (never real icons)
  mirroring the live section layout, blue highlight box → additive hover glow
  + "Click to edit" → yellow selected
  box with the element name. Settings window visible iff the element is
  selected; Escape closes it. `/ccheck options` opens Edit Mode and selects the
  element in one step.
- Animations: clicking a consumable plays a golden pop/ring/glint/spark burst
  immediately; when an item leaves, its icon shatters and dissolves into rising
  embers while remaining icons and headers slide into place with eased motion.
  Works with combat-safe layering (click burst on a non-secure effect layer;
  layout motion only out of combat). Toggle with the **Animations** checkbox in
  the settings window or `/ccheck anim`.
- Position controls: X/Y pixel sliders, scale 0.5–2, lock (outside Edit Mode
  only), hide in rest zones, reset.
- Combat-safe: secure buttons never touched in combat (refresh deferred to
  `PLAYER_REGEN_ENABLED`), icons greyed but visible, Edit Mode treated as closed.
- **Silent load**: no chat messages on startup. Errors still print (the game
  hides Lua errors; `Safe` surfaces them).

## Decisions and invariants (do not break these)

User-driven decisions, in order they were made:

1. Section widths are dynamic per section content. A past bug measured the icon
   row in **absolute** coordinates, inflating every section after the first —
   always measure relative to the section's own start (`iconX - x`).
2. Gold indication border strips are **1 px** thick (were 2), inset 3 px
   (`BORDER_INSET`). Bronze outer border is Blizzard's tooltip art
   (`edgeSize = 10`, insets 2).
3. Section headers are **singular**; "Weapon" (not "Weapon stones"); "Custom"
   (not "Added items"). Names live only in `CATEGORIES`.
4. Edit Mode shows **only mock-ups** matching the live section layout; real
   icons and headers are hidden while editing and restored on exit, including
   the real frame size (`realWidth` / `realHeight` — the frame must not stay at
   sample dimensions). Selection/hover boxes sit at a higher frame level than
   the sample frames so their wash and label render **above** the mock icons,
   but are mouse-disabled. The box is expanded by `EDIT_BORDER_PADDING` (6 px)
   because Blizzard's 16 px nine-slice pieces contain 6 px of transparent
   padding before the visible border line, so the line renders **flush with the
   anchor** while the center wash is inset back to the element bounds.
   Leaving Edit Mode must immediately re-enable the real buttons' mouse (not
   just show them). The mock and live rows share the same **left edge**: the
   frame is anchored at `LEFT` and width changes grow to the right.
5. No initial chat messages on load.

Engineering invariants:

- **Stored anchor defaults to `LEFT` but is user-selectable (`LEFT`, `CENTER`,
  `RIGHT`)** via the **Anchor: Left / Center / Right** row inside the
  Consume Check settings window (`optionsFrame.AnchorButtons`, `setAnchorPoint`,
  `updateAnchorButtons`). Offsets (`db.x`, `db.y`) are relative to that chosen
  point. Switching anchor preserves the current on-screen rectangle through
  `centerOffsetFromAnchor` / `anchorOffsetFromCenter`, so future width changes
  grow right (Left), both ways (Center), or left (Right). WoW's `StartMoving`
  rewrites the anchor point; convert on save (`snapToGrid`, drag stop). Legacy
  `db.position`/`CENTER` saves migrate to `LEFT` **only after the 3 s loading
  hold** (`LAYOUT_VERSION`, `alertHoldUntil`, retry via
  `C_Timer.After(3.2, QueueRefresh)`), because right after login the row can be
  transiently wider than settled and would bake a far-left edge into `db.x`.
  Saves already at `LEFT` without `layoutVersion == 2` (the 1.4.13 bad
  migration) are recentered once with `anchorOffsetFromCenter`.
- Grid spacing is an Edit Mode user setting: read it live on every use, never
  cache; hard fallback 64. Snap picks whichever of left/center/right edge is
  closest to a grid line (Blizzard's magnetism, 8 px range).
- Overlay/edge textures use **same-side anchors** (e.g. TOPLEFT + BOTTOMLEFT) so
  thickness comes from `SetWidth`/`SetHeight`; opposite-corner anchors stretch
  and collapse textures to zero. WoW's positive Y is **up**: the horizontal
  guide offset is `lineY - parentH/2`.
- Everything touching `_G.EditModeManagerFrame` is type-checked + `pcall`ed;
  the addon must work where Edit Mode is missing or partial. Hooks are lazy and
  idempotent; state is also polled (`editModeIsOpen`) to catch Edit Mode opened
  before the hooks existed.
- Secure button attributes change only out of combat; in combat set
  `pendingRefresh` and retry on regen. Combat forcibly closes Edit Mode state.
- Animations never touch secure button frame attributes. The click burst and
  exit visuals live on the mouse-disabled `fxLayer`; layout motion (reflow,
  entrance/exit fades, secure `SetPoint`/`SetAlpha`) only runs out of combat.
  Entering combat stops effects and marks any interrupted layout for a refresh
  on `PLAYER_REGEN_ENABLED`; entering Edit Mode stops animations and snaps.
  Keep `db.animations == false` snapping instantly and skipping exits.
- `Anim` lives in an anonymous function because the main chunk sits near Lua's
  200-local limit; add new helper locals inside that closure, not at top level.
- `db` values are coerced to valid defaults on load, never trusted; legacy
  fields migrate (`db.pulse` → `db.indication`, `db.position` → CENTER).
- Sounds resolve through the client's `SOUNDKIT` table with a Ding (12867)
  fallback; previews ignore the interval gate.
- Refreshes are coalesced (`QueueRefresh`, 0.3 s) because bag/aura events fire
  in storms.

## Working conventions

- Keep the single-file structure and the existing comment style: comments
  explain *why* (client quirks, past bugs), not just what.
- Match surrounding naming: `PascalCase` functions, `camelCase` locals,
  `UPPER_SNAKE` constants.
There is no automated test suite. Verify changes in-game with `/reload`,
`/ccheck`, and `/ccheck debug`. A Lua syntax check (for example `luajit -bl
ConsumeCheck.lua >/dev/null`) is useful if available.
- Bump `## Version` in the toc for user-visible changes.
- Never print on load; chat output only for user actions and errors.