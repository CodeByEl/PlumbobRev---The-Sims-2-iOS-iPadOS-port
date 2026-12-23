# Building The Sims 2 for iOS / iPadOS

## Prerequisites (macOS)

- **Xcode** with the iOS SDK (`iphoneos`) installed
- **Python 3.11+** and **GitHub CLI (`gh`)**
- Legal copy of **The Sims 2: Legacy Collection** (Steam build `18015495`, April 10, 2025)

## 1. Setup Environment & Submodules

```bash
git submodule update --init --recursive
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt
cp port.example.json port.json
mkdir -p original
```

Place your `Sims2EP9.exe` and `ijl15.dll` (from `EP9/TSBin/`) into `original/`.

## 2. Fetch ANGLE for iOS (Metal)

```bash
./tools/fetch_angle_ios.sh
```

## 3. Lift & Compile for iOS ARM64

```bash
# Lift x86 binaries to C
python -X utf8 -B tools/lift_sims2.py --jobs 8

# Compile static ARM64 library (libsims2_ios.a)
python -X utf8 -B tools/build_ios.py --jobs 8

# Link with ANGLE & package clean The_Sims_2_iOS_Lite_v1.0.0.ipa (no EA binaries bundled)
python -X utf8 -B tools/package_ios.py
```

The final IPA is written to `build/ios-arm64/The_Sims_2_iOS_Lite_v1.0.0.ipa`. For fast iterative host/UI rebuilds (~2 seconds):

```bash
./tools/rebuild_ios.sh
```

## 4. Prepare `game.zip`, `game.zmi` & Optional ASTC Textures

The launcher can do this on the device: import one ZIP of the game installation (base + expansion
folders, optionally `EP9/TSBin`) and it writes `game.zip` plus `game.zmi` itself, see
[README](README.md#using-the-launcher). The manual route below is still supported and produces the
same pair for the simulator or for a pre-built IPA:

```bash
cd "/path/to/The Sims 2 Legacy Collection"
zip -0 -r ~/Desktop/game.zip Base EP1 EP2 EP3 EP4 EP5 EP6 EP7 EP8 EP9 SP1 SP2 SP4 SP5 SP6 SP7 SP8 -x "*.exe" "*.dll" "*.pdb"
python3 /path/to/repo/tools/make_zmi.py ~/Desktop/game.zip
```

Both routes share the same index format (`ZMI1`), so `python3 tools/test_game_import.py` exercises the
in-app importer against synthetic archives, including ZIP64 offsets above 4 GiB.
