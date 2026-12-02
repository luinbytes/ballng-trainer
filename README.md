# ballng-trainer

beam.ng(l) fun: an in-game mod menu for BeamNG.drive 0.40 (single player). It is a game engine Lua extension that draws an Arc-styled Dear ImGui window (compact rose dark theme) with sidebar pages, plus a vehicle Lua extension for the per-car modifiers.

## Keys

- Shift+F1: show or hide the menu.
- Page Up / Page Down: climb and descend while fly mode is on.

Rebind them on the menu's Keys page (click Change, press the new key, Escape cancels) or under Options > Controls > Bindings, where they are listed as "beam.ng(l) fun: ...".

## Features

The Live card at the top of every page shows the current vehicle, speed, top speed, 0-100 km/h time, altitude, damage, vehicle count, gravity, and sim speed.

Car page:

- Repair in place, and drop the car at the camera.
- Invincible: beams never break or deform. Only beams are affected; engine thermals and wear still run.
- Ghost: the car passes through other objects.
- Infinite fuel: every energy storage with a capacity (fuel, battery, nitrous) is topped up each frame.
- Fly: the car hovers and stays level. Throttle and brake move forward and back, steering turns, the fly keys climb and descend.
- Power (x0.25 to x10) and grip (x0.25 to x5).
- One-shot actions from the game's fun stuff menu: boost, launch, force field, ignite, extinguish, explode.

The car modifiers follow the player: they are re-applied after a reset or reload, and the previous car goes back to stock when you switch.

World page:

- Other vehicles: teleport all of them around you, explode, fling, delete, and set their AI to chase you, flee, or stop.
- Gravity, simulation speed, and time of day.

Spawn page: filter the model list, pick a model, click a config to spawn it. "Replace current vehicle" swaps your car instead, and Random spawns a random config from the filtered list.

## Install

```
scripts/install.sh              # copy mod/ to <user folder>/mods/unpacked/beamngl_fun (same as --copy)
scripts/install.sh --link       # symlink instead of copying
scripts/install.sh --uninstall  # remove the copy or symlink made by this script
scripts/install.sh --zip        # build dist/beamngl_fun.zip
```

The user folder is `$BEAMNG_USER_DIR`, default `~/.local/share/BeamNG/BeamNG.drive/current`. The script only removes or replaces what it created: a symlink to this repo's `mod/`, or a copy whose `.beamngl_fun_copy` marker names this repo's `mod/`. A copy installed from another checkout, or anything else at that path, is refused.

The game reads unpacked mods at startup. To add the mod to a running game, build the zip and copy `dist/beamngl_fun.zip` into `<user folder>/mods/`; the game mounts new zips on its own. After replacing a zip the game already mounted, disable and enable the mod in the Mods menu (or restart) so it reads the new file. Keep either the unpacked copy or the zip, not both: the mod manager deletes a zip that has an unpacked version.

`--link` only works if the repo is inside paths Steam's container can see; otherwise the game deletes the link at startup.

## Layout

```
mod/                                            mod root (what gets installed or zipped)
  lua/ge/extensions/beamnglfun/menu.lua         menu window, world and spawn tools (extension beamnglfun_menu)
  lua/ge/extensions/beamnglfun/arc.lua          Arc-styled widget layer the menu draws with
  lua/vehicle/extensions/beamnglfun/car.lua     per-car modifiers and flight (vehicle extension beamnglfun_car)
  lua/ge/extensions/core/input/actions/beamnglfun.json
  settings/inputmaps/keyboard_beamnglfun.json   default keys
  scripts/beamnglfun/modScript.lua              loads the menu extension
scripts/install.sh                              install / uninstall / zip
tests/run.sh                                    runs tests/*_spec.lua (luajit) and tests/*_spec.sh (bash)
```

## Tests

```
tests/run.sh
```

The Lua specs run the menu, the Arc widget layer, and the vehicle extension under plain LuaJIT against a strict ImGui mock (an unknown ImGui call fails the test) and a small fake of the game globals.
