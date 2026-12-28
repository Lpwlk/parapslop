# Parapslop

A small native macOS paragliding game. Swift and SceneKit, no dependencies. Sound and the invented valleys are generated in code; the real maps are built from IGN open data.

    ./build.sh && open Parapslop.app

| Key | Action |
| --- | --- |
| ◀ ▶ (or A D) | Pull that brake and shift weight; hold to circle |
| ◀ + ▼ (or ▶ + ▼) | Deep inner brake: hold it and the wing engages into 360s, nose to the ground. Let go to swoop out |
| ▲ (or W) | On the ground: hold it to raise the wing, run and take off (tap ▼ as the wing arrives for a clean one). In the air: speed bar, about 54 km/h, up to 60 with upgrades |
| ▼ (or S, Space) | Both brakes; flare just above the ground. Holding full brake for about 3 s stalls the wing, except near the ground |
| F | Pull the A risers: collapses the front of the wing. With ◀ or ▶: folds that side |
| TAB or U | Big ears: fold both wing tips in, and out again |
| ▲ + ▼ in the air | Deep stall: hands parked just short of the stall. Add ◀ or ▶ for a helicopter, let go to fly again |
| E or Shift | Boost (once unlocked) |
| V | Maps: choose where to fly |
| T | Hangar: spend feathers on the skill tree |
| L | Peak names on or off |
| Two fingers on the trackpad, or drag | Turn the camera around the pilot; in first person, look around |
| Pinch, or mouse wheel | Zoom in and out |
| X, or double-tap with two fingers | Camera back to normal |
| G | Next wing, on the title screen: PI ULS White or Spectra, Eiko 2, Koyot 5 P, Hiko P, mini |
| C | Chase or first-person view |
| B | Air ahead (live), whole-day windgram (the flight waits while you read it), hidden |
| O | Settings: display, world, picture, HUD, sound; a flight waits meanwhile |
| K or ? | All controls on one screen; a flight waits meanwhile |
| ◀ ▶ on the title screen | Weather: fine day, dusk, windy or overcast |
| H | Threads of moving air near you, on or off |
| J / M | Music on or off / mute everything |
| P / R / N | Pause / restart, with a report of the run / new valley (or new gaps and wind on a real map) |

Letter positions are physical, so on AZERTY use ZQSD.

**Keyboard styles** (Settings, Controls). *Progressive*, the default: you lean at once, and the longer you hold a key the deeper the hand goes. *Pilot*: the arrows only lean, A and D (Q and D on AZERTY) are your left and right hand, S pulls both. *Simple*: on or off, the wing does the rest.
**Gamepad**: left stick leans and steers, up is the speed bar, down both brakes; L2 and R2 are the left and right hand. A chooses, B big ears, X front collapse, Y first person, R1 boost, L1 windgram, right stick looks around. *Triggers brake* in the settings leaves only leaning to the stick.
**Joystick**: X and Y as the left stick, twist looks around, hat for the menus, buttons 1 to 6: choose, ears, front collapse, first person, boost, pause.

**Tips.** Orange threads near you show rising air, blue ones sinking air: circle where they are strongest and listen to the vario beep.
From further away, look for circling birds, growing clouds, and dust and leaves whirling on the ground.
Each valley has 12 gaps (14 on the real maps) to fly through: gates of two masts with tall orange flags. A marker shows the
distance to the next one and its flags turn green once flown. Golden gaps are narrower and worth more. Chain gaps within 40 s for a combo (up to x5).
Touch a mast, even with a wing tip, and it falls over: that gate is lost, so line up early.
Flying below 20 m scores low-pass points, and every full 360 scores too. 360s need at least 45 m of height to engage, and cost up to about 27 m per second.
The panel at the bottom shows both brakes, the speed bar and your weight shift as they really are. Land softly near the target; a crash halves your score.

