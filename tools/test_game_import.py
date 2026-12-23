"""Exercises ios/ios_game_import.c against synthetic game rips, then re-reads the produced
archive through the engine's own zipmount (the same code the app links) to prove the ZMI1
offsets point at the right bytes.

Run: python3 tools/test_game_import.py
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
ERR = {
    1: "OPEN", 2: "NOT_ZIP", 3: "EMPTY", 4: "NO_BASE", 5: "NO_EP9", 6: "METHOD",
    7: "ENCRYPTED", 8: "ZIP64", 9: "MULTIDISK", 10: "IO", 11: "CRC", 12: "NO_SPACE", 13: "NAME",
}

PACK_FILES = {
    "Base": ["TSData/Res/Objects.package", "TSData/Res/Textures/base.package"],
    "EP1": ["TSData/Res/Objects.package", "TSData/Res/Textures/ep1.package"],
    "EP9": ["TSData/Res/Objects.package", "TSBin/Sims2EP9.exe", "TSBin/ijl15.dll"],
}
GIB = 1 << 30


def payload(name: str, size: int = 4096) -> bytes:
    seed = zlib.crc32(name.encode())
    out = bytearray()
    while len(out) < size:
        seed = (seed * 1103515245 + 12345) & 0xFFFFFFFF
        out += struct.pack("<I", seed)
    return bytes(out[:size])


def game_entries(prefix: str, root_base: bool) -> dict:
    files = {}
    for pack, names in PACK_FILES.items():
        for n in names:
            if root_base and pack == "Base":
                files[prefix + n] = payload(n, 8192 if "Objects" in n else 2048)
            else:
                files[f"{prefix}{pack}/{n}"] = payload(n, 8192 if "Objects" in n else 2048)
    if root_base:
        files[prefix + "TSBin/Sims2EP9.exe"] = payload("Sims2EP9.exe", 3072)
        files[prefix + "TSBin/ijl15.dll"] = payload("ijl15.dll", 1024)
    return files


def write_zip(path: Path, files: dict, method: int) -> None:
    with zipfile.ZipFile(path, "w", compression=method, allowZip64=True) as zf:
        for name, data in files.items():
            info = zipfile.ZipInfo(name, date_time=(2025, 4, 10, 0, 0, 0))
            info.compress_type = method
            zf.writestr(info, data)


def manual_zip(path: Path, files: dict, hole: int = 0, encrypted: bool = False, zip64: bool = False) -> None:
    """Stored ZIP written by hand so offsets, ZIP64 extras and the encryption flag are exact."""
    with open(path, "wb") as f:
        f.seek(hole)                      # sparse hole: local headers land above 4 GiB
        records = []
        for name, data in files.items():
            crc = zlib.crc32(data) & 0xFFFFFFFF
            nb = name.encode()
            off = f.tell()
            flags = 1 if encrypted else 0
            lh = struct.pack("<IHHHHHIIIHH", 0x04034b50, 45, flags, 0, 0, 0, crc, len(data), len(data), len(nb), 0)
            f.write(lh)
            f.write(nb)
            f.write(data)
            records.append((nb, off, len(data), crc, flags))
        cd_start = f.tell()
        for nb, off, size, crc, flags in records:
            extra = b""
            disk = 0
            lh_field = off
            if zip64 or off > 0xFFFFFFFF:
                extra = struct.pack("<HHQ", 0x0001, 8, off)
                lh_field = 0xFFFFFFFF
            cd = struct.pack("<IHHHHHHIIIHHHHHII", 0x02014b50, 45, 45, flags, 0, 0, 0, crc, size, size,
                             len(nb), len(extra), 0, disk, 0, 0, lh_field)
            f.write(cd)
            f.write(nb)
            f.write(extra)
        cd_size = f.tell() - cd_start
        if zip64 or cd_start > 0xFFFFFFFF:
            eocd64_at = f.tell()
            f.write(struct.pack("<IQHHIIQQQQ", 0x06064b50, 44, 45, 45, 0, 0,
                                len(records), len(records), cd_size, cd_start))
            f.write(struct.pack("<IIQI", 0x07064b50, 0, eocd64_at, 1))
            f.write(struct.pack("<IHHHHIIH", 0x06054b50, 0, 0, 0xFFFF, 0xFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0))
        else:
            f.write(struct.pack("<IHHHHIIH", 0x06054b50, 0, 0, len(records), len(records), cd_size, cd_start, 0))


def zlib_flags():
    """Hosts without zlib1g-dev still have Node's bundled zlib headers and libz.so.1."""
    for header in ("/usr/include/zlib.h", "/usr/local/include/zlib.h"):
        if Path(header).is_file():
            return [], ["-lz"]
    for inc in ("/acp-node/include/node", "/usr/include/node", "/usr/local/include/node"):
        if (Path(inc) / "zlib.h").is_file():
            for lib in ("/usr/lib/x86_64-linux-gnu/libz.so.1", "/usr/lib/aarch64-linux-gnu/libz.so.1",
                        "/lib/x86_64-linux-gnu/libz.so.1", "/lib/aarch64-linux-gnu/libz.so.1"):
                if Path(lib).is_file():
                    return ["-I", inc], [lib]
    raise SystemExit("zlib headers not found (install zlib1g-dev)")


