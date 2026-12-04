# iOS Mod Menu Template

A lightweight UIKit overlay mod menu built with Theos. When the app becomes active, it initializes a `UIWindow` overlay with a draggable **MOD** button and opens the menu panel.

## Files

- [Tweak.xm](Tweak.xm) — Entry point (`%ctor`) that shows the menu when the app becomes active.
- [ModMenuView.h](ModMenuView.h) — Public `ModMenuState` and `ModMenuManager` interfaces.
- [ModMenuView.mm](ModMenuView.mm) — Draggable floating button and UIKit mod menu card (toggles + slider).
- [Makefile](Makefile) — Theos build configuration for `arm64`.
- [.github/workflows/build.yml](.github/workflows/build.yml) — GitHub Actions workflow to compile `ModMenu.dylib` without needing a Mac.

## Loading the menu when joining a game

Right now, [Tweak.xm](Tweak.xm) calls `[ModMenuManager showMenu]` 1 second after `UIApplicationDidBecomeActiveNotification`.

To trigger it specifically when joining a game/match instead:
1. Initialize the overlay on launch with `[ModMenuManager setup]` (so the floating button is ready, or skip it until join).
2. Hook the game's join/start method (either via Logos `%hook ClassName` if it's Objective-C, or via `MSHookFunction` / `Dobby` on a C++ function offset) and call `[ModMenuManager showMenu]` inside your hook.

## Building on Windows

### Option A: GitHub Actions (easiest)
1. Push this folder to a GitHub repository.
2. Open the **Actions** tab and run **Build iOS Mod Menu**.
3. Download the `ModMenu-ios-arm64` artifact containing `ModMenu.dylib`.

### Option B: WSL + Theos
1. Install Theos and an iOS SDK inside WSL (Ubuntu).
2. Run `make package FINALPACKAGE=1` in this directory.
3. Grab `ModMenu.dylib` from `.theos/obj/`.

## Injecting into an `.ipa` (Sideloading)

On Windows, you can inject `ModMenu.dylib` directly when sideloading with **Sideloadly**:
1. Open Sideloadly and load your decrypted `.ipa`.
2. Open **Advanced Options** -> **Inject dylibs/frameworks**.
3. Add `ModMenu.dylib` (and ensure CydiaSubstrate/ElleKit injection is enabled if your tweak uses `%hook` / `MSHookFunction`).
4. Start sideloading to your device.
