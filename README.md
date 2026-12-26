# sata

Sneak Attack / Trick Attack lineup helper for Ashita v4 (FFXI).

Draws a target ring on the ground under any mob you target, plus SATA guide lines and an optional radar window,
using the LandSandBoat positioning rules:

- **Sneak Attack:** you must be inside the 90 degree cone behind the mob.
- **Trick Attack:** a living party member must be closer to the mob than you and
  within about 11 degrees of the line from the mob to you.

![sata in game](screenshot.png)

**Target ring (v1.3):** a glowing ring sized to the mob with an arrow showing its facing, a green rear arc for the Sneak Attack zone that brightens when you are in it and in range, and red-orange (TP move) or violet (casting) pulses with the move's name. Ring ideas borrowed from FarplaneUI.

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
| `/sata ring` | Toggle the target ring |
| `/sata ringsize <x>` / `thick <px>` | Ring size and line thickness |
| `/sata cam [auto\|begin\|present]` | Camera source (calibration) |
| `/sata dot` | Calibration dot at your feet |
| `/sata debug` | Print angles and recasts to chat once |
