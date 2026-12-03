# ballng-trainer

beam.ng(l) fun: an in-game mod menu for BeamNG.drive 0.40 (single player). It is a game engine Lua extension that draws an Arc-styled Dear ImGui window (compact rose dark theme) with sidebar pages, plus a vehicle Lua extension for the per-car modifiers.

## Keys

- Shift+F1: show or hide the menu.
- Page Up / Page Down: climb and descend while fly mode is on.
- Shift+F3: stop the autopilot, or resume the last autopilot mode.
- Shift+F4: ESP on or off.

Rebind them on the menu's Keys page (click Change, press the new key, Escape cancels) or under Options > Controls > Bindings, where they are listed as "beam.ng(l) fun: ...".

## Features

The sidebar's top button collapses it into a narrow icon bar (hover an icon for the page name) and expands it again.

The Live card at the top of every page shows the current vehicle, speed, top speed, 0-100 km/h time, altitude, damage, vehicle count, gravity, and sim speed.

Car page:

- Repair in place, and drop the car at the camera.
- Invincible: beams never break or deform, engines and gearboxes cannot lock up or break, tires cannot pop or deflate, and fires are put out. Repair still fixes damage taken before it was turned on.
- Invisible: hides every mesh of the car.
- Ghost: the car passes through other objects.
- Trick points: every jump of 0.4 s or more is scored from air time, spins (per 180 degrees), front and back flips, and barrel rolls, with a multiplier for each kind of rotation. The trick shows live in the game's message area, and an upright landing adds the points to the score on the Car page and plays the landing sound. Landing on the roof or side is a bail and scores nothing. On by default.
- Infinite fuel: every energy storage with a capacity (fuel, battery, nitrous) is topped up each frame.
- Fly: the car hovers and stays level. Throttle and brake move forward and back, steering turns, the fly keys climb and descend.
- Power (x0.25 to x10) and grip (x0.25 to x5).
- One-shot actions from the game's fun stuff menu: boost, launch, force field, ignite, extinguish, explode.

The car modifiers follow the player: they are re-applied after a reset or reload, and the previous car goes back to stock when you switch.

Drive page (the game's AI drives your car):

- Pick a target vehicle from the list, then follow it, chase it, or drive to where it is.
- Drive to the camera position (fly the free camera somewhere first), or to the end of the route set on the big map.
- Roam, drive in traffic (lane and speed rules), or drive every road of the map.
- Aggression, speed limit, drive in lane, and avoid cars apply right away, also while driving.
- Avoid cops: while the autopilot drives, a police car within 120 m makes it flee from that car (the game's flee AI, with car avoidance on and lane keeping off, so it swerves through traffic and around the police car). It switches to whichever police car is nearest, and once every police car has stayed more than 250 m away for 5 s, the interrupted mode resumes. Police are traffic cars with the police role, plus any car whose config file name contains "police".
- Record a track by driving it; ending near the start makes it a loop. Race track lets the AI drive it for the set number of laps, and Others race it sends every other vehicle around it, each starting a few points further along.
- Any throttle, brake, or steering input takes control back immediately, and the keys you hold stay applied. The status line also says when the AI stops by itself (arrived, no route, or no road close enough).

GPS page (needs the [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth) mod and its level):

- Shows your latitude and longitude, the GPS destination with distance and time left, and the autopilot state.
- Type or paste a latitude, longitude (`36.5785, -118.2923`, as Google Maps copies it), degrees-minutes-seconds (`36 34 42.6 N 118 17 32.3 W`), or an OpenStreetMap or Google Maps link. BeamNG.Earth's own parser reads it, the same one its Places search uses.
- Drive there: plans a GPS route through the added stops (up to 10) to the typed point and lets BeamNG.Earth's autodrive drive it. Add stop appends the typed point to the stops; Clear stops empties them.
- Teleport there: BeamNG.Earth's teleport; the world loads around you a few seconds later.
- Drive to map GPS: the autodrive drives to the destination already set on BeamNG.Earth's map (M).
- The Drive page aggression and speed limit apply (speed limit 0 keeps the posted limits), Avoid cops pauses the autodrive while fleeing and turns it back on after, and any throttle, brake, or steering input takes control back. The status says when you arrive or BeamNG.Earth ends the autodrive itself (car damaged, GPS cleared).

World page:

- Other vehicles: teleport all of them around you, explode, fling, delete, and set their AI to follow you, chase you, flee, or stop.
- ESP: a box and a label (name, distance, speed) on every other vehicle within range, visible through walls, with optional lines from your car. The Drive page target is yellow, and police cars are red with a POLICE label.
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

### Landing sound

The game's audio engine (FMOD) cannot decode Opus, so the landing sound must be Ogg Vorbis at `mod/art/sound/beamnglfun/thps.ogg`. The clip is not part of the repository. Convert one before installing:

```
mkdir -p mod/art/sound/beamnglfun
ffmpeg -i thps.opus -c:a libvorbis -q:a 6 mod/art/sound/beamnglfun/thps.ogg
```

Without the file, tricks are still scored and shown, silently.

`--link` only works if the repo is inside paths Steam's container can see; otherwise the game deletes the link at startup.

## Layout

```
mod/                                            mod root (what gets installed or zipped)
  lua/ge/extensions/beamnglfun/menu.lua         menu window, world and spawn tools (extension beamnglfun_menu)
  lua/ge/extensions/beamnglfun/arc.lua          Arc-styled widget layer the menu draws with
  lua/ge/extensions/beamnglfun/earth.lua        BeamNG.Earth adapter: coordinates, GPS route, autodrive
  lua/vehicle/extensions/beamnglfun/car.lua     per-car modifiers, flight, tricks, autopilot takeover (vehicle extension beamnglfun_car)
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

The Lua specs run the menu, the Arc widget layer, the BeamNG.Earth adapter, and the vehicle extension under plain LuaJIT against a strict ImGui mock (an unknown ImGui call fails the test) and a small fake of the game globals.
