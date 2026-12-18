# The Sims 2: Legacy Collection — iOS / iPadOS Port

![Platform](https://img.shields.io/badge/Platform-iOS%20%2F%20iPadOS%20(ARM64)-blue?style=flat-square)
![Graphics](https://img.shields.io/badge/Graphics-ANGLE%20(GLES%203.0%20%E2%86%92%20Metal)-orange?style=flat-square)
![Audio](https://img.shields.io/badge/Audio-CoreAudio%2048kHz-green?style=flat-square)
![Performance](https://img.shields.io/badge/Performance-60%20FPS%20Retina-brightgreen?style=flat-square)

An unofficial native **iOS / iPadOS (ARM64)** port of **The Sims 2: Legacy Collection**, powered by static x86-to-C recompilation, **ANGLE (OpenGL ES 3.0 -> Apple Metal)**, **CoreAudio**, and a custom multi-touch camera & UI control layer.

> **Legal Notice:** This repository contains **no copyrighted game assets, textures, or EA binaries**. You must provide your own legal copy of *The Sims 2: Legacy Collection* (Steam build `18015495`, April 10, 2025).

## Screenshots

| Screenshot 1 | Screenshot 2 | Screenshot 3 |
| :---: | :---: | :---: |
| <img src="screens/IMG_0519.PNG" width="100%" /> | <img src="screens/IMG_0520.PNG" width="100%" /> | <img src="screens/IMG_0522.PNG" width="100%" /> |

---

## Measured Performance (iPad A16)

Tested across multiple neighborhoods and live lots in full native Retina resolution (`2360x1640`) with ASTC 4x4 textures:

| Metric | Measured Result |
| :--- | :--- |
| **Frame Rate** | Locked **57–60 FPS** during Live / Buy / Build gameplay |
| **Memory Usage (RAM)** | **1.1 – 1.48 GB** peak across 3 neighborhoods & multiple lots (cleanly released on lot switches) |
| **iPadOS Jetsam Headroom** | **~2.6 GB** free available memory remaining at peak |
| **Thermals** | **Nominal (`0`)** throughout extended sessions — no throttling |
| **IPA Size** | **~55 MB** clean Lite IPA (zero EA binaries bundled) |

---

## Key Highlights & What Was Fixed for iPadOS

- **Full Darwin / Mach-O Adaptation:** Relocated the 32-bit guest memory window to `0x7000000000` (avoiding iOS `PAGEZERO`), migrated ELF `void_shims` to Mach-O `__DATA,__void_shims`, and bridged Linux-only syscalls (`pthread`, `memfd_create`, `mallinfo`, `getrandom`) to Darwin.
- **ANGLE Metal & GLSL 3.10 -> 3.00 Rewriter:** Built a runtime shader rewriter and post-link UBO/sampler slot binder so the game's GLES 3.1 shaders run cleanly on Apple Metal without purple/missing UI artifacts.
- **Native 48 kHz CoreAudio:** Lock-free `AudioQueue` PCM16 output synchronized directly with EA's SND mixer without blocking the main game thread.
- **Conflict-Free Multi-Touch Camera:** Replaced competing `UIGestureRecognizer` handlers (which caused iPadOS to cancel touches mid-pan) with a unified `Sims2MetalView` touch state machine using the engine's native `s2_touch_camera` 1:1 ground panning and axis-locked 3D orbit/tilt.
- **Pie-Menu Safe Clicking:** Added an 18 ms `WM_MOUSEMOVE` hover frame before `WM_LBUTTONDOWN` -> `WM_LBUTTONUP` so in-game buttons and pie menus open reliably without immediately dismissing.
- **Zero-Extraction Archive + ASTC 4x4:** Streams directly from an uncompressed `game.zip` + `game.zmi` index (`zip -0`) with hardware-accelerated ASTC 4x4 textures.
- **iPadOS Integration:** Configured with `GCSupportsGameMode`, `public.app-category.games`, `UIFileSharingEnabled` (Files app access), and custom app icons.

---

## Touch Controls

| Gesture / HUD Button | Action |
| :--- | :--- |
| **1 Finger Tap** | Left click (hover + click so pie menus & UI buttons register cleanly) |
| **1 Finger Hold (>160 ms) + Drag** | Left-click drag (walls, floors, terrain tools, sliders) |
| **2 Fingers Drag** | Smooth native 1:1 camera pan across the lot / neighborhood |
| **2 Fingers Pinch** | Zoom camera in / out |
| **2 Fingers Quick Tap** | Right click (rotate object, cancel menu, follow Sim) |
| **3 Fingers (2 anchor + 1 move)** | Axis-locked 360° camera rotation (horizontal) & pitch/tilt (vertical) |
| **HUD `🎥`** | Toggle 1-finger camera orbit & tilt mode |
| **HUD `🧱` / `↻`** | Cycle walls (`Home`) / Rotate object 45° (`.`) |
| **HUD `⏸` / `1x` / `2x` / `3x`** | Pause & game speed |
| **HUD `⌨️` / `👁`** | Open iPadOS keyboard (names, cheats) / Hide or show toolbar |

---

## Installation (iPad / iPhone)

1. Sideload `The_Sims_2_iOS_Lite_v1.0.0.ipa` via **Xcode**, **Sideloadly**, **AltStore**, **SideStore**, **Feather**, or **TrollStore**.
2. Launch **The Sims 2** once so iPadOS creates its `Files` app directory.
3. Open **Files -> On My iPad -> The Sims 2 -> Sims2/** and copy:
   - `game.zip` and `game.zmi` into `Sims2/`
   - `Sims2EP9.exe` and `ijl15.dll` into `Sims2/game/EP9/TSBin/`
4. Launch **The Sims 2** and enjoy!

> **Troubleshooting:** Startup and runtime diagnostics are written to `Sims2/boot.log`. To enable 5-second FPS/RAM/thermal CSV logging (`Sims2/perf.log`), create an empty file named `perf_enable` inside `Sims2/`.

For full build instructions from source (lifting, compiling, ANGLE setup, and `game.zip` / ASTC creation), see **[BUILD.md](BUILD.md)**. For a deeper technical breakdown of every iOS fix, see **[IOS_FIXES.md](IOS_FIXES.md)**.

---

## Credits & Acknowledgements

- **[phys-winner/pc_decomp_ts2](https://github.com/phys-winner/pc_decomp_ts2)** — Original static recompilation project, Win32/D3D9 runtime, GLES renderer, ASTC texture converter, and Android port that made this iOS/iPadOS port possible.
- **[jm2/angle-ios](https://github.com/jm2/angle-ios)** — Prebuilt ANGLE (Metal backend) XCFrameworks (`libEGL` + `libGLESv2`) for iOS.
- **AI-Assisted Development Note:** This iOS/iPadOS port was developed using AI-assisted workflows and terminal tooling for Darwin/Mach-O adaptation, ANGLE GLES 3.0 shader rewriting, CoreAudio integration, and UIKit multi-touch controls.

## Support

If you enjoy this port and want to support future iOS/iPadOS recompilation projects:
- **Ko-fi:** [https://www.ko-fi.com/wahadinho](https://www.ko-fi.com/wahadinho)
- **Website:** [vrkutak.com](https://www.vrkutak.com)
