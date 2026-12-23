# Changelog

## v1.0.0-ios (2026-12-18)

### Added
- Initial native iOS / iPadOS (ARM64 + Metal) port of *The Sims 2: Legacy Collection*.
- ANGLE (OpenGL ES 3.0 -> Metal) rendering with automatic GLSL 3.10 -> 3.00 shader rewriting.
- Native 48 kHz CoreAudio (`AudioQueue`) backend.
- Full multi-touch control scheme (1:1 2-finger pan, pinch zoom, 2-finger right click, 3-finger axis-locked 3D orbit/tilt, floating HUD toolbar, and iPadOS keyboard support).
- Zero-extraction `game.zip` + `game.zmi` mounting and ASTC 4x4 texture cache support.
- iPadOS Game Mode (`GCSupportsGameMode`), Game app category, custom app icon, and clean `The_Sims_2_iOS_Lite_v1.0.0.ipa` packaging without bundled EA binaries.

## PlumbobRev project improvements (2026-12-21 onward)

Compared with the Wahadinho port at the shared base commit [`609fe1c`](https://github.com/Wahadinho/The-Sims-2-iOS-The-Sims-2-Legacy-Collection-for-iPad-OS/commit/609fe1c854), this repository adds or improves:

### Added
- **Native game launcher:** Added an iOS launcher with setup guidance, game-file import and validation, status and progress feedback, and controls to start the game.
- **Expansion management:** Added importing and removing expansion/stuff packs from ZIP files, with path validation, free-space checks, and extraction progress.
- **Save backups:** Added creating, sharing, restoring, listing, and deleting backups of user data.
- **Save profiles:** Added named, independent save profiles with empty-profile creation, copying from the active profile, and switching at the next game launch. Existing saves remain in the default profile; backups and restores apply to the selected profile.
- **Localization and preferences:** Added launcher text in Portuguese, English, and Spanish, plus language selection and settings for optional performance logging.
- **Performance HUD and logs:** Added optional FPS, memory usage, peak memory, available memory, and thermal-state reporting.
- **In-game FPS counter:** Added a separate optional live FPS display in the upper-left corner of the game screen.
- **Render resolution settings:** Added native, 75%, 50%, and 25% render-scale options.
- **Launcher music:** Added background music with a mute toggle.

### Improved
- **Touch camera and input handling:** Refined touch/gesture and pointer interaction in the game view, including more robust pointer movement and button press/release handling. Added physical keyboard and trackpad/mouse pointer input support.
- **Placement controls:** Added in-game placement controls for adjusting height, rotating, confirming, or cancelling placement.
- **Packaging and app assets:** Updated IPA packaging to bundle launcher music and license notices, and updated the app icon.
- **About and support links:** Expanded project credits with repository links and Ko-fi support buttons for Wahadinho and CodeByEl; removed the Wahadinho repository shortcut from the Home tab.

This entry is scoped to changes in this repository after the shared base. The original port already had its core iOS/Metal rendering, audio backend, archive mounting, and multi-touch camera gestures. Later upstream changes are not attributed here; for example, Wahadinho's subsequent v1.3.0 commit added Buy-mode Anchor controls and Magic Keyboard/Bluetooth mouse support.
