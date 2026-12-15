# sata

Sneak Attack / Trick Attack lineup helper for Ashita v4 (FFXI).

Draws guide lines on the ground around your target and an optional radar window,
using the LandSandBoat positioning rules:

- **Sneak Attack:** you must be inside the 90 degree cone behind the mob.
- **Trick Attack:** a living party member must be closer to the mob than you and
  within about 11 degrees of the line from the mob to you.

![sata in game](screenshot.png)

Read-only: it only reads positions from client memory and draws on screen. It sends nothing to the server.

## Install

Copy `sata.lua` into `Ashita/addons/sata/` and run `/addon load sata`.

## Commands

| Command | What it does |
| --- | --- |
| `/sata` | Show or hide |
| `/sata world` | Toggle the ground lines |
| `/sata radar` | Toggle the radar window |
| `/sata when` | Only near SA/TA ready (default) or all the time |
| `/sata lead <sec>` | Seconds before SA/TA is ready to start showing (default 8) |
| `/sata style` | Clean (default) or full drawing |
| `/sata always` | Show on every job, not only THF main or sub |
| `/sata range <yalms>` / `size <px>` | Radar scale and size |
| `/sata lock` | Lock the radar window position |
| `/sata flipz` | Calibration if ground lines float or sink |
| `/sata debug` | Print angles and recasts to chat once |
