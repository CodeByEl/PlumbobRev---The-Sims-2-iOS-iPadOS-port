"""Generate a ZMI1 index file for a STORE-mode (zip -0) game.zip archive."""
import os, struct, sys, zipfile
from pathlib import Path

def main():
    if len(sys.argv) < 2:
        sys.exit("usage: python3 tools/make_zmi.py /path/to/game.zip [/path/to/game.zmi]")
    zip_path = Path(sys.argv[1]).resolve()
    zmi_path = Path(sys.argv[2]).resolve() if len(sys.argv) > 2 else zip_path.with_suffix(".zmi")
    archive_size = zip_path.stat().st_size

    records = []
    with open(zip_path, "rb") as raw, zipfile.ZipFile(raw, "r") as zf:
        for info in zf.infolist():
            if info.is_dir():
                continue
            if info.compress_type != zipfile.ZIP_STORED:
                sys.exit(f"ERROR: {info.filename} is compressed (type {info.compress_type}); repack with zip -0")
            raw.seek(info.header_offset)
            lfh = raw.read(30)
            fn_len, ex_len = struct.unpack("<HH", lfh[26:30])
            data_offset = info.header_offset + 30 + fn_len + ex_len
            norm = info.filename.replace("\\", "/")
            pb = norm.encode("utf-8")
            records.append((norm.lower(), data_offset, info.file_size, info.CRC, 0, 0, pb))

    records.sort(key=lambda r: r[0])
    with open(zmi_path, "wb") as out:
        out.write(b"ZMI1")
        out.write(struct.pack("<I", len(records)))
        out.write(struct.pack("<Q", archive_size))
        out.write(b"\x00" * 32)
        for _, off, sz, crc, flags, mtime, pb in records:
            out.write(struct.pack("<QQIIQH", off, sz, crc, flags, mtime, len(pb)))
            out.write(pb)

    print(f"Created {zmi_path} ({zmi_path.stat().st_size / 1024:.1f} KB) for {len(records)} files")

if __name__ == "__main__":
    main()
