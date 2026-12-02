# AGENTS.md

Guide for coding agents working in this repo.

## Purpose and bounds

A personal trainer menu mod for single-player BeamNG.drive, written in Lua, for the owner's own local use. It is not released or distributed. Out of scope: anything for multiplayer (for example BeamMP servers) and anything that hides the mod from other software.

## Layout

`mod/` is the mod root. It maps to the game's virtual filesystem: `mod/lua/ge/extensions/...` is `/lua/ge/extensions/...` in game.

- `mod/lua/ge/extensions/ballmgTrainer.lua`: extension entry. Owns the menu state, exposes `open`, `close`, `toggle`, and draws the menu in `onUpdate`.
- `mod/lua/ge/extensions/ballmg/menu.lua`: menu defaults and pages (`vehicle`, `world`, `settings`). Controls only edit the state table; they are not wired to the game yet.
- `mod/lua/ge/extensions/ballmg/arc.lua`: Arc-styled widget layer over `ui_imgui`.
- `mod/scripts/ballmg_trainer/modScript.lua`: autoload; sets manual unload mode and loads the extension.
- `mod/lua/ge/extensions/core/input/actions/ballmgTrainer.json`: input action `ballmgTrainer_toggle`.
- `mod/settings/inputmaps/keyboard_ballmgTrainer.json`: default key binding (F6).
- `scripts/install.sh`: install, uninstall and zip.
- `tests/`: plain-luajit specs (`*_spec.lua`), `mock_imgui.lua`, the bash installer spec `install_spec.sh`, and `run.sh`.

## Commands

Run from the repo root. All of these must pass before a change is done.

- `bash tests/run.sh`: every spec.
- `luajit tests/<name>_spec.lua`: one spec.
- `shellcheck scripts/install.sh tests/run.sh tests/install_spec.sh`
- `scripts/install.sh` (same as `--copy`): copy `mod/` to `<user folder>/mods/unpacked/ballmg_trainer`.
- `scripts/install.sh --link`: symlink instead of copying. Do not use it here (see Runtime facts).
- `scripts/install.sh --uninstall`: remove the copy or link this checkout made.
- `scripts/install.sh --zip`: build `dist/ballmg_trainer.zip`.

The user folder is `$BEAMNG_USER_DIR`, default `~/.local/share/BeamNG/BeamNG.drive/current`.

## Runtime facts

- Target game version is 0.40.6, native Linux build, launched through Steam inside the Steam Linux Runtime container. Game Lua sources are in `~/.local/share/Steam/steamapps/common/BeamNG.drive/lua/`. The user folder is `~/.local/share/BeamNG/BeamNG.drive/current/`.
- The container cannot see paths outside what Steam exposes (the repo may live on another disk). A symlinked unpacked mod then dangles, and the game deletes it at startup as an empty directory. Install by copy (the default). After editing, re-run `scripts/install.sh`, then press Ctrl+L in game to reload Lua.
- The copy marker `.ballmg_trainer_copy` stores the installing checkout's `mod` path. An install made from one checkout or git worktree must be removed with `--uninstall` from that same checkout before another checkout can install.
- F6 toggles the menu. F7 is a stock binding, and F6 is taken inside the World Editor. From the console: `extensions.ballmgTrainer.toggle()`.
- The game stops updating while its window is on a hidden workspace, so log output and Lua do not advance in the background.

## Rules for game-facing code

- Never trust memory for BeamNG APIs. Confirm every engine function, hook name and JSON format in the game Lua sources above, and cite `file:line` in the change description. The API changes between versions.
- Use only `ui_imgui` names that exist in the game binding (`lua/common/extensions/ui/imgui*.lua`). `tests/arc_spec.lua` enforces this for `arc.lua`.
- Draw UI only through `arc`. Public functions: `arc.theme` (colors and sizes table), `arc.pushStyle()` and `arc.popStyle()`, `arc.window(title, state, bodyFn)`, `arc.sidebar(items, state)` (returns `page, visible`), `arc.header(title)`, `arc.card(title, bodyFn)`, `arc.toggle(label, tbl, key)`, `arc.slider(label, tbl, key, min, max, fmt)`, `arc.dropdown(label, tbl, key, options)`, `arc.button(label)`.
  - Widget state lives in caller-owned plain tables.
  - Every page must call `arc.sidebar`.
  - Labels within one card must be unique: widget IDs derive from the label.
  - Any new scope-opening code in `arc.lua` must register with the unwind stack (`opened` and `closed`), so `arc.window` can close it after an error.
- Read `ui_imgui` and other game globals at call time, never at `require` time, so modules load under plain luajit.
- Catch errors in per-frame code, log them once with `log('E', ...)`, and do not let them repeat every frame (see `onUpdate` in `ballmgTrainer.lua`).

## Tests

- Every new module gets `tests/<name>_spec.lua`. It sets `package.path` itself, runs from the repo root under plain `luajit` with `tests/mock_imgui.lua` and stubs for game globals, prints one `PASS` line per case, and exits non-zero on failure.
- Mock interface: `mock.install()`, `mock.reset()`, `mock.counts`, `mock.calls`, `mock.script(fnName, result)`, `mock.flip`, `mock.setTo(v)`, `mock.balanced()`. An `ui_imgui` name the mock does not define raises an error. Add new names to the mock when `arc.lua` needs them.
- A case that cannot run prints `SKIP`, never `PASS`.
- Specs and scripts must never touch the real BeamNG user folder. Use temp directories and `BEAMNG_USER_DIR`.

## In-game verification

Specs do not prove rendering or engine behavior. After a UI or engine-facing change, install, press Ctrl+L, and check in the running game:

1. `beamng.log` in the user folder shows the mod mounted with no errors.
2. F6 opens the menu.
3. The changed page renders and its controls act.

Report anything not checked in game as unverified.

## Code style

- Keep it small and direct. No class systems, wrappers or options nobody asked for.
- Comment only a non-obvious why, in one line. Mark a known shortcut as `-- shortcut: <the limit>, <when to upgrade>`.
- Shell scripts are bash with `set -euo pipefail`. Quote every path. Delete nothing without an ownership check in the same run.

## Git

Write plain imperative commit messages. Put no AI or tool attribution lines in commits or PR text. Do not commit `dist/`.
