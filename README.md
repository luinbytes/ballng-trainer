# ballng-trainer

beam.ng(l) fun: an in-game mod menu for BeamNG.drive 0.40 (single player). It is a game engine Lua extension that draws an Arc-styled Dear ImGui window (compact rose dark theme) with sidebar pages, plus a vehicle Lua extension for the per-car modifiers.

## Keys

- Shift+F1: show or hide the menu.
- Page Up / Page Down: climb and descend while fly mode is on.
- Shift+F3: stop the autopilot, or resume the last autopilot mode.
- Shift+F4: ESP on or off.
- Shift+G (hold): grab the vehicle the camera aims at, at any distance, and pull it in front of the camera.
- Shift+T: throw the grabbed (or aimed-at) vehicle along the camera direction at 60 m/s.
- Shift+J: jump the car about 2.5 m.

Rebind them on the menu's Keys page (click Change, press the new key, Escape cancels) or under Options > Controls > Bindings, where they are listed as "beam.ng(l) fun: ...".

## Features

The sidebar's top button collapses it into a narrow icon bar (hover an icon for the page name) and expands it again.

The Live card on the Car page shows the current vehicle, speed, top speed, 0-100 km/h time, altitude, damage, vehicle count, and sim speed.

Car page:

- Repair in place, flip upright (stands the car on its wheels where it is, without repairing it), and drop the car at the camera.
- Invincible: beams never break or deform, engines and gearboxes cannot lock up or break, tires cannot pop or deflate, and fires are put out. Repair still fixes damage taken before it was turned on.
- Invisible: hides every mesh of the car.
- Ghost: the car passes through other objects.
- Trick points: every jump of 0.4 s or more is scored from air time, spins (per 180 degrees), front and back flips, and barrel rolls, with a multiplier for each kind of rotation. The trick shows live in the game's message area, and an upright landing adds the points to the score on the Car page and plays the landing sound. Landing on the roof or side is a bail and scores nothing. On by default.
- Infinite fuel: every energy storage with a capacity (fuel, battery, nitrous) is topped up each frame.
- Fly: the car hovers and stays level. Throttle and brake move forward and back, steering turns, the fly keys climb and descend.
- Power (x0.25 to x10) and grip (x0.25 to x5).
- One-shot actions: jump, plus boost, launch, force field, ignite, extinguish, and explode from the game's fun stuff menu.

The car modifiers follow the player: they are re-applied after a reset or reload, and the previous car goes back to stock when you switch.

