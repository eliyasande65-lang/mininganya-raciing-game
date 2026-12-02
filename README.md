# MINI NGANYA (starter)

## Open it
1. Run Godot. In the Project Manager click **Import**, pick `project.godot`, then **Import & Edit**.
2. Press **F5** (or the Play button, top right) to run the game.

## Controls (PC)
W / Up = accelerate, S / Down = brake and reverse, A D / Left Right = steer,
Space = handbrake, R = reset car. Click GARAGE for upgrades, repair and paint.
On a phone, the on-screen < > BRAKE GAS zones work with several fingers at once.

## Where things are
- scripts/car.gd        car physics, upgrades, damage
- scripts/main.gd       track, scenery, camera, race and KSh prize
- scripts/hud.gd        screen display, touch controls, garage
- scripts/game_data.gd  money, upgrades, saving

## Build the APK (GitHub Actions)
1. Create a new GitHub repository and upload everything in this folder
   (including the hidden `.github` folder and `export_presets.cfg`).
2. Open the **Actions** tab. The "Build MINI NGANYA APK" workflow runs by itself,
   or press **Run workflow**.
3. When it turns green, open the run and download **MINI-NGANYA-apk** at the bottom.
   Unzip it and install `MINI-NGANYA.apk` on your phone.

## Cars and circuits
- Open **SETTINGS** to choose Classic Oval, Mountain Run, City Junctions, or Figure Eight. Selecting a circuit reloads the race using the saved choice.
- From Settings, choose **OPEN GARAGE / CAR DEALER** to buy or select vehicles. Ferrari 288 GTO is the starter car; Land Rover Evoque and Volkswagen Jetta GLI can be purchased. Ownership and selection are saved.
- The Ferrari, Land Rover and Volkswagen GLBs are also used by the opponents and parked traffic; the older opponent vehicles are no longer selected by the race engine.

## Graphics assets and credits
- Grass ground: `Texture/patchy-grass-and-dirt-2k.jpg`.
- Road model: “Road_ Avenue_ street” by ahmagh2e, Sketchfab, CC BY 4.0 — https://sketchfab.com/3d-models/road--avenue--street-7f657c3eceb343ceaf5e542c50dab27a
- Tree model: “Tree” by Epic_Tree_Store, Sketchfab, CC BY 4.0 — https://sketchfab.com/3d-models/tree-c25e5fc2bfa54d24a165a8a207c0a6d7
- Ferrari 288 GTO by Ddiaz Design, Sketchfab, CC BY-NC-SA 4.0 — https://sketchfab.com/3d-models/1985-ferrari-288-gto-db4c6e1b648c410582135ba70729f0b6
- Land Rover Range Rover Evoque by twr422, Sketchfab, CC BY 4.0 — https://sketchfab.com/3d-models/2023-land-rover-range-rover-evoque-f9997207d55d4f5eb9d02240986bd07f
- Volkswagen Jetta GLI by Ddiaz Design, Sketchfab, CC BY-NC-SA 4.0 — https://sketchfab.com/3d-models/2025-volkswagen-jetta-gli-3708a8c3ccd84b7299ab294b33ec3f22

**License note:** Ferrari and Volkswagen assets are non-commercial ShareAlike. Check those terms before commercial release; any adapted versions may need to be shared under the same license.
