# Changelog

What's new. The first part of each section is for everyone; "Technical notes" is for developers.

## Unreleased

- Roam no longer lifts off or brakes each time it reaches the end of its planned road, including right after it starts and each time BeamNG.Earth reloads its roads. It still slows down for a real dead end.
- The GPS autodrive keeps the speed from "Posted limit %" or the speed cap when BeamNG.Earth hands over the next part of the route, instead of dropping to the plain posted limit for a moment.
- "Drive to camera", "Drive to target" and "Drive to map route end" keep the destination you picked when the autopilot resumes. Before, getting stuck, a police chase or Resume sent "Drive to camera" to wherever the camera was by then.
- Traffic mode speeds back up after slowing down for a predicted crash. Before, it stayed at the low speed.

### Technical notes
- `autopilot.engage` hands the first destination node to the builder on a resume, so `buildDriveTo` no longer reads the position again.
- After a predicted conflict, Traffic mode gets `ai.setSpeedMode('legal')`; its settings command has no speed mode, so nothing undid the `limit` mode.
- `car.lua` extends the AI's random path in place (as ai.lua traffic mode does, ai.lua:4869-4878) while the autopilot drives in Roam, so it reaches 850 m ahead, past ai.lua's 550 m planning horizon (ai.lua:960, 5300), except before a dead end. Before, getRandomPath stopped about 300 m out (graphpath.lua:1640), the plan's last node got speed 0 (ai.lua:3750), and short replacement paths failed the speed check (ai.lua:5333).
- The AI runs before vehicle extensions (vehicle/main.lua:94, 99), so a fresh Roam route (start, or a new map, ai.lua:5181, 5323) was planned and driven on the short path for one frame before the extension ran, and braked. While the autopilot watches, `car.lua` now wraps the shared Graphpath class's `getRandomPath` (graphpath.lua:120-131; every map from vehicle/mapmgr.lua:55 shares it) so the watched random AI's own map returns the extended path. Other maps, other modes, and paths that turn back at a dead end get the stock result; the wrapper is removed when the watch ends, on takeover, and on unload.
- Racing ("Overtake") stopped ai.lua trimming the driven part of the path (ai.lua:5681), so the extended Roam path grew without bound (1,599 nodes in 5 simulated minutes). Racing does nothing else outside manual mode (ai.lua:5371), so Roam holds it at nil and gives it back for routes; history now stays about 55 nodes.
- A dead end is asked for one more random part only after the car passes a node or the map changes, not every frame.
- `autopilot.lua` appends the speed controller's last `limit` command to every BeamNG.Earth path suffix.
- Synced the shared workflow files from luinbytes/workflow.
- Removed unused code and repeated tests and test helpers; nothing changes in game.