Drive page (the game's AI drives your car):

- Pick a target vehicle from the list, then follow it, chase it, or drive to where it is.
- Drive to the camera position (fly the free camera somewhere first), or to the end of the route set on the big map.
- Roam, drive in traffic (lane and speed rules), or drive every road of the map.
- Driving style applies right away, also while driving: aggression, follow posted limits, speed as a percentage of the posted limit (100 to 300, so up to triple; the AI still brakes for corners because its limit speed mode is a ceiling), a speed cap in km/h, drive in lane, and avoid cars. With avoid cars on, the AI bends its path around other cars harder than stock (`awarenessForceCoef` 0.5 instead of 0.25), so it passes traffic instead of braking behind it.
- Avoid cops: a police car within 120 m makes the AI keep to the posted limit and give it a wider berth (speeding near police is what starts a pursuit). Once the game's police start a pursuit of you, an AI with somewhere to go (a GPS route or a drive-to destination) keeps driving there flat out: aggression 1, no speed limit, lane keeping off, and a wide berth around every car, police included. The police arrest a car that stays slow within 20 m of a slow police car for 5 s, and give up once they stay 200 m away for 45 s, so speed is what loses them. Modes without a destination use the game's flee AI from the nearest police car. After the pursuit ends and every police car has stayed more than 250 m away for 5 s, the interrupted mode resumes. When the police arrest you, the autopilot stops. Police are traffic cars with the police role, plus any car whose config file name contains "police".
- Roadblocks and stuck cars during a pursuit: nothing is teleported. A car slower than 4 m/s for 1 s with vehicles across its lane (a police roadblock) drives a detour around them with the game's script AI: out to the side with more room (checked for trees and walls with static raycasts), past the block, and back to its line, then the route resumes. A block closer than 5 m makes it back up 8 m first. A car stuck for 2.5 s with nothing in front backs up 8 m, and one under 10 m of net movement over 6 s does the same, the reverse swinging to the other side each time so the nose comes out at a new angle. A second detour within 20 s tries the other side first.
- Stuck recovery outside a pursuit: slower than 1.5 m/s for 12 s of game time counts as stuck, and so does under 10 m of net movement over 15 s, which catches wheel spin and rocking back and forth with the speedometer still moving (6 s in a chase). The first 5 s after the autopilot starts are a grace period. The first two escapes are driven with the script AI, a reverse that swings to one side and then the other, and the car is driven back to the road whenever it is more than 6 m past the nearest road's edge for 3 s. After those escapes the autopilot runs the game's own animated rewind along the path the car drove (the recover key's rewind) for 3 s and starts driving again. Stuck again within a minute, it moves the car to the last road it drove on, facing the driving direction, instead. A car stuck before it has driven 50 m (just after a teleport) only gets its AI restarted, because the rewind would replay positions from before the teleport. Traffic mode is left alone, since it waits at red lights.
- Record a track by driving it; ending near the start makes it a loop. Race track lets the AI drive it for the set number of laps, and Others race it sends every other vehicle around it, each starting a few points further along.
- Pressing the brake takes control back immediately, and the keys you hold stay applied. Throttle and steering do not end the autopilot. The Mode, Police, and Status rows show what the autopilot is doing and why it stopped (arrived, no route, no road close enough, busted).
- Signals: the AI only obeys traffic lights in Traffic mode. Routes, GPS drives, and the other modes drive through red lights.

GPS page (needs the [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth) mod and its level):

- Shows your latitude and longitude, the GPS destination with distance and time left, and the autopilot state.
- Chase camera while the autopilot drives (on by default): switches to the chase camera when the autopilot starts and after every stuck recovery, since the orbit and external cameras keep their angle through a rewind or teleport and end up beside or in front of the car.
- Overtake slow cars (on by default): turns on the game AI's racing planner, which plans a pass on the left and on the right whenever a vehicle ahead slows the car, and takes one when it is faster, has room in the traffic, and stays within the tire grip. It works on routes (GPS, BeamNG.Earth, tracks, chases), not in Roam.
- Anticipate crashes (on by default): ten times a second the autopilot predicts the closest approach of every vehicle within 150 m in front of or beside the car, assuming both keep their velocity. When one would come within a car width in the next 3 s, it caps the speed at 30 to 80 percent of the current speed (less the sooner the crash) and raises the AI's swerve force, then returns to the normal style 1 s after the road clears. It ignores vehicles behind and vehicles ramming the car from the side, since braking cannot dodge them. In a pursuit it ignores police cars and only eases off to 60 to 90 percent for others, because slowing down for the chasers is what lets them arrest the car.
- Take over BeamNG.Earth autodrive (on by default): an autodrive started from BeamNG.Earth's own map (M) also becomes the menu's autopilot, so the Drive page style, speed percentage, Avoid cops, stuck recovery, and driver takeover apply to it. Every path BeamNG.Earth gives the AI gets the menu settings appended, which replace its own.
- Type or paste a latitude, longitude (`36.5785, -118.2923`, as Google Maps copies it), degrees-minutes-seconds (`36 34 42.6 N 118 17 32.3 W`), or an OpenStreetMap or Google Maps link. BeamNG.Earth's own parser reads it, the same one its Places search uses.
- Drive there: plans a GPS route through the added stops (up to 10) to the typed point and lets BeamNG.Earth's autodrive drive it. Add stop appends the typed point to the stops; Clear stops empties them.
- Teleport there: BeamNG.Earth's teleport; the world loads around you a few seconds later.
- Drive to map GPS: the autodrive drives to the destination already set on BeamNG.Earth's map (M).
- Avoid cops keeps the autodrive driving the route flat out during a pursuit, and pressing the brake takes control back. The status says when you arrive or BeamNG.Earth ends the autodrive itself (car damaged, GPS cleared).

World page:

- Other vehicles: teleport all of them around you, explode, fling, delete, and set their AI to follow you, chase you, flee, or stop.
- Start a police chase puts every traffic police car on a pursuit of you (needs traffic with police); Lose the police ends it as evaded.
- Overlays:
  - ESP: a box and a label (name, distance, speed) on every other vehicle within range, visible through walls, with optional lines from your car. The Drive page target is yellow, and police cars are red with a POLICE label.
  - Arrows to off-screen cars: an arrow with the distance at the screen edge for every vehicle within range that is outside the view or behind the camera. Police are red with POLICE, the target is yellow.
  - Speed limit sign: the posted limit of the road under you, at the right edge, with a red number while you are over it.
- Gravity, simulation speed, and time of day.

Fun page:

- Weather: rain amount in drops (0 to 10000) with Clear, Rain, and Storm presets. Needs a level with a Precipitation object.
- Day cycle: let time pass, set the length of a full day (1 to 60 minutes), or go back to a real-time 24 hour day.
- Time: instant slow motion (0.1x, no ramp), back to real time, and pause or resume the simulation.
- Traffic: the traffic car count, how many of them stay visible (0 to 30), spawn the amount the game picks for your machine, or remove all traffic. Removing traffic also removes traffic police.
- Car chaos: break every panel off, break the hinges, flatten the tires, open the latches (hood, trunk, doors), and a random factory paint.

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
  lua/ge/extensions/beamnglfun/autopilot.lua    AI autopilot: modes, speed, police, stuck recovery, Earth takeover
  lua/ge/extensions/beamnglfun/hud.lua          screen overlays: off-screen car arrows, speed limit sign
  lua/ge/extensions/beamnglfun/grab.lua         long-range vehicle grabber and throw
  lua/ge/extensions/beamnglfun/fun.lua          Fun page: weather, day cycle, time effects, traffic, car chaos
  lua/ge/extensions/beamnglfun/detour.lua       chased-car detours around roadblocks and reverses, driven by the script AI
  lua/ge/extensions/beamnglfun/hazard.lua       crash prediction: closest approach of nearby vehicles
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

The Lua specs run the menu, the Arc widget layer, the autopilot, the overlays, the grabber, the BeamNG.Earth adapter, and the vehicle extension under plain LuaJIT against a strict ImGui mock (an unknown ImGui call fails the test) and a small fake of the game globals.

<p align="center">
  <a href="https://luinbytes.dev"><img src=".github/luinbytes-88x31.gif" width="88" height="31" alt="luinbytes.dev"></a>
</p>
