# AGENTS.md

Guide for coding agents working in this repo.

## Purpose and bounds

A personal trainer menu mod for single-player BeamNG.drive, written in Lua, for the owner's own local use. It is not released or distributed. Out of scope: anything for multiplayer (for example BeamMP servers) and anything that hides the mod from other software.

## Layout

`mod/` is the mod root. It maps to the game's virtual filesystem: `mod/lua/ge/extensions/...` is `/lua/ge/extensions/...` in game.

- `mod/lua/ge/extensions/beamnglfun/menu.lua`: extension `beamnglfun_menu`. Draws the menu through `arc` in `onUpdate` (sidebar pages Car, Drive, GPS, World, Spawn, Keys), runs the autopilot with police avoidance, track recorder, world and spawn tools, rebinds keys, draws the ESP overlay, scores tricks, and pushes the car modifier state to the player vehicle. Exposes `toggle`, `toggleAutopilot`, `toggleEsp`, the callbacks `onAutopilotReleased` and `onTrick` that vehicle Lua calls, and the BeamNG.Earth hook `onBeamNGEarthRouteArrived`. The file is close to LuaJIT's limit of 200 locals per function (the chunk counts): put new feature logic in its own module, as `earth.lua` does, or group constants in a table.
- `mod/lua/ge/extensions/beamnglfun/earth.lua`: BeamNG.Earth adapter, required as `ge/extensions/beamnglfun/earth`. Not an extension. Uses the public `beamngEarth_api` (major version 1) for position, GPS route, and teleport, and the modules behind BeamNG.Earth's own map buttons for what the API lacks: `beamngEarth/gps` (`setAutodrive`, `autodrive`, `retryAutodrive`, and the `AUTO_AGGRESSION` and `speedOverride` fields it reads for each AI path) and `beamngEarth/places` (`parseLatLon`). Read them from `package.loaded`; every function returns nil or false when they are missing.
- `mod/lua/ge/extensions/beamnglfun/arc.lua`: Arc-styled widget layer over `ui_imgui` (compact rose dark theme), required as `ge/extensions/beamnglfun/arc`. Not an extension.
- `mod/lua/vehicle/extensions/beamnglfun/car.lua`: vehicle extension `beamnglfun_car`, loaded on demand by the menu. Applies invincibility, power, grip, ghost, infinite fuel, flight, and trick tracking through `setState(state)`; `setLift(direction, value)` is called by the fly up/down actions; `watchTakeover(isWatching, shouldIgnoreAiStop)` hands control back from the AI on driver input, and reports an AI that stopped by itself unless game engine Lua feeds it (BeamNG.Earth's autodrive).
- `mod/scripts/beamnglfun/modScript.lua`: autoload; sets manual unload mode and loads `beamnglfun_menu`.
- `mod/lua/ge/extensions/core/input/actions/beamnglfun.json`: input actions `beamnglfun_toggleMenu`, `beamnglfun_flyUp`, `beamnglfun_flyDown`, `beamnglfun_autopilot`, `beamnglfun_esp`.
- `mod/settings/inputmaps/keyboard_beamnglfun.json`: default keys (Shift+F1, Page Up, Page Down, Shift+F3, Shift+F4).
- `mod/art/sound/beamnglfun/thps.ogg`: trick landing sound. Local only, ignored by git; see the README for converting it.
- `scripts/install.sh`: install, uninstall and zip.
- `tests/`: plain-luajit specs (`*_spec.lua`), `mock_imgui.lua` (strict, nesting-aware ImGui mock), `game_stub.lua` (fake game engine globals), the bash installer spec `install_spec.sh`, and `run.sh`.

## Commands

Run from the repo root. All of these must pass before a change is done.

- `bash tests/run.sh`: every spec.
- `luajit tests/<name>_spec.lua`: one spec.
- `shellcheck scripts/install.sh tests/run.sh tests/install_spec.sh`
- `scripts/install.sh` (same as `--copy`): copy `mod/` to `<user folder>/mods/unpacked/beamngl_fun`.
- `scripts/install.sh --link`: symlink instead of copying. Do not use it here (see Runtime facts).
- `scripts/install.sh --uninstall`: remove the copy or link this checkout made.
- `scripts/install.sh --zip`: build `dist/beamngl_fun.zip`.

The user folder is `$BEAMNG_USER_DIR`, default `~/.local/share/BeamNG/BeamNG.drive/current`.

## Runtime facts

- Target game version is 0.40.6, native Linux build, launched through Steam inside the Steam Linux Runtime container. Game Lua sources are in `~/.local/share/Steam/steamapps/common/BeamNG.drive/lua/`. The user folder is `~/.local/share/BeamNG/BeamNG.drive/current/`.
- The container cannot see paths outside what Steam exposes (the repo may live on another disk). A symlinked unpacked mod then dangles, and the game deletes it at startup as an empty directory. Install by copy (the default). After editing, re-run `scripts/install.sh`, then press Ctrl+L in game to reload Lua.
- A zip copied into `<user folder>/mods/` while the game runs is mounted automatically. Replacing a zip the game already mounted leaves a stale mount; disable and enable the mod in the Mods menu, or restart. Do not keep the unpacked copy and the zip at once: the mod manager deletes a zip that has an unpacked version.
- The copy marker `.beamngl_fun_copy` stores the installing checkout's `mod` path. An install made from one checkout or git worktree must be removed with `--uninstall` from that same checkout before another checkout can install.
- Shift+F1 toggles the menu (rebindable on the Keys page). From the console: `beamnglfun_menu.toggle()`.
- The game has an opt-in MCP server (Options > Gameplay > Enable MCP server, `lua/ge/extensions/mcp/server.lua`) on 127.0.0.1:29292. Its `run_lua` and `run_lua_vehicle` tools are the fastest way to verify engine behavior in the running game. Turn it off again when done.
- FMOD cannot load Opus files ("failed to load ... through FMOD" in the log). Ship sounds as Ogg Vorbis.
- The AI turns itself off when the nearest road is too far (`lua/vehicle/ai.lua` warningAIDisabled). Test autopilot features on a car placed on a road.
- `extensions.load` does not replace a vehicle extension that is already loaded, so vehicles spawned before a redeploy keep the old `car.lua` until they are reloaded.
- The game stops updating while its window is on a hidden workspace, so log output and Lua do not advance in the background.
- The MCP `run_lua` sandbox rejects `debug.setupvalue`, so it cannot switch the menu page; select pages by hand.
- BeamNG.Earth (TecnaGamer/BeamNG.Earth, unpacked at `<user folder>/mods/unpacked/beamng_earth`) moves the world origin while you drive (rebase), so the game coordinates of a real-world point change. Never cache them: convert with `beamngEarth_api.toGame` when needed, or let its GPS autodrive do the routing.
- Police: `gameplay_traffic.getTrafficData()[id].roleName == "police"` (`lua/ge/extensions/gameplay/police.lua` isVehicleInPursuit). The player's own car also has a traffic entry. The stock AI's `flee` mode runs from the vehicle set with `ai.setTargetObjectID` (`lua/vehicle/ai.lua` fleePlan).

## Rules for game-facing code

- Never trust memory for BeamNG APIs. Confirm every engine function, hook name and JSON format in the game Lua sources above, and cite `file:line` in the change description. The API changes between versions.
- Use only `ui_imgui` names that exist in the game binding (`lua/common/extensions/ui/imgui*.lua`). The strict mock enforces this in the specs: add a name to `tests/mock_imgui.lua` only after finding it in the binding.
- Draw the menu through `arc`; call `ui_imgui` directly from `menu.lua` only for its state pointers and key input. Widgets take the menu's own pointers and edit them in place. Default font only. The ESP overlay is world drawing (`debugDrawer`), not menu UI. Public functions:
  - `arc.window(title, openPtr, layout, bodyFn, ...)` draws a themed window when `openPtr[0]` is true. It unwinds scopes and styles from setup through cleanup and re-raises draw or cleanup errors. `layout` is `{pages, collapsed}`.
  - `arc.sidebar(items, page, collapsedPtr)` returns `page, visible, nextPage` and draws sidebar rows from `{id, label, icon}` items beside the padded content child. An unknown `page` falls back to the first item. Draw `page` this frame and use `nextPage` on the next frame.
  - `arc.header(title)`: page title bar.
  - `arc.card(title, bodyFn, ...)`: titled rounded surface around `bodyFn(...)`.
  - `arc.toggle(label, boolPtr)` -> `changed`: checkbox row.
  - `arc.slider(label, floatPtr, min, max, fmt)` -> `changed, released`: slider row; send values on `released`.
  - `arc.input(label, charArray, size)` -> `changed`: text input row filling the card width.
  - `arc.button(label)` -> `clicked`: button sized to its label. `arc.sameLine()`: next widget on the same row.
  - `arc.text(str, muted)`: wrapped `TextUnformatted` line, muted color when `muted` is true.
  - `arc.list(id, width, height, bodyFn)`: bordered scrolling child; `width` nil fills the card. `arc.selectable(label, selected)` -> `clicked`: one list row.
  - `arc.availWidth()`: width left in the row inside the card padding. `arc.theme`, `arc.icons`, `arc.pushStyle()`, `arc.popStyle()`: theme tokens, page glyphs (`menu`, `car`, `drive`, `gps`, `world`, `spawn`, `keys`) and style stacks. `arc._measure()` and `arc._depth()` are for specs.
- The sidebar collapses to an icon bar with its top row; the state lives in `menu.lua` for the session and is never saved.
- Window size: each page in `PAGES` declares its widest rows (`rows`) and height (`lines`, `fixed`); `arc.window` derives the minimum, first-use default and maximum (1.6x default) from them, inside the display. Update them when a page gains a wider or taller row; `menu_spec.lua` fails otherwise.
- Widget IDs derive from labels (row widgets use `'##' .. label`). Both `##id` and `###id` hide the suffix. `##id` includes the visible label in the ID, while `###id` keeps the ID stable when the visible label changes.
- Every new scope-opening code path in `arc.lua` (child, group, ID, tooltip, style push, text wrap, draw-list channels) registers with the unwind stack (`opened`/`closed`).
- Draw dynamic strings with `TextUnformatted` semantics (`arc.text`); `Text` is printf-formatted.
- `menu.lua` reads `ui_imgui` when it loads; every other game global is read at call time. Specs install the mock and `game_stub.lua` before `dofile`.
- Catch errors in per-frame code, log them once with `log('E', ...)`, and do not let them repeat every frame (see `drawGuarded` in `menu.lua`).
- Vehicle-side state is lost on vehicle reload and partly reset by a physics reset. `car.lua` re-applies on the frame after `onReset`; the menu re-sends state on `onVehicleSpawned` and `onVehicleSwitched`.

## Tests

- Every new module gets `tests/<name>_spec.lua`. It sets `package.path` itself, runs from the repo root under plain `luajit` with `tests/mock_imgui.lua` and stubs for game globals, prints one `PASS` line per case, and exits non-zero on failure.
- Mock interface: `mock.install()`, `mock.reset()`, `mock.counts`, `mock.calls`, `mock.script(fnName, result)`, `mock.scriptLabel(fnName, label, result)`, `mock.flip`, `mock.setTo(v)`, `mock.press(keyName, modifiers)`, `mock.balanced()` (nested window, child, group, combo, tooltip, ID, channel and text wrap scopes plus counted style color and var stacks; reports the first violation). An `ui_imgui` name the mock does not define raises an error. Add new names to the mock when the menu or `arc` needs them.
- A case that cannot run prints `SKIP`, never `PASS`.
- Specs and scripts must never touch the real BeamNG user folder. Use temp directories and `BEAMNG_USER_DIR`.

## In-game verification

Specs do not prove rendering or engine behavior. After a UI or engine-facing change, install, press Ctrl+L, and check in the running game:

1. `beamng.log` in the user folder shows the mod mounted with no errors.
2. Shift+F1 opens the menu.
3. The changed page renders and its controls act.

Report anything not checked in game as unverified.

## Code style

- Keep it small and direct. No class systems, wrappers or options nobody asked for.
- Comment only a non-obvious why, in one line. Mark a known shortcut as `-- shortcut: <the limit>, <when to upgrade>`.
- Shell scripts are bash with `set -euo pipefail`. Quote every path. Delete nothing without an ownership check in the same run.

## Git

Write plain imperative commit messages. Put no AI or tool attribution lines in commits or PR text. Do not commit `dist/`.
