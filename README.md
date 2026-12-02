# ballmg-trainer

Personal single-player trainer menu scaffold for BeamNG.drive (0.40.6, native Linux). Lua GE extension with an in-game Dear ImGui window, styled after Arc UI.

## Layout

```
mod/                          mod root (what gets installed or zipped)
  lua/ge/extensions/ballmgTrainer.lua
  lua/ge/extensions/ballmg/*.lua
  scripts/ballmg_trainer/modScript.lua
scripts/install.sh            install / uninstall / zip
tests/run.sh                  runs tests/*_spec.lua (luajit) and tests/*_spec.sh (bash)
```

## Install

```
scripts/install.sh              # copy mod/ to <user folder>/mods/unpacked/ballmg_trainer (same as --copy)
scripts/install.sh --link       # symlink instead of copying
scripts/install.sh --uninstall  # remove the copy or symlink made by this script
scripts/install.sh --zip        # build dist/ballmg_trainer.zip
```

The user folder is `$BEAMNG_USER_DIR`, default `~/.local/share/BeamNG/BeamNG.drive/current`. The script refuses to touch anything it did not create.

After editing the mod, re-run `scripts/install.sh` to sync the copy, then press Ctrl+L in game. `--link` only works if the repo is inside paths Steam's container can see; otherwise the game deletes the link at startup.

## In game

- Toggle the menu with F6, or from the console: `extensions.ballmgTrainer.toggle()`.
- After editing Lua, reload it with Ctrl+L.

## Tests

```
tests/run.sh
```