class Harness:
    def __init__(self, binary: Path):
        self.binary = binary

    def run(self, *args) -> subprocess.CompletedProcess:
        return subprocess.run([str(self.binary), *map(str, args)], capture_output=True, text=True)

    def scan(self, zip_path):
        res = self.run("scan", zip_path)
        fields = {"lines": []}

        def feed(text):
            for line in text.splitlines():
                if line.startswith("pack "):
                    fields["lines"].append(line)
                elif "=" in line:
                    key, _, value = line.partition("=")
                    fields[key.strip()] = value.strip()

        feed(res.stdout)
        fields["rc"] = int(fields.get("rc", "99"))
        return fields

    def build(self, zip_path, zmi_path):
        res = self.run("build", zip_path, zmi_path)
        rc = 99
        for line in res.stdout.splitlines():
            if line.startswith("rc="):
                rc = int(line.split("=", 1)[1].split()[0])
        return rc, res.stdout

    def readcmp(self, zip_path, zmi_path, entry, expected: Path) -> bool:
        res = self.run("readcmp", zip_path, zmi_path, entry, expected)
        if res.returncode != 0:
            print(f"  readcmp failed for {entry}: {res.stdout.strip()} {res.stderr.strip()}")
        return res.returncode == 0

    def verify_plan(self, zip_path, zmi_path):
        res = self.run("verify", zip_path, zmi_path)
        fields = {"lines": []}
        for line in res.stdout.splitlines():
            if line.startswith("pack "):
                fields["lines"].append(line)
            elif "=" in line:
                key, _, value = line.partition("=")
                fields[key.strip()] = value.strip()
        return fields

    def verify(self, zip_path, zmi_path) -> int:
        res = self.run("verify", zip_path, zmi_path)
        for line in res.stdout.splitlines():
            if line.startswith("rc="):
                return int(line.split("=", 1)[1].split()[0])
        return 99


def expect(cond, message):
    if not cond:
        raise AssertionError(message)


