# Parapslop

A small native macOS paragliding game. Swift and SceneKit, no dependencies; scenery and sound are all generated in code.

    ./build.sh && open Parapslop.app

| Key | Action |
| --- | --- |
| ◀ ▶ (or A D) | Pull that brake and shift weight; hold to circle |
| ◀ + ▼ (or ▶ + ▼) | Deep inner brake: hold it and the wing engages into 360s, nose to the ground. Let go to swoop out |
| ▲ (or W) | Speed bar: about 54 km/h, up to 60 with upgrades |
| ▼ (or S, Space) | Both brakes; flare just above the ground. Holding full brake for about 3 s stalls the wing, except near the ground |
| F | Pull the A risers: collapses the front of the wing |
| E or Shift | Boost (once unlocked) |
| V | Maps: choose where to fly |
| T | Hangar: spend feathers on the skill tree |
| L | Peak names on or off |
| C | Chase or first-person view; in first person, drag the mouse to look around |
| M / P / R / N | Mute / pause / restart / new valley (or new gaps and wind on a real map) |

Letter positions are physical, so on AZERTY use ZQSD.

**Tips.** White spirals under clouds are thermals: circle inside them and listen to the vario beep.
Wind blowing up a slope also lifts you. Each valley has 12 gaps (14 on the real maps) to fly through: between rock needles, under arches and footbridges, between tall trees. A marker shows the
distance to the next one and its flags turn green once flown. Golden gaps are narrower and worth more. Chain gaps within 40 s for a combo (up to x5).
Rock is solid, for the wing tips too, so line up early.
Flying below 20 m scores low-pass points, and every full 360 scores too. 360s need at least 45 m of height to engage, and cost up to 20 m per second.
The panel at the bottom shows both brakes, the speed bar and your weight shift as they really are. Land softly near the target; a crash halves your score.

**Flying.** The wing is simulated from forces: lift, drag, G-load, a roll pendulum and a pitch pendulum. Release the brakes and it surges;
swing hard left and right (turn + brake, alternating) for wingovers; leave a 360 fast and it swoops.
Hold a 360 and it winds up to more than 5 G at about 25 m/s down; it takes 100 m or so to stop. A stalled wing falls behind you and stays stalled until you raise your hands,
then dives forward: brake to catch it, or the front collapses. Full speed bar in sinking air can also collapse it.

**The wing** is modelled on the ADVANCE PI ULS (38 cells, size 22 dimensions) in its white colourway; Carving Tips unlocks Spectra colours.
Unofficial fan model: ADVANCE and PI are the maker's names, so don't distribute it as an official product.

**Rendering.** SceneKit on Metal: physically based materials, sky lighting, HDR, ray-marched clouds, GPU grass. Shaders are in `Sources/Look.swift`.
If frames keep arriving late, the window lowers its resolution by itself.

**Hangar.** Every flight earns 1 feather per 10 points. Spend them on 16 upgrades in four branches: Wing, Gear, Pilot and Boost.
Skills unlock from top to bottom; Comp Wing and Afterburner also need a neighbouring branch. New gear shows on the model.
Costs and effects live in `Sources/Progress.swift`.

`Parapslop --seed 42` opens a given valley. For development: `--sim 40` flies a bot through 40 valleys,
`--perks all` equips everything in `--sim` and `--shot`, `--spiral` and `--polar` print speeds, 360s, glide and flares, `--selftest` checks the hangar rules, `--gaps` flies straight through every gap of 30 valleys, `--thermal` checks that thermals are climbable, `--shot out.png --seed 1 --time 60` renders a frame offscreen (`--bench` adds GPU times).

## Real maps
Aiguille du Midi (Chamonix), Sur Cou (La Roche-sur-Foron), Col de la Forclaz (Lac d'Annecy) and Plaine Joux (Passy) use real heights, tree cover, aerial photos, buildings, lifts and peak names at true scale, 9.6 km across with a 32 km backdrop.
Data: © IGN, LiDAR HD, RGE ALTI, BD ORTHO and BD TOPO, Licence Ouverte 2.0. Launch and landing positions are approximate: this is a game, not a flight-planning tool.

`python3 tools/maps.py [midi|surcou|forclaz|plaine]` downloads and rebuilds `Maps/` (needs `curl` and ImageMagick); add a place by adding a line to `MAPS` there and its id to `RealMap.ids`.
Add `--map midi` to any development command to run it on a real map; `--atlas` shows the map menu and `--clock 0.8` moves the sun.
