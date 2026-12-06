# MINI NGANYA - update (new world, your 3 cars, real tyres, sound)

## How to install this update
1. Unzip this over your project / GitHub repo (keep your `assets` and `Texture` folders).
2. DELETE the old file `scripts/racing_features.gd` (no longer used).
3. Commit everything, including `Texture/patchy-grass-and-dirt-2k.jpg.import`
   (it turns on mipmaps for the grass so it does not shimmer, and compresses it for phones).
4. The GitHub Action builds the APK as before.

## What changed
- Cars: the player car is built from your .glb. The game turns it to face forward, scales it to
  its real length, finds the four wheels and puts them on real suspension, so the tyres spin, steer
  and sit exactly on the road (no floating). If a model has no separable wheels, it still works
  but the wheels will not spin.
- Roads: a smooth circuit plus side roads that cross it at junctions (zebra crossings, lamps,
  houses), and a huge forest all around. Circuits: Nganya Town, Classic Oval, Mountain Run, Figure Eight
  (SETTINGS button).
- Computer racers: 4 real physics cars that race, dodge, bump and get damaged. Countdown, 2 laps,
  position display, KSh prizes (1st 60,000 ... 5th 5,000). Change TOTAL_LAPS in main.gd.
- Sound: new engine sound (revs with a gearbox feel), crashes and tyre squeal. SETTINGS has a volume slider.
- Dealer: Jetta (free), Evoque, Ferrari. Original paint keeps the model's own colours.

## Performance (phones)
- SETTINGS -> Graphics: Low / Medium / High. Phones start on Medium; if it still lags, choose Low
  (no shadows, fewer trees and houses, lower resolution). The game restarts when you change it.
- The world now builds a piece at a time behind a loading screen, and the engine sound only starts
  after the game appears.
- Wheels: short stiff suspension, and every small part inside a wheel (rim, brake disc, bolts) now
  turns with the tyre.

## If a car shows up as a plain box
The game looks for each model at the path in CAR_CATALOG; if it is not there it searches every folder
for a .glb whose file name contains the car name (jetta, evoque / range_rover, ferrari, police, suv, pickup).
If it still finds nothing, the box car appears and a message on screen tells you which file it wanted.

## Where to tweak (all in scripts/game_data.gd)
- CAR_CATALOG: price, speed, grip, crash toughness, mass, and
  `length` (metres; use if a car looks too big/small), `yaw` (set 180 if a car drives backwards).
- TREE_MODEL, TREE_ANIMATED_MODEL, ROAD_MODEL, GRASS_TEXTURE: file paths of your world assets.


PC testing package workflow: `.github/workflows/package-pc-project.yml` creates a downloadable Godot project ZIP on pushes to this branch.
