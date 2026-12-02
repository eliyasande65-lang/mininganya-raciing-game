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
