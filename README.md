# PlumbobRev - The Sims 2: Legacy Collection for iOS / iPadOS

**PlumbobRev** is an independently maintained, enhanced iOS/iPadOS port of **The Sims 2: Legacy Collection**. It builds on the iOS port by [Wahadinho](https://github.com/Wahadinho/The-Sims-2-iOS-The-Sims-2-Legacy-Collection-for-iPad-OS), which in turn builds on the static recompilation work in [phys-winner/pc_decomp_ts2](https://github.com/phys-winner/pc_decomp_ts2).

PlumbobRev adds a native game launcher, on-device file and save management, named save profiles, refined iPad controls, and performance diagnostics. See [CHANGELOG.md](CHANGELOG.md) for the enhancements made in this project compared with its shared starting point.

[**View the PlumbobRev repository**](https://github.com/CodeByEl/PlumbobRev---The-Sims-2-iOS-iPadOS-port) · [**Support development on Ko-fi**](https://ko-fi.com/codebyel)

> **Legal notice:** This repository does not include copyrighted game assets, textures, executables, or EA binaries. You must supply files from your own legal copy of **The Sims 2: Legacy Collection**, Steam build `18015495` (April 10, 2025).

## Requirements

- iPadOS or iOS 15 or later, on a device with a Metal GPU. **iPad is the target device.**
- Your own legal copy of **The Sims 2: Legacy Collection** (Steam build `18015495`). No game files are included.
- **iPhone works, but it is not the target.** The game interface was designed for a tablet, so on a
  phone raise **Game interface size** in the launcher (Settings tab) or the 📐 row in the in-game
  panel to 150% or more.

## Screenshots

| In-game | In-game | In-game |
| :---: | :---: | :---: |
| <img src="screens/IMG_0519.PNG" width="100%" /> | <img src="screens/IMG_0520.PNG" width="100%" /> | <img src="screens/IMG_0522.PNG" width="100%" /> |

## What this project adds

- **Native launcher:** Guided setup, game-file import and checks, progress and status messages, and a play button.
- **Game file management:** Imports the required game archives and executable files into the expected locations.
- **Expansion management:** Imports and removes supported expansion and stuff packs, with extraction progress, free-space checks, and rollback of the previous installation if the copy fails. A pack archive is accepted in more than one layout (see below) and is never rejected because of where its core package sits.
- **Save management:** Creates, shares, restores, and removes backups of user data.
- **Save profiles:** Create named profiles with either empty saves or a copy of the active profile, then switch between them without overwriting existing saves. Existing saves stay in the default profile; backups and restores use the selected profile.
- **Touch and pointer refinements:** Improves game-view input handling for touch, physical keyboards, trackpads, and mouse pointers.
- **Controls reference:** The launcher's settings list the game's own shortcuts, grouped by device (touch, mouse and trackpad) and by context (camera, cameraman mode, live mode, buy and build, text and console), so the keyboard stops being guesswork.
- **Placement controls:** On-screen controls for adjusting placement height, rotating, confirming, and cancelling.
- **Performance diagnostics:** An optional live FPS counter in the game's upper-left corner, plus optional FPS, memory, and thermal reporting in `perf.log`.
- **Render resolution:** Choose native resolution or 75%, 50%, and 25% render scale in launcher settings. The selection applies the next time the game starts.
- **Interface size:** The port already carried the same UI scale the Android build exposes (`S2_UI_SCALE`, 100 to 300 percent). It is now a slider in two places, the in-game 📐 row and the launcher's Settings tab, with a reset to the default 100%. The in-game one applies live; the launcher one is applied a few seconds after the game starts.
- **Localized preferences:** Launcher interface and language selection for Portuguese, English, and Spanish.
- **Update notice:** The launcher asks GitHub for the latest release and, when it is newer than the installed build, shows a card with the two version numbers and a button that opens the release page. *Not now* hides it for an hour; *Don't remind me again* hides it for that version only. A manual check lives in Settings.
- **App packaging:** The IPA package includes launcher music and license notices.

## How the iOS port works

The iOS port adapts the game's statically recompiled x86 code and Android-oriented runtime to ARM64 iOS/iPadOS:

- **Darwin and Mach-O compatibility:** Uses an iOS-safe guest address-space base, Mach-O shim registration, and compatibility bridges for Linux/POSIX calls that differ on Darwin.
- **Graphics:** Runs the game's OpenGL ES renderer through ANGLE's Metal backend. A runtime shader rewriter adapts GLSL ES 3.10 shaders to GLSL ES 3.00, and post-link bindings connect the game's uniform buffers and textures. The launcher can lower the Metal drawable resolution while retaining the device's native display scale.
- **Audio:** Uses a native 48 kHz CoreAudio `AudioQueue` backend for stereo PCM output.
- **Game data and textures:** Mounts `game.zip` with its `game.zmi` index without extracting the full archive, and supports ASTC 4x4 texture data.
- **iPad interaction:** UIKit translates touch, keyboard, trackpad, and mouse input into game controls. The launcher also uses the Files app document interface to import user-provided game files.

These are the technical foundations of the iOS port; Wahadinho and the upstream projects are credited below. PlumbobRev's changes on top of the shared starting point are summarized in the changelog.

## Camera and gameplay controls

The port supports touch controls for gameplay and camera navigation. The camera gestures are part of the original iOS port; this project continues to refine input handling and adds or improves pointer and keyboard interactions.

| Gesture or control | Action |
| :--- | :--- |
| **One-finger tap** | Left click, with hover before clicking so menus and buttons register |
| **Hold and drag** | Left-click drag for tools, walls, floors, terrain, and sliders |
| **Two-finger drag** | Pan the camera across the lot or neighborhood |
| **Two-finger pinch** | Zoom the camera |
| **Two-finger quick tap** | Right click |
| **Three-finger gesture** | Orbit or tilt the camera |
| **Camera HUD button** | Toggle one-finger camera orbit and tilt |
| **Placement HUD** | Adjust height, rotate, confirm, or cancel object placement |
| **Keyboard button** | Open the iPad keyboard for text entry |
| **Trackpad or mouse** | Move the pointer and interact using pointer input |
| **Trackpad, two-finger swipe sideways** | Rotate the camera |
| **Trackpad, two-finger swipe up or down** | Zoom in and out |
| **Trackpad, two-finger swipe up or down starting on the right edge** | Tilt the camera (angle) instead of zooming |
| **Trackpad, hold `Option` or `Shift` and swipe** | Tilt the camera instead of zooming |

The in-game HUD also provides controls for wall visibility, object rotation, pause, and game speed. Exact gestures and available controls may vary with device and game context.

A physical keyboard is forwarded to the game unchanged, so the game's own shortcuts apply. The launcher lists them under **Settings → Controls**; the camera keys are:

| Keys | Action |
| :--- | :--- |
| `,` and `.` | Rotate the camera |
| `+` and `-` | Zoom in and out (the mouse wheel and trackpad scroll do the same) |
| `Ctrl` + right click, or the middle mouse button | Rotate and tilt the camera |
| `Option` or `Shift` + two-finger trackpad swipe | Tilt the camera instead of zooming |
| `Enter` | Focus the selected Sim |
| `Tab` | Cameraman mode: `WASD` moves, `Q`/`E` lower and raise, `Tab` or `Esc` leaves |
| `Space` | Switch to the next Sim in live mode |
| `F5` | Game options |
| `Ctrl+Shift+C` | Cheat console |

Pause and speed stay on the in-game time buttons.

### In-game HUD

The top-right corner holds a sidebar with icon **and** name, so nothing has to be guessed. Tap
**Collapse** to fold it upwards and **Options** to bring it back.

| Row | Action |
| :--- | :--- |
| 🎥 Orbit | Toggle one-finger camera orbit and tilt |
| ↻ Rotate camera | Rotate the camera (`,`) |
| ⏸ Pause | Pause (`P`) |
| 1x / 2x / 3x | Game speed (`1`, `2`, `3`) |
| ⌨️ Keyboard | Switch the iPad keyboard on and off |
| 💾 Save | Update the save snapshot (copies what the game already wrote to disk into Backups) |
| 📖 Keys | Key reference sheet |
| 📐 Interface | Interface size slider, 100% to 250%, applied live and kept by the game |

## Using the launcher

1. Install an IPA built from this repository using a supported sideloading tool.
2. Open the app and choose **Import game files (ZIP)**.
3. Select one ZIP holding your legally obtained game installation, with the Legacy Collection layout:
   - `Base/`, `EP1/` … `EP9/`, `SP1/` … `SP8/` folders (a wrapper folder around them is fine);
   - optionally `EP9/TSBin/Sims2EP9.exe` and `EP9/TSBin/ijl15.dll`.
4. Review the summary the launcher shows (packs found, size to unpack, binaries detected) and confirm.
5. Follow the progress, then choose **Play**.

The launcher inspects the ZIP, checks the layout (base game and EP9 are required), writes `game.zip` and its `game.zmi` index in the locations the port expects, and installs `Sims2EP9.exe` and `ijl15.dll` into `Sims2/runtime` when the ZIP carries them. Files that are already stored keep their offsets, so an uncompressed archive is indexed without being copied; compressed entries are unpacked into the same file, which needs free space equal to their uncompressed size. Select `game.zip`, `game.zmi`, `Sims2EP9.exe` and `ijl15.dll` together instead when you already have the prepared files. **Verify game.zip integrity** re-checks the installed pair at any time.

### Importing expansions

Use the **Expansions** section to import a supported `EPx`/`SPx` folder packed as a `.zip`. Three layouts are accepted:

| Archive | Contents |
| :--- | :--- |
| `EP7.zip` | `EP7/TSData/...` (the recommended one) |
| `EP7.zip` | `EP7/EP7/TSData/...` — a duplicated wrapper folder is flattened |
| `EP7.zip` | `TSData/...` at the root — the archive name supplies the pack code |

The pack is installed into `Sims2/game/EPx`. Every `.package` file with a `DBPF` signature under `TSData` confirms the content; when none is found the archive is still installed and the alert warns about what it contained, instead of rejecting the import. Import one archive per pack: the same pack appearing in two selected archives is refused, and a failed copy restores the previous installation.

### Saves

In **Saves**, create an empty profile or copy the active profile, then select the profile to use on the next game launch. Existing saves are kept in the default profile. Backups and restores apply to the selected profile. The launcher also provides language preferences and an optional performance-log switch.

### Importing expansions

Use the **Expansions** section to import a supported `EPx`/`SPx` folder packed as a `.zip`. Three layouts are accepted:

| Archive | Contents |
| :--- | :--- |
| `EP7.zip` | `EP7/TSData/...` (the recommended one) |
| `EP7.zip` | `EP7/EP7/TSData/...` — a duplicated wrapper folder is flattened |
| `EP7.zip` | `TSData/...` at the root — the archive name supplies the pack code |

The pack is installed into `Sims2/game/EPx`. Every `.package` file with a `DBPF` signature under `TSData` confirms the content; when none is found the archive is still installed and the alert warns about what it contained, instead of rejecting the import. Import one archive per pack: the same pack appearing in two selected archives is refused, and a failed copy restores the previous installation.

### Saves

In **Saves**, create an empty profile or copy the active profile, then select the profile to use on the next game launch. Existing saves are kept in the default profile. Backups and restores apply to the selected profile. The launcher also provides language preferences and an optional performance-log switch.

To access app documents through Files, launch the app once and open **Files → On My iPad → The Sims 2**. Startup and runtime diagnostics are written to `Sims2/boot.log`; performance data is written to `Sims2/perf.log` when logging is enabled.

## Performance

Reported testing on an iPad with an A16 chip observed 57–60 FPS during Live, Buy, and Build gameplay at native Retina resolution (`2360 Ã— 1640`), with peak memory use between 1.1 and 1.48 GB across the tested neighborhoods and lots. Results depend on the device, iPadOS version, game content, and scene; these figures are not a performance guarantee.

## Build from source

Builds require macOS and Xcode with the iOS SDK. The source build also requires Python 3.11+, Git, the GitHub CLI, and your own compatible game files. Follow [BUILD.md](BUILD.md) for dependency setup, ANGLE retrieval, lifting, compilation, and IPA packaging. The generated IPA does not bundle EA game files.

## Credits

### iOS / iPadOS port

[Wahadinho](https://github.com/Wahadinho/The-Sims-2-iOS-The-Sims-2-Legacy-Collection-for-iPad-OS) created the iOS/iPadOS port that PlumbobRev builds upon.

### Improvements and optimizations

[CodeByEl](https://github.com/CodeByEl) develops [PlumbobRev](https://github.com/CodeByEl/PlumbobRev---The-Sims-2-iOS-iPadOS-port) and its improvements and optimizations. See [CHANGELOG.md](CHANGELOG.md) for details.

### Original project

[phys-winner/pc_decomp_ts2](https://github.com/phys-winner/pc_decomp_ts2) provides the static recompilation project, Win32/D3D9 runtime, GLES renderer, ASTC converter, and Android port that made the iOS port possible.

### ANGLE for iOS

[jm2/angle-ios](https://github.com/jm2/angle-ios) provides the prebuilt ANGLE XCFrameworks with the Metal backend.

### AI-assisted development

AI-assisted development was used in work on the iOS port, including Darwin/Mach-O adaptation, GLES 3.0 shader support, CoreAudio, and UIKit multitouch controls.

### Support development

Support PlumbobRev's development by [CodeByEl on Ko-fi](https://ko-fi.com/codebyel). You can also support the original iOS port author, [Wahadinho on Ko-fi](https://ko-fi.com/wahadinho).

PlumbobRev is an unofficial community project and is not affiliated with or endorsed by Electronic Arts. You must own the original game and provide your own game files. For implementation details, see [IOS_FIXES.md](IOS_FIXES.md); for the project history, see [CHANGELOG.md](CHANGELOG.md).