**Flying.** The wing is simulated from forces: lift, drag, G-load, a roll pendulum and a pitch pendulum. Speed is energy: leave a 360 fast and it swoops back up, then the wing shoots ahead of you. Catch it with a dab of both brakes as it passes over your head, or the front folds.
Lean left and right in rhythm and the swings grow by themselves; add the inner brake as the wing dives and they become wingovers.
**Barrel rolls** are not scripted: one equation moves the wing from level flight right over the top. Brakes push with the square of the airspeed, damping grows with it, and the pilot is a pendulum on the lines.
So speed and rhythm decide. Hold turn + brake about 2.5 s until the wing dives, swing to the other side and hold; "Energy!" means it will carry. Let go as it comes round, or keep holding for another.
The mini, on short lines, snaps round in about 1.5 s; the classic wing needs a longer swing, takes about 2.5 s and pulls over 4 G. Too slow and it tips into a spiral; hesitate upside down and the lines go slack. You need about 90 m of height.
The wing flies as 14 slices (`Sources/Canopy.swift`), each in its own air at its own angle of attack. The edge of a thermal lifts one side and loads one riser more. Where the air drops away the tip goes soft, then folds:
a little or most of a side, depending on how hard and how sudden. It pulls the wing round and fills again from the middle outwards, sooner with some brake. A little brake protects it, full bar exposes it.
Yaw swings like a weathervane. Fly very slowly and then let one hand up, and the other half stalls: a flat spin, until both hands are up.
Hold a 360 and it winds up to more than 5 G at about 27 m/s down; let go and it takes about 2 s and 60 m to come out. A stalled wing falls behind you and stays stalled until you raise your hands,
then dives forward: brake to catch it, or the front collapses. Full speed bar in sinking air can also collapse it.

**The air** (`Sources/Air.swift`) is one model used by the wing, the pictures and the instruments: weather wind that grows and turns with height, valley breeze,
slope breeze, ridge lift, sinking and turbulent air behind ridges, and thermals. Thermals grow from the ground, lean with the wind, wander, and die under their cloud; the sun and the hour set their strength.
The wind panel lists each part where you are, draws weather wind (cream), valley breeze (blue) and their sum (orange) on a wind rose, and says in words how to read it.
"Air ahead" is a live cut through the air along your heading: ground, rising and sinking air, thermals leaning with the wind, clouds, and both winds at each height. The windgram shows the climb and wind to expect by hour and height.

**Other wings** (`Sources/Wing.swift`) use the makers' published size, cells and span; how each flies is our reading of its class, not a measurement. Eiko 2 21 (SUPAIR, EN A, 38 cells): handy and playful. Koyot 5 P 24 (NIVIUK, EN A, 39 cells): calm and hard to fold. Hiko P 20 (NIVIUK, EN B, 55 cells): glides furthest, reacts sharpest, folds sooner. Their names belong to SUPAIR and NIVIUK.

**Deep stall and helicopter.** Hold ▲ + ▼ (or stall the wing fully, then raise your hands half way): the wing hangs open above you and sinks at nearly 7 m/s without flying. From there one hand deep and the other a little higher makes that half fly round the other, flat, like a rotor: ◀ or ▶ on the keyboard, the stick to one side on a gamepad. Every turn scores 80 points. Let go and the wing dives to fly again: catch the surge. It needs height, and stops by itself close to the ground.

**Big ears** fold both tips in by hand: nearly three times the sink, more with the bar, without turning. Your hands are busy, so steer by leaning.

**Collapses.** A folded side pulls the wing round, and the faster it flies the harder: lean to the open side and brake it a little, and it holds straight and refills. After a front collapse the wing snaps open and shoots ahead: a touch of brake catches it. A big fold at speed can catch a tip in the lines (a cravat): lean away and pump the brake on that side.

**Flight report** (`Sources/Board.swift`): every run ends with one, also a run you stop with R, N or another map: time, distance, height lost, speeds, glide, climb and sink, G, 360s and folds, height and speed over time, the way flown from above, and the points. Point at a chart to read any moment. A stopped run scores nothing.

**Weather** (`Sources/Weather.swift`) is chosen on the title screen and changes the air as well as the light: dusk starts at 19:00 with soft lift from the warm ground, windy days give ridge lift and rough lee sides, overcast ones weak thermals.

**The wing** is modelled on the ADVANCE PI ULS (38 cells, size 22 dimensions) in both its colourways, White and Spectra (green and black). Every line ends in a tab on a rib, and the pattern runs unbroken from cell to cell.
The mini wing is our own design, white with pastel orange and blue: 7.7 m across, about 70 km/h hands up and close to 100 on the bar. It glides under 4 to 1, so 700 to 800 m of height last two and a half to three minutes, less on the bar.
Unofficial fan model: ADVANCE and PI are the maker's names, so don't distribute it as an official product.

