# AGENTS.md

Guide for coding agents working in this repo.

## Purpose and bounds

A personal trainer menu mod for single-player BeamNG.drive, written in Lua, for the owner's own local use. It is not released or distributed. Out of scope: anything for multiplayer (for example BeamMP servers) and anything that hides the mod from other software.

## Layout

`mod/` is the mod root. It maps to the game's virtual filesystem: `mod/lua/ge/extensions/...` is `/lua/ge/extensions/...` in game.

- `mod/lua/ge/extensions/beamnglfun/menu.lua`: extension `beamnglfun_menu`. Draws the menu through `arc` in `onUpdate` (sidebar pages Car, Drive, GPS, World, Fun, Spawn, Keys; the Live card sits on Car after the core controls), owns the menu pointers for the autopilot settings, the track recorder, world and spawn tools, key rebinding, the ESP overlay, trick scoring, and the car modifier state it pushes to the player vehicle. Exposes `toggle`, `toggleAutopilot`, `toggleEsp`, `setGrab`, `throwGrabbed`, `jump`, the callbacks `onAutopilotReleased` and `onTrick` that vehicle Lua calls, and the BeamNG.Earth hook `onBeamNGEarthRouteArrived`. `onExtensionUnloaded` drops the helper modules from `package.loaded` so a reload gets their new code. The file is close to LuaJIT's limit of 200 locals per function (the chunk counts): put new feature logic in its own module, or group constants in a table (`ROWS`, `MODE_ROWS`).
- `mod/lua/ge/extensions/beamnglfun/autopilot.lua`: the autopilot core, required as `ge/extensions/beamnglfun/autopilot`. Not an extension. `settings` (edited by the menu, then `applySettings()`), `settingsCommand`, `engage(label, build, kind, destination)`, `stop`, `toggle`, `update(dtReal, dtSim)`, `state()`, police helpers, `postedLimit(pos)`, and BeamNG.Earth takeover through `earth.overridePaths`. Police: near and no pursuit keeps the posted limit; a pursuit (`traffic[player].pursuit.mode > 0`) drives the route flat out (`RUN_COMMAND`), or flees without a destination; busted (-1) stops. Stuck: below 1.5 m/s for 12 s of simulated time, or under 10 m of net movement over 15 s (6 s in a pursuit, which catches wheel spin and rocking), outside the first 5 s the AI needs to get going. Outside a pursuit two driven escapes (`detour.lua` reverse, and a drive back to the road when the car is more than 6 m past the nearest road's edge for 3 s) come before the vehicle's `recovery.startRecovering()` rewind, and `spawn.teleportToLastRoad` follows when the car is stuck again within a minute. During a pursuit never a teleport, only `detour.lua` paths (around vehicles across the lane, an 8 m reverse, or the drive back to the road) driven by `ai.startFollowing` with loop type `'none'` (scriptai resets the car to the first point for `'alwaysReset'`). Under 50 m driven since the autopilot started (a teleport resets it) a stuck car only gets its AI restarted, since the rewind replays history from before the teleport. Overtaking is `ai.setRacing(true)` (ai.lua `M.setRacing`, read as `opt.racing` only in the manual mode branch, ai.lua:5371, and by the path trimming, ai.lua:5681, which it turns off). Crash anticipation (`hazard.lua`, every 0.1 s outside a recovery) caps the speed with `setSpeedMode('limit')` and appends the same command to BeamNG.Earth paths, and `updateSpeed` skips while it holds. In a pursuit it ignores police cars. scriptai.lua sends its brake through `input.event` without a source, so it lands in `input.lastInputs["local"]`; `car.lua` follows it as the takeover baseline while `ai.mode == "script"`.
- `mod/lua/ge/extensions/beamnglfun/hud.lua`: screen overlays on the ImGui background draw list (`GetBackgroundDrawList1`): arrows to off-screen vehicles, using the editor's projection (vertical field of view from `core_camera.getFovRad`), and the speed limit sign.
- `mod/lua/ge/extensions/beamnglfun/grab.lua`: long-range grabber. Picks the vehicle closest to the camera aim within 15 degrees at any distance, pulls it to 14 m in front of the camera, and throws it with `applyClusterVelocityScaleAdd(refNode, scale, x, y, z)`, which sets the whole vehicle's velocity to velocity * scale + (x, y, z) (verified in game: scale 0 replaces it).
- `mod/lua/ge/extensions/beamnglfun/earth.lua`: BeamNG.Earth adapter, required as `ge/extensions/beamnglfun/earth`. Not an extension. Uses the public `beamngEarth_api` (major version 1) for position, GPS route, and teleport, and the modules behind BeamNG.Earth's own map buttons for what the API lacks: `beamngEarth/gps` (`setAutodrive`, `autodrive`, and `aiCommand`, which `overridePaths` wraps so every AI path gets the menu settings appended; `restorePaths` undoes it) and `beamngEarth/places` (`parseLatLon`). Read them from `package.loaded`; every function returns nil or false when they are missing.
- `mod/lua/ge/extensions/beamnglfun/arc.lua`: Arc-styled widget layer over `ui_imgui` (compact rose dark theme, composition of Arc UI's `arc/examples/fidelity.rs`), required as `ge/extensions/beamnglfun/arc`. Not an extension.
- `mod/lua/ge/extensions/beamnglfun/fun.lua`: the Fun page (weather, day cycle, time effects, traffic, car chaos), required as `ge/extensions/beamnglfun/fun`. Not an extension.
- `mod/lua/vehicle/extensions/beamnglfun/car.lua`: vehicle extension `beamnglfun_car`, loaded on demand by the menu. Applies invincibility, power, grip, ghost, infinite fuel, flight, and trick tracking through `setState(state)`; `setLift(direction, value)` is called by the fly up/down actions; `watchTakeover(isWatching, shouldIgnoreAiStop)` hands control back from the AI on driver input, reports an AI that stopped by itself unless game engine Lua feeds it (BeamNG.Earth's autodrive), and while watching skips `controller.mainController.setGearboxMode` calls for the mode already set (each call posts a "shifter mode changed" message, and ai.lua calls it on every state change). While watching in Roam (`ai.mode == "random"`) it extends the AI's `currentRoute.path` in place with `mapData:getRandomPath` so 850 m of path stay ahead (except before a dead end, which is retried only after the car passes a node or the map changes): ai.lua random mode otherwise brakes for the end of its ~300 m random path (ai.lua:3750, 5300). The AI runs before vehicle extensions (vehicle/main.lua:94, 99), so for a fresh route (start, new map) it also wraps the shared Graphpath class's `getRandomPath` while watching; the wrapper acts only on the watched random AI's `mapmgr.mapData` and is removed when the watch ends, on takeover, and in `onExtensionUnloaded`. In Roam it holds ai.lua's `opt.racing` at nil (read as off) so ai.lua trims the driven path (ai.lua:5681), and gives racing back outside random mode or when the watch ends.
- `mod/scripts/beamnglfun/modScript.lua`: autoload; sets manual unload mode and loads `beamnglfun_menu`.
- `mod/lua/ge/extensions/core/input/actions/beamnglfun.json`: input actions `beamnglfun_toggleMenu`, `beamnglfun_flyUp`, `beamnglfun_flyDown`, `beamnglfun_autopilot`, `beamnglfun_esp`, `beamnglfun_grab` (hold), `beamnglfun_throw`, `beamnglfun_jump`.
- `mod/settings/inputmaps/keyboard_beamnglfun.json`: default keys (Shift+F1, Page Up, Page Down, Shift+F3, Shift+F4, Shift+G, Shift+T, Shift+J).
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
- Police: `gameplay_traffic.getTrafficData()[id].roleName == "police"` (`lua/ge/extensions/gameplay/police.lua` isVehicleInPursuit). The player's own car also has a traffic entry, whose `pursuit.mode` is the pursuit level (-1 busted, 0 none, 1 to 3; police.lua setPursuitMode). Offenses such as hitting a police car or speeding near one raise the pursuit score until a pursuit starts. The stock AI's `flee` mode runs from the vehicle set with `ai.setTargetObjectID` (`lua/vehicle/ai.lua` fleePlan).
- ImGui drawing (the menu, the HUD overlays) is not in MCP `screenshot_image` captures; verify it by state, not by screenshot. The MCP sandbox allows `debug.getupvalue` and `loadstring`, which can reach menu state and hot-patch a module table in place.
- Remounting the zip while driving in the BeamNG.Earth world preceded one GPU crash (amdgpu ring timeout); remount at the main menu when possible. The BeamNG.Earth launcher's `--launch direct` starts the game without Steam's Vulkan shader processing step.
- An AI that reports driving with a route and a target speed but sends zero throttle and zero brake has a broken learned throttle model: ai.lua `throttleAccModel` (line 61) with bias `-inf` and `throttleAccModelSmoother.state` NaN after a rewind or teleport. ai.lua never resets it; `beamnglfun_car` resets it while the autopilot drives. Read it in vehicle Lua with `debug.getupvalue(ai.updateGFX, ...)` then `throttleBrakeController`.
- The "Gearbox mode temporarily switched" message comes from vehicleController `setGearboxBehavior` (category `vehicle.shiftermode`), called by ai.lua on every AI start and stop. BeamNG.Earth's autodrive stops and starts the AI between route parts.
- MCP `run_lua_vehicle` can return the previous call's result; send a query twice and read the second answer. The screenshot tool is `screenshot_image`: the first call starts a capture and a second call a moment later returns it.
- Police pursuit timers (`lua/ge/extensions/gameplay/traffic/vehicle.lua`): arrest after 5 s with the suspect and a police car both slow within 20 m (`arrestRadius`, `arrestTime`), evade after the police stay beyond 200 m (80 m out of sight) for 45 s (`evadeTime`). Flee mode on BeamNG.Earth's sparse roads drove at 35 to 50 km/h and turned back into the police; driving the route flat out escaped.
- The vehicle `external` camera keeps a fixed angle; after a rewind or teleport it looks at the car from the side or front. `core_camera.setByName(0, "chase")` follows behind.
- Reloading the menu (deploy) resets `autopilot.settings` and the car modifiers to defaults, so invincibility is off until it is set again.

## Rules for game-facing code

- Never trust memory for BeamNG APIs. Confirm every engine function, hook name and JSON format in the game Lua sources above, and cite `file:line` in the change description. The API changes between versions.
- Use only `ui_imgui` names that exist in the game binding (`lua/common/extensions/ui/imgui*.lua`). The strict mock enforces this in the specs: add a name to `tests/mock_imgui.lua` only after finding it in the binding.
- Draw the menu through `arc`; call `ui_imgui` directly from `menu.lua` only for its state pointers and key input. Widgets take the menu's own pointers and edit them in place. Default font only. The ESP overlay is world drawing (`debugDrawer`), not menu UI. Public functions:
  - `arc.window(title, openPtr, layout, bodyFn, ...)` draws a themed window when `openPtr[0]` is true. It unwinds scopes and styles from setup through cleanup and re-raises draw or cleanup errors. `layout` is `{pages, collapsed}`.
  - `arc.sidebar(items, page, collapsedPtr)` returns `page, visible, nextPage`, draws sidebar rows from `{id, label, icon}` items, and the fixed 52 px header (icon and label of the shown page) above the scrolling content child inset 12. An unknown `page` falls back to the first item. Draw `page` this frame and use `nextPage` on the next frame.
  - `arc.columns(leftFn, rightFn, ...)`: two equal columns 9 apart, each called with `...`; stacked (left, then right) when a column would be narrower than `theme.columnMin` (260). Put a page's task cards first in the left column.
  - `arc.card(title, bodyFn, ...)`: compact titled surface: title strip, divider, body padded 12, rows 4 apart, cards 9 apart.
  - `arc.toggle(label, boolPtr)` -> `changed`: label left (wraps), Arc switch right. One transparent `Button('##' .. label)` covers the whole row (label, gap, switch): one mouse, keyboard and gamepad target with ImGui's own focus frame. No Checkbox: its square is narrower than the pill and, checked, paints `Col_CheckboxSelectedBg` (ImGui 1.92), which the game binding does not export.
  - `arc.slider(label, floatPtr, min, max, fmt)` -> `changed, released`: label left and value right above a full-width slim track; drag, arrow keys, gamepad and Ctrl+click or Enter text entry work. ImGui gets `fmt` (whole keyboard/gamepad steps for a `%.0f` range up to 100) with its value text and frame transparent; during text entry the track is skipped and the field shows its digits. Send values on `released`.
  - `arc.input(label, charArray, size)` -> `changed`: label and a field filling the row, or the field on the next line when less than `theme.inputMin` is left.
  - `arc.buttons(labels)` -> index or nil: equal-width buttons filling the row, wrapping into an even grid when the widest label does not fit. Pass a constant table.
  - `arc.keybind(label, control, capturing, id)` -> `clicked`: key binding row, label left, key caps of the BeamNG control name (or `unbound`) and a fixed-width `Change###id` / `Press a key...###id` button right; the controls drop below a label narrower than `theme.labelMin`, and when caps and button do not fit one line the caps wrap and the button goes below them.
  - `arc.field(label, value, tone)`: read-only row, muted label left, value right-aligned in theme color `tone` (default `text`), wrapping when too long.
  - `arc.text(str, muted)`: wrapped `TextUnformatted` line, muted color when `muted` is true.
  - `arc.list(id, width, height, bodyFn)`: bordered scrolling child; `width` nil fills the row. `arc.selectable(label, selected)` -> `clicked`: one list row; a label wider than the row wraps, the row keeps the full label as its ID and covers every line.
  - `arc.availWidth()`: width from the cursor to the current right edge (a card's inner edge or a column's edge). `arc.theme`, `arc.icons`, `arc.pushStyle()`, `arc.popStyle()`: theme tokens, page glyphs (`menu`, `car`, `drive`, `gps`, `world`, `fun`, `spawn`, `keys`) and style stacks. `arc._depth()` is for specs.
- The sidebar collapses to an icon bar with its top row; the state lives in `menu.lua` for the session and is never saved.
- Window size: `arc.window` opens at `theme.windowSize` (880 x 600, the Arc reference), never narrower than the sidebar plus `theme.minContentWidth` (300), at most 1.6x the default, always inside the display. Every row widget reflows down to the minimum width; `menu_spec.lua` draws each page at 300 px and fails on a wider widget, and checks the two-column split at the default size.
- Widget IDs derive from labels (row widgets use `'##' .. label`). Both `##id` and `###id` hide the suffix. `##id` includes the visible label in the ID, while `###id` keeps the ID stable when the visible label changes.
- Every new scope-opening code path in `arc.lua` (child, group, ID, tooltip, style push, text wrap, draw-list channels) registers with the unwind stack (`opened`/`closed`).
- Draw dynamic strings with `TextUnformatted` semantics (`arc.text`); `Text` is printf-formatted.
- `menu.lua` reads `ui_imgui` when it loads; every other game global is read at call time. Specs install the mock and `game_stub.lua` before `dofile`.
- Catch errors in per-frame code, log them once with `log('E', ...)`, and do not let them repeat every frame (see `drawGuarded` in `menu.lua`).
- Vehicle-side state is lost on vehicle reload and partly reset by a physics reset. `car.lua` re-applies on the frame after `onReset`; the menu re-sends state on `onVehicleSpawned` and `onVehicleSwitched`.

## Tests

- Every new module gets `tests/<name>_spec.lua`. It sets `package.path` itself, runs from the repo root under plain `luajit` with `tests/mock_imgui.lua` and stubs for game globals, prints one `PASS` line per case, and exits non-zero on failure.
- Mock interface: `mock.install()`, `mock.reset()`, `mock.counts`, `mock.calls`, `mock.script(fnName, result)`, `mock.scriptLabel(fnName, label, result)`, `mock.flip`, `mock.setTo(v)`, `mock.press(keyName, modifiers)`, `mock.region` (what `GetContentRegionAvail` returns, 400 x 300 after reset), `mock.balanced()` (nested window, child, group, combo, tooltip, ID, channel and text wrap scopes plus counted style color and var stacks; reports the first violation). An `ui_imgui` name the mock does not define raises an error. Add new names to the mock when the menu or `arc` needs them.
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

<!-- workflow:begin (written by luinbytes/workflow sync.py) -->
## Workflow

Work with pstack, as `~/.agents/AGENTS.md` says. If `~/.local/share/pstack` is missing, as in a cloud session, first run `git clone --depth 1 https://github.com/luinbytes/workflow /tmp/workflow && /tmp/workflow/install.sh`. Stop at a verified pull request: only Lu merges. This repo's values:

- Release and integration branch: `master`. Open PRs against `master`.
- Required CI checks: none.
- Local gate: `bash tests/run.sh && shellcheck scripts/install.sh tests/run.sh tests/install_spec.sh && scripts/install.sh --zip`. This is the bar until CI exists.
- Changelog: `CHANGELOG.md`.
<!-- workflow:end -->
