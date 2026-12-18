# Changelog

## v1.0.0-ios (2026-12-18)

### Added
- Initial native iOS / iPadOS (ARM64 + Metal) port of *The Sims 2: Legacy Collection*.
- ANGLE (OpenGL ES 3.0 -> Metal) rendering with automatic GLSL 3.10 -> 3.00 shader rewriting.
- Native 48 kHz CoreAudio (`AudioQueue`) backend.
- Full multi-touch control scheme (1:1 2-finger pan, pinch zoom, 2-finger right click, 3-finger axis-locked 3D orbit/tilt, floating HUD toolbar, and iPadOS keyboard support).
- Zero-extraction `game.zip` + `game.zmi` mounting and ASTC 4x4 texture cache support.
- iPadOS Game Mode (`GCSupportsGameMode`), Game app category, custom app icon, and clean `The_Sims_2_iOS_Lite_v1.0.0.ipa` packaging without bundled EA binaries.
