# iOS / iPadOS Technical Notes & Fixes

This document summarizes the key engineering challenges and fixes required to bring `pc_decomp_ts2` (originally targeting Linux/Android ARM64) to Darwin/iPadOS ARM64 with Apple Metal.

---

## 1. Darwin / Mach-O Runtime Compatibility (`ios/include/ios_compat.h`, `tools/build_ios.py`)
- **Guest Address Space (`VOID_GUEST_BASE`):** iOS reserves the lower 4+ GB for `PAGEZERO`. Relocated the 4 GB 32-bit Windows guest window to `0x7000000000ull`.
- **Win32 Shim Registration:** Replaced ELF `section("void_shims")` / `__start_void_shims` with Mach-O `section("__DATA,__void_shims")` and `section$start$__DATA$__void_shims` / `section$end$__DATA$__void_shims`.
- **POSIX / Linux Syscalls:** Bridged `pthread_setname_np` (1-arg Darwin signature), `clock_nanosleep`, `gettid`, `getrandom` (`arc4random_buf`), `memfd_create` (`tmpfile()` fallback), `mallinfo`, `O_DIRECT`, and `st_mtim` (`st_mtimespec`) without modifying upstream Android sources.
- **Release Optimization:** Enabled `-DRECOMP_LOCAL_REGS` + `local_xmm=True` for lifted code, removed `-g1` and `-DRECOMP_TRACE`, and applied `strip -x` during packaging.

## 2. OpenGL ES 3.0 -> Apple Metal (`ios/include/ios_gles30_helper.h`)
- **ANGLE Metal Backend:** Linked prebuilt `libEGL.framework` and `libGLESv2.framework` over `CAMetalLayer`, targeting OpenGL ES 3.0.
- **GLSL 3.10 -> 3.00 Rewriter:** Implemented `s2_ios_rewrite_glsl300` to downgrade `#version 310 es`, strip `layout(binding = N)` qualifiers, and remove `layout(location = N)` from `io_*` varyings while preserving vertex inputs and fragment outputs.
- **Post-Link Slot Binding & Purple-Screen Fix:** Added `s2_ios_bind_gles30_slots` to bind UBOs (`S2R_VS_CONST`, `S2R_PS_CONST`, `S2R_FF`, `S2R_PORT`) and samplers after `glLinkProgram`. Disabled `S2_PROGRAM_CACHE=0` because ANGLE's cached program binaries did not preserve post-link uniform/sampler bindings, which previously caused a purple UI screen on reload.

## 3. CoreAudio Backend (`ios/ios_audio.c`)
- Replaced Android's `AAudio` with Apple's `AudioQueueNewOutput` at 48 kHz stereo PCM16 reading directly from the game's lock-free guest FIFO (`void_audio_want` / `void_audio_region` / `void_audio_commit`).

## 4. Multi-Touch Camera & Pie-Menu Fixes (`ios/ios_platform.m`, `ios/ios_metal_view.m`)
- **Pie-Menu Hover Requirement:** *The Sims 2* expects `WM_MOUSEMOVE` hover before `WM_LBUTTONDOWN`. Added an 18 ms hover step before click down/up so pie menus and UI buttons stay open reliably.
- **Fixing Interrupted 2-Finger Camera Pan:** `UIPinchGestureRecognizer` defaults to `cancelsTouchesInView = YES`, which fired `touchesCancelled:` ~1 second into a 2-finger pan whenever fingers slightly drifted apart. Removing `UIPinchGestureRecognizer` and unifying pan (`s2_touch_camera`), pinch zoom (`void_input_mouse_wheel`), 2-finger right-click, and 3-finger axis-locked 3D orbit/pitch inside `Sims2MetalView` resolved all gesture conflicts.
- **iOS/iPadOS App Packaging:** Added `UIWindowSceneDelegate`, `GCSupportsGameMode`, `public.app-category.games`, `UIFileSharingEnabled`, and automatic `sips` icon generation from `icon.png`.