**Drawing** (`Sources/Screen.swift`). SceneKit draws the world at part of the screen's pixels (77 % of width and height by default), Apple's MetalFX rebuilds the full picture, and the instruments are drawn on top at full sharpness. Edge samples and depth stay in the GPU's tile memory. With *Steady frame rate* on, the resolution follows the measured GPU time. Trees behind a mountain are left out.

**Rendering.** SceneKit on Metal: physically based materials, sky lighting, HDR, ray-marched clouds, GPU grass and trees. The sky is sunlight scattered by clear air, computed in high dynamic range for the height you fly at; it also lights the scene. The light in the air is volumetric (`Sources/Volume.swift`): each frame the GPU fills a 3D grid with haze and valley mist and checks for every cell whether a mountain or a cloud hides the sun. That gives shafts of light, glowing haze and mist on everything.
Clouds are marched through 3D noise with light scattering inside them, and their shadows on the ground are their own. The lake mirrors the mountains. Shade under trees, along walls and in gullies is worked out once while loading. Shaders are in `Sources/Look.swift`, the trees' in `Sources/Trees.swift`, the wing's in `Sources/Glider.swift`.
Trees come in eight species and are drawn to 3.4 km; the list that draws them is also the one you can hit.

**Settings** (`Sources/Settings.swift`): four quality presets or each part by itself (resolution, upscaling, edges, frame rate, shadows, ambient occlusion, trees, grass, clouds, ground, haze), picture controls, HUD size from 60 to 160 % and which instruments show. Changes appear at once behind the panel. They are kept when the game is updated. Only if an update changes the set of settings itself do they go back to the defaults, and the title screen says so. A new setting is one line in `Settings.pages` plus the place that reads it.

**Hangar.** Every flight earns 1 feather per 10 points. Spend them on 16 upgrades in four branches: Wing, Gear, Pilot and Boost.
Skills unlock from top to bottom; Comp Wing and Afterburner also need a neighbouring branch. New gear shows on the model.
Costs and effects live in `Sources/Progress.swift`.

The game opens full screen; `--window` keeps it in a window. `Parapslop --seed 42` opens a given valley. For development: `--sim 40` flies a bot through 40 valleys,
`--perks all` equips everything in `--sim` and `--shot`, `--wing eiko` picks a wing, `--spiral` and `--polar` print speeds, 360s, glide and flares, `--selftest` checks the hangar rules, `--gaps` flies straight through every gap of 30 valleys, `--thermal` checks that thermals are climbable, `--launch` tests take-offs and landings, `--air` prints every part of the wind by hour and height, `--rough` counts collapses, `--canopy` folds and spins the wings, `--rolls` measures how each wing leans and which swings carry it over the top, `--music out.wav` records a minute of the music, `--shot out.png --seed 1 --time 60` renders a frame offscreen (`--bench` adds GPU times).

## Real maps
Aiguille du Midi (Chamonix), Sur Cou (La Roche-sur-Foron), Col de la Forclaz (Lac d'Annecy), Plaine Joux (Passy) and Saint-Hilaire (Chartreuse) use real heights, tree cover, aerial photos, buildings, lifts and peak names at true scale, 9.6 km across with a 32 km backdrop. Heights are every 4 m, and every metre around launch and landing.
From afar the ground is the aerial photo. Closer in the photo only gives the colour, and scanned materials (grass, earth, gravel, scree, rock, snow, asphalt; `Sources/Cover.swift`) give the surface. Roads are drawn from their surveyed lines, roofs from their average colour.
Ground materials: Poly Haven, CC0, packed by `tools/materials.py`.
Data: © IGN, LiDAR HD, RGE ALTI, BD ORTHO and BD TOPO, Licence Ouverte 2.0. Saint-Hilaire has its two main take-offs, Sud and Nord; choose one on the title screen. They and the landing field at Lumbin are where OpenStreetMap (© OpenStreetMap contributors, ODbL) marks the FFVL sites. Launch and landing positions are approximate: this is a game, not a flight-planning tool.

`python3 tools/maps.py [midi|surcou|forclaz|plaine|hilaire]` downloads and rebuilds `Maps/`, or only adds the sharp heights with `--detail`, or roads and backdrop photo with `--roads` (needs `curl` and ImageMagick); add a place by adding a line to `MAPS` there and its id to `RealMap.ids`.
Add `--map midi` to any development command to run it on a real map; `--atlas` shows the map menu `--clock 0.8` moves the sun, `--weather dusk` picks the weather `--help` shows the controls, `--settings 0` opens a page of the settings and `--set shadows=0,hud=1.4` changes any of them.
