# Changelog

## v1.0.0-ios (2026-12-18)

### Added
- Initial native iOS / iPadOS (ARM64 + Metal) port of *The Sims 2: Legacy Collection*.
- ANGLE (OpenGL ES 3.0 -> Metal) rendering with automatic GLSL 3.10 -> 3.00 shader rewriting.
- Native 48 kHz CoreAudio (`AudioQueue`) backend.
- Full multi-touch control scheme (1:1 2-finger pan, pinch zoom, 2-finger right click, 3-finger axis-locked 3D orbit/tilt, floating HUD toolbar, and iPadOS keyboard support).
- Zero-extraction `game.zip` + `game.zmi` mounting and ASTC 4x4 texture cache support.
- iPadOS Game Mode (`GCSupportsGameMode`), Game app category, custom app icon, and clean `The_Sims_2_iOS_Lite_v1.0.0.ipa` packaging without bundled EA binaries.

## v2.0.2 — PlumbobRev (2026-12-23)

### Changed
- **One file check instead of two:** the Home tab had "Check files again" (silent) and "Verify game.zip integrity" (a popup full of payload numbers). They are now a single **Check files** action that reports every required file with its size, the packs in the index, the packs installed as loose folders, the free space and the integrity result for `game.zip` + `game.zmi`.
- **In-game toolbar became a sidebar:** the top-right icons are now a vertical panel that expands downwards and collapses upwards, and every row shows the icon **and** its name (Orbit, Rotate camera, Pause, Speed 1x/2x/3x, Keyboard, Save, Keys) in the launcher language.

### Added
- **Delete save profile:** each non-default profile row has a trash button that removes the profile from the index and deletes its folder, switching back to Default when the removed profile was the active one.

### Fixed
- **Profile rows show their state:** each row now carries its size (`1,2 GB`) or `empty`, so deleting a save is visible instead of leaving the row unchanged.

### Removed
- **Leave-to-launcher button:** the port cannot hand control back to the launcher without closing the app, and the system gesture already does that, so the `🏠` row was dropped. The `👁` hide button also went away, since the panel itself collapses.

## v2.0.1 — PlumbobRev (2026-12-23)

### Added
- **Version in the launcher:** the Home signature card now shows `PlumbobRev v2.0.1 · build 20001`, read from the bundle, so a build can be identified without guessing.
- **Delete save:** a destructive "Excluir save do perfil ativo" action in the saves card. It asks for confirmation, states the profile name and the size that will be erased, and reminds you to back up first. Language and disabled-pack choices are kept.
- **Expansion needs a new save:** the Expansions tab and the pack import result now warn that the game records which packs a save uses when the save is created, so a newly enabled pack only applies to a new save or neighborhood.
- **In-game HUD:** `🏠` leaves the game (asks for confirmation, then warns that the game was not saved and offers "Salvar e sair", "Sair sem salvar" or Cancel), `💾` updates the save snapshot, and `📖` opens the key reference sheet with the same groups the launcher shows.

### Changed
- **"Verificar arquivos novamente" answers back:** it used to only refresh the labels. It now shows a report with each required file and its size, the packs in the index, the packs installed as loose folders, the free space and the final verdict.
- **HUD cleanup:** the wall-visibility button was removed — it sent `HOME`, which has no binding in the game. The remaining buttons (`🎥` orbit, `↻` rotate, `⏸` pause, `1x`/`2x`/`3x`, `⌨️` keyboard, `👁` hide) all map to working shortcuts.
- **Version metadata:** `CFBundleShortVersionString` moved from `0.5.0` to `2.0.1` with `CFBundleVersion` derived from it (`MAJOR*10000 + MINOR*100 + PATCH`) and a `PLUMBOBREV_VERSION` override for CI. `CFBundleLocalizations` now declares `en`, `pt-BR` and `es`.

### Notes
- The save snapshot copies what the game has already written to disk. Progress that only exists in memory still requires the game's own Save.

## v2.0.0 — PlumbobRev (2026-12-21 onward)

Compared with the Wahadinho port at the shared base commit [`609fe1c`](https://github.com/Wahadinho/The-Sims-2-iOS-The-Sims-2-Legacy-Collection-for-iPad-OS/commit/609fe1c854), this repository adds or improves:

### Added
- **Expansion ZIP import fixed:** a hand-made `EP7.zip` used to extract and then fail at the end because the check demanded exactly `<pack>/TSData/Res/Objects.package`. It now accepts any DBPF `.package` under `<pack>/TSData`, promotes a duplicated wrapper folder (`EP7/EP7/TSData`), and falls back to the archive name when the ZIP has no `EPx` folder (`TSData` at the root, file named `EP7.zip`). A pack is never rejected for this check any more: when no DBPF is found the files are installed anyway and the alert warns about what the archive contained. The installed-pack status uses the same relaxed rule, so the switch enables after the import.
- **Launcher layout pass:** the Home tab carries a "Made by CodeByEl" signature; the expansions guide, the credits and the licenses now use section headings, wider line spacing and a slightly larger body font instead of one dense paragraph, and the pack names match that size.
- **Real keyboard reference:** the Controls card is grouped by device (touch, mouse/trackpad) and by game context (camera, cameraman mode, live mode, buy/build, text and console), with the actual The Sims 2 shortcuts on key chips — `,`/`.` rotate, `+`/`-` zoom, `Tab` for cameraman mode, `Space` for the next Sim, `H`/`E`/`R`/`T`/`G`/`J` tools, `Ctrl+Z`/`Ctrl+Y`, `Ctrl+Shift+C` for the cheat console — plus a note that pause and speed stay on the in-game time buttons.
- **One-ZIP game import:** the launcher now accepts a single ZIP of the game installation (`Base/`, `EP1..EP9/`, `SP1..SP8/`, optionally `EP9/TSBin`), validates the layout, writes `game.zip` and generates its `game.zmi` index on the device, and installs `Sims2EP9.exe`/`ijl15.dll` into `Sims2/runtime` when they are inside the archive. Stored entries keep their offsets (no repack); compressed entries are unpacked into the same file. Handles ZIP64 archives above 4 GiB, wrapper folders and root-level base games.
- **Integrity check:** a launcher action re-validates the installed `game.zip`/`game.zmi` pair and lists the indexed packs.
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
