# ballmg-trainer

Personal single-player trainer menu scaffold for BeamNG.drive (0.38.6, native Linux). Lua GE extension with an in-game Dear ImGui window, styled after Arc UI.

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
scripts/install.sh              # symlink mod/ into <user folder>/mods/unpacked/ballmg_trainer
scripts/install.sh --copy       # copy instead of symlink (if the game ignores the symlink)
scripts/install.sh --uninstall  # remove the symlink, or the copy made by --copy
scripts/install.sh --zip        # build dist/ballmg_trainer.zip
```

The user folder is `$BEAMNG_USER_DIR`, default `~/.local/share/BeamNG/BeamNG.drive/current`. The script refuses to touch anything it did not create.

## In game

- Toggle the menu with F6, or from the console: `extensions.ballmgTrainer.toggle()`.
- After editing Lua, reload it with Ctrl+L.

## Tests

```
tests/run.sh
```