def main() -> int:
    work = Path(tempfile.mkdtemp(prefix="s2import-"))
    binary = work / "test_game_import"
    cc = os.environ.get("CC", "cc")
    inc, libs = zlib_flags()
    subprocess.run([cc, "-O1", "-g", "-Wall", "-Wextra", "-Wno-unused-parameter",
                    "-I", str(ROOT / "android/launcher/native"), "-I", str(ROOT / "ios"), *inc,
                    "-o", str(binary), str(ROOT / "tools/test_game_import.c"),
                    str(ROOT / "ios/ios_game_import.c"),
                    str(ROOT / "android/launcher/native/zipmount.c"), *libs], check=True)
    h = Harness(binary)
    failures = []

    def case(name):
        print(f"[{name}]")

    try:
        # 1. packs at the top of the archive, stored: nothing needs to be appended
        case("stored, packs at top")
        files = game_entries("", root_base=False)
        files["readme.txt"] = b"not game data"
        z1 = work / "stored.zip"
        write_zip(z1, files, zipfile.ZIP_STORED)
        s = h.scan(z1)
        expect(s["rc"] == 0, f"scan failed: {s.get('err', '')}")
        expect(s["append"] == "0", f"stored archive should need no appends, got {s['append']}")
        expect(s["packs"] == "3", f"expected 3 packs, got {s['packs']}")
        expect(s["exe"] == "1" and s["dll"] == "1", "TSBin binaries not detected")
        expect(s["ignored"] == "1", f"readme.txt should be ignored, ignored={s['ignored']}")
        zmi = work / "stored.zmi"
        rc, out = h.build(z1, zmi)
        expect(rc == 0, f"build failed: {out}")
        expect(h.verify(z1, zmi) == 0, "verify failed after build")
        for entry in ["Base/TSData/Res/Objects.package", "EP9/TSBin/Sims2EP9.exe", "EP1/TSData/Res/Textures/ep1.package"]:
            src = z1
            ref = work / "ref.bin"
            with zipfile.ZipFile(z1) as zf:
                ref.write_bytes(zf.read(entry))
            expect(h.readcmp(src, zmi, entry, ref), f"engine mount cannot read {entry}")

        # 2. wrapper folder around the game root
        case("stored, wrapper folder")
        prefix = "The Sims 2 Legacy Collection/"
        z2 = work / "prefixed.zip"
        write_zip(z2, game_entries(prefix, root_base=False), zipfile.ZIP_STORED)
        s = h.scan(z2)
        expect(s["rc"] == 0, f"scan failed: {s.get('err', '')}")
        expect(s.get("root", "").startswith(prefix), f"prefix not detected: {s.get('root')}")
        zmi = work / "prefixed.zmi"
        expect(h.build(z2, zmi)[0] == 0, "build failed")
        with zipfile.ZipFile(z2) as zf:
            (work / "ref.bin").write_bytes(zf.read(prefix + "EP9/TSData/Res/Objects.package"))
        expect(h.readcmp(z2, zmi, "EP9/TSData/Res/Objects.package", work / "ref.bin"), "prefix not stripped")

        # 3. deflated archive: every file is appended, indexes must still resolve
        case("deflated")
        z3 = work / "deflated.zip"
        # ~1.6 MB of stored-size payload pushes the end record past the 66 KiB scan window,
        # which is what a real multi-GB import does; verify must then work from the index alone.
        inflated = {name: payload(name, 400000) for name in game_entries("", root_base=False)}
        write_zip(z3, inflated, zipfile.ZIP_DEFLATED)
        s = h.scan(z3)
        expect(s["rc"] == 0, f"scan failed: {s.get('err', '')}")
        expect(s["append"] == s["payload"], f"append {s['append']} != payload {s['payload']}")
        # the launcher extracts the TSBin binaries before appending: the plan keeps the source offsets
        out_exe = work / "Sims2EP9.exe"
        res = h.run("extract", z3, "Sims2EP9.exe", out_exe)
        expect(res.returncode == 0, f"extract failed: {res.stdout}")
        expect(out_exe.read_bytes() == inflated["EP9/TSBin/Sims2EP9.exe"], "extracted exe differs")

        before = z3.stat().st_size
        zmi = work / "deflated.zmi"
        rc, out = h.build(z3, zmi)
        expect(rc == 0, f"build failed: {out}")
        expect(z3.stat().st_size == before + int(s["append"]), "archive did not grow by append_size")
        expect(h.verify(z3, zmi) == 0, "verify failed after appending")
        expect(h.scan(z3)["rc"] != 0, "the appended archive should no longer parse as a ZIP")
        v = h.verify_plan(z3, zmi)
        expect(v["packs"] == "3", f"verify reported {v['packs']} packs")
        for entry in ["Base/TSData/Res/Objects.package", "EP9/TSBin/ijl15.dll", "EP1/TSData/Res/Textures/ep1.package"]:
            (work / "ref.bin").write_bytes(inflated[entry])
            expect(h.readcmp(z3, zmi, entry, work / "ref.bin"), f"appended entry unreadable: {entry}")

        # 4. base game at the rip's root, no "Base" folder
        case("base at root")
        z4 = work / "rootbase.zip"
        write_zip(z4, game_entries("Game/", root_base=True), zipfile.ZIP_STORED)
        s = h.scan(z4)
        expect(s["rc"] == 0, f"scan failed: {s.get('err', '')}")
        expect(s["append"] == "0", "stored archive should need no appends")
        expect(s["exe"] == "1", "exe at the base root not detected")
        zmi = work / "rootbase.zmi"
        expect(h.build(z4, zmi)[0] == 0, "build failed")
        with zipfile.ZipFile(z4) as zf:
            (work / "ref.bin").write_bytes(zf.read("Game/TSData/Res/Objects.package"))
        expect(h.readcmp(z4, zmi, "Base/TSData/Res/Objects.package", work / "ref.bin"),
               "root-level base files are not mapped under Base/")

        # 5. ZIP64: local headers past 4 GiB
        case("zip64 offsets above 4 GiB")
        z5 = work / "zip64.zip"
        manual_zip(z5, game_entries("", root_base=False), hole=4 * GIB + 12345)
        s = h.scan(z5)
        expect(s["rc"] == 0, f"scan failed on ZIP64: {s.get('err', '')}")
        expect(s["packs"] == "3", "packs not found in the ZIP64 archive")
        zmi = work / "zip64.zmi"
        expect(h.build(z5, zmi)[0] == 0, "build failed")
        expect(h.verify(z5, zmi) == 0, "verify failed")
        with zipfile.ZipFile(z5) as zf:
            (work / "ref.bin").write_bytes(zf.read("EP9/TSData/Res/Objects.package"))
        expect(h.readcmp(z5, zmi, "EP9/TSData/Res/Objects.package", work / "ref.bin"),
               "entry above 4 GiB unreadable through the engine mount")

        # 6. missing EP9 is refused
        case("missing EP9")
        z6 = work / "noep9.zip"
        write_zip(z6, {"Base/TSData/Res/Objects.package": payload("Base", 1024)}, zipfile.ZIP_STORED)
        s = h.scan(z6)
        expect(s["rc"] == 5, f"expected NO_EP9, got {s['rc']} ({ERR.get(s['rc'])}): {s.get('err', '')}")

        # 7. no pack folders at all
        case("not a game archive")
        z7 = work / "junk.zip"
        write_zip(z7, {"photos/a.jpg": b"x" * 32}, zipfile.ZIP_STORED)
        s = h.scan(z7)
        expect(s["rc"] == 4, f"expected NO_BASE, got {s['rc']}")

        # 8. encrypted entries are refused instead of indexed as garbage
        case("encrypted")
        z8 = work / "encrypted.zip"
        manual_zip(z8, game_entries("", root_base=False), encrypted=True)
        s = h.scan(z8)
        expect(s["rc"] == 7, f"expected ENCRYPTED, got {s['rc']} ({ERR.get(s['rc'])}): {s.get('err', '')}")

        # 9. many files, and a path that only differs by case, still build one clean index
        case("volume and duplicate paths")
        volume = {}
        for i in range(1500):
            pack = "Base" if i % 3 else "EP1"
            volume[f"{pack}/TSData/Res/Thing/{i:04d}.package"] = payload(f"thing{i}", 512)
        volume["Base/TSData/Res/Objects.package"] = payload("Base", 4096)
        volume["EP9/TSData/Res/Objects.package"] = payload("EP9", 4096)
        volume["ep9/tsdata/res/objects.package"] = payload("dup", 16)
        z9 = work / "volume.zip"
        write_zip(z9, volume, zipfile.ZIP_STORED)
        sv = h.scan(z9)
        expect(sv["rc"] == 0, f"scan failed: {sv.get('err', '')}")
        zmi = work / "volume.zmi"
        expect(h.build(z9, zmi)[0] == 0, "build failed")
        expect(h.verify(z9, zmi) == 0, "verify failed")
        indexed = struct.unpack("<I", zmi.read_bytes()[4:8])[0]
        expect(indexed == int(sv["included"]) - 1, f"duplicate not collapsed: {indexed} vs {sv['included']}")
        (work / "ref.bin").write_bytes(volume["Base/TSData/Res/Objects.package"])
        expect(h.readcmp(z9, zmi, "Base/TSData/Res/Objects.package", work / "ref.bin"), "base entry unreadable")

        # 10. a stale index is detected
        case("stale index")
        zmi = work / "stored.zmi"
        stale = work / "stale.zmi"
        data = bytearray(zmi.read_bytes())
        data[8:16] = struct.pack("<Q", struct.unpack("<Q", bytes(data[8:16]))[0] + 1)
        stale.write_bytes(data)
        expect(h.verify(z1, stale) != 0, "verify accepted an index built for another archive size")

        print("\nPASS game import: stored/deflated/ZIP64 rips, wrapper and root-base layouts, "
              "ZMI1 offsets re-read through zipmount, refusals for missing EP9, non-game and encrypted archives")
        return 0
    except AssertionError as exc:
        failures.append(str(exc))
        print(f"FAIL: {exc}")
        return 1
    finally:
        if failures or os.environ.get("S2_KEEP"):
            print(f"artifacts kept in {work}")
        else:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
