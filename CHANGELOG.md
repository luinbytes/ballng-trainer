# Changelog

What's new. The first part of each section is for everyone; "Technical notes" is for developers.

## Unreleased

- Roam no longer lifts off or brakes each time it reaches the end of its planned road: the car drives on smoothly, also while BeamNG.Earth reloads its roads.
- The GPS autodrive keeps the speed from "Posted limit %" or the speed cap when BeamNG.Earth hands over the next part of the route, instead of dropping to the plain posted limit for a moment.

### Technical notes
- `car.lua` extends the AI's random path in place (as ai.lua traffic mode does, ai.lua:4869-4878) while the autopilot drives in Roam, so it always reaches 850 m ahead, past ai.lua's 550 m planning horizon (ai.lua:960, 5300). Before, getRandomPath stopped about 300 m out (graphpath.lua:1616), the plan's last node got speed 0 (ai.lua:3750), and short replacement paths failed the speed check (ai.lua:5333).
- `autopilot.lua` appends the speed controller's last `limit` command to every BeamNG.Earth path suffix.
- Synced the shared workflow files from luinbytes/workflow.
