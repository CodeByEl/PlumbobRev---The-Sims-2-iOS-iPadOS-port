#!/usr/bin/env python3
"""Build and verify Sims2Pack files accepted by the Android port installer."""
from __future__ import annotations

import argparse
import binascii
import json
import re
import os
import struct
import sys
import xml.etree.ElementTree as ET
from xml.dom import minidom
from xml.parsers.expat import ExpatError
from pathlib import Path

HEADER = b"Sims2 Packager 1.0"
XML_DECL = b'<?xml version="1.0" encoding="UTF-8"?>'
MAX_XML = 8 * 1024 * 1024
MAX_FILES = 4096
MAGIC = b"Sims2 Packager"
JAVA_SPACE = "".join(chr(i) for i in range(33))
MAX_LONG = (1 << 63) - 1


def load_entries(args: argparse.Namespace) -> list[dict[str, str]]:
    entries: list[dict[str, str]] = []
    if args.entries_json:
        with open(args.entries_json, "r", encoding="utf-8") as stream:
            loaded = json.load(stream)
        if not isinstance(loaded, list):
            raise ValueError("entries-json must contain a list")
        for item in loaded:
            if not isinstance(item, dict) or not all(k in item for k in ("type", "name", "src")):
                raise ValueError("each JSON entry needs type, name, and src")
            entries.append({"type": str(item["type"]), "name": str(item["name"]), "src": str(item["src"])})
    for entry in args.entry or []:
        entries.append({"type": entry[0], "name": entry[1], "src": entry[2]})
    if not entries:
        raise ValueError("at least one --entry or --entries-json entry is required")
    return entries


def crc_file(path: Path) -> tuple[int, int]:
    crc = 0
    length = 0
    with open(path, "rb") as stream:
        while True:
            block = stream.read(1024 * 1024)
            if not block:
                break
            length += len(block)
            crc = binascii.crc32(block, crc)
    return crc & 0xFFFFFFFF, length


def make_xml(title: str, items: list[dict[str, object]]) -> bytes:
    # ElementTree safely escapes ampersands, angle brackets, quotes, and Unicode.
    root = ET.Element("Sims2Package")
    ET.SubElement(root, "Title").text = title
    for item in items:
        node = ET.SubElement(root, "PackagedFile")
        for tag in ("Name", "Crc", "Length", "Offset", "Type"):
            ET.SubElement(node, tag).text = str(item[tag])
    body = ET.tostring(root, encoding="utf-8", short_empty_elements=True)
    return XML_DECL + body


def validate_entry(kind: str, name: str) -> bool:
    """Mirror installer outputFile/safeBasename/gameDataFile validation."""
    kind, name = kind.strip(JAVA_SPACE), name.strip(JAVA_SPACE)
    game_data = kind.lower() == "gamedata"
    if "\0" in name:
        raise ValueError("NUL in filename")
    normalized = name.replace("\\", "/")
    # Java String.split drops trailing empty components.
    parts = normalized.rstrip("/").split("/")
    if game_data:
        if ":" in name or normalized.startswith("/"):
            raise ValueError("unsafe/absolute game path")
        if (len(parts) < 3 or not re.fullmatch(r"Base|EP[1-9]|SP[1-9]", parts[0], re.I | re.ASCII)
                or parts[1].upper() != "TSDATA"):
            raise ValueError("game path outside a pack TSData folder")
        if any(not x or x in (".", "..") or x.strip(JAVA_SPACE) != x for x in parts):
            raise ValueError("unsafe game path")
    else:
        if ".." in normalized.split("/"):
            raise ValueError("path traversal name")
        base = normalized.rsplit("/", 1)[-1].strip(JAVA_SPACE)
        if not base or base in (".", ".."):
            raise ValueError("empty/unsafe filename")
    return game_data


def number(text: str) -> int:
    # Long.parseLong: no Python underscores, spaces or unbounded integers.
    if not re.fullmatch(r"[+-]?\d+", text) or any(ord(c) > 0xffff for c in text):
        raise ValueError("invalid unsigned integer")
    value = int(text)
    if value < 0 or value > MAX_LONG:
        raise ValueError("invalid unsigned integer")
    return value


def expected_crc(text: str) -> int | None:
    # The installer treats other forms (including 32-digit GUIDs) as metadata.
    if not re.fullmatch(r"(?:0x)?[0-9a-f]{8}", text, re.I):
        return None
    if text.startswith("0X"):
        raise ValueError("invalid CRC")  # parseCrc strips only lowercase 0x.
    if text.isdecimal():
        return int(text, 10)
    return int(text[2:] if text.startswith("0x") else text, 16)


def validate_count(count: int) -> None:
    if not 1 <= count <= MAX_FILES:
        raise ValueError("invalid entry count")


def build(out_path: Path, title: str, entries: list[dict[str, str]]) -> None:
    validate_count(len(entries))
    payloads: list[dict[str, object]] = []
    for index, entry in enumerate(entries):
        source = Path(entry["src"])
        if not source.is_file():
            raise FileNotFoundError(f"source not found: {source}")
        game_data = validate_entry(entry["type"], entry["name"])
        with open(source, "rb") as stream:
            first = stream.read(4)
        if (index == 0 or not game_data) and first != b"DBPF":
            raise ValueError(f"payload must start with DBPF: {source}")
        crc, length = crc_file(source)
        number(str(length))
        crc_text = f"{crc:08x}"
        if crc_text.isdigit():
            crc_text = "0x" + crc_text
        payloads.append({"type": entry["type"], "name": entry["name"], "src": source,
                         "crc": crc_text, "length": length})

    # Offsets are relative to xmlEnd, so they do not depend on XML length.
    offset = 0
    for item in payloads:
        item["offset"] = offset
        number(str(offset))
        offset += int(item["length"])
    xml = make_xml(title, [{"Name": item["name"], "Crc": item["crc"],
                           "Length": item["length"], "Offset": item["offset"],
                           "Type": item["type"]} for item in payloads])
    xml_end = len(HEADER) + 4 + len(xml)
    if len(xml) > MAX_XML:
        raise ValueError("manifest exceeds installer limit")
    if xml_end > 0xFFFFFFFF:
        raise ValueError("manifest end exceeds 32-bit header field")
    minidom.parseString(xml).unlink()  # Reject XML controls the Android parser rejects too.
    # Check every input, including hard links and symlinks, BEFORE truncating.
    if out_path.exists() and any(os.path.samefile(out_path, item["src"]) for item in payloads):
        raise ValueError("destination aliases an input file")
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with open(out_path, "wb") as output:
        output.write(HEADER)
        output.write(struct.pack("<I", xml_end))
        output.write(xml)
        for item in payloads:
            with open(item["src"], "rb") as source:
                while True:
                    block = source.read(1024 * 1024)
                    if not block:
                        break
                    output.write(block)


def parse_pack(path: Path) -> int:
    data_size = path.stat().st_size
    with open(path, "rb") as stream:
        head = stream.read(512)
        if not head.startswith(MAGIC):
            raise ValueError("bad Sims2 Packager header")
        xml_at = -1
        for i in range(len(MAGIC), len(head) - 4):
            if head[i:i+5] == b"<?xml":
                end = struct.unpack_from("<I", head, i-4)[0]
                if i < end <= i + MAX_XML:
                    xml_at, xml_end = i, end
                    break
        if xml_at < 4:
            raise ValueError("XML declaration not found in header scan")
        xml_length = xml_end - xml_at
        if xml_end > data_size:
            raise ValueError("invalid XML end/length")
        stream.seek(xml_at)
        xml = stream.read(xml_length)
        if len(xml) != xml_length:
            raise ValueError("truncated XML")
        if b"<!DOCTYPE" in xml.upper():
            raise ValueError("DOCTYPE not allowed")
        document = minidom.parseString(xml)
        items = []
        def text(node):
            return "".join(child.data if child.nodeType in (child.TEXT_NODE, child.CDATA_SECTION_NODE)
                           else text(child) for child in node.childNodes)
        try:
            nodes = document.getElementsByTagName("PackagedFile")
            validate_count(len(nodes))
            for node in nodes:
                values: dict[str, str] = {}
                for tag in ("Name", "Crc", "Length", "Offset", "Type"):
                    found = node.getElementsByTagName(tag)
                    if len(found) != 1:
                        raise ValueError(f"missing/duplicate {tag}")
                    values[tag] = text(found[0]).strip(JAVA_SPACE)
                values["game_data"] = validate_entry(values["Type"], values["Name"])
                values["Offset"] = number(values["Offset"])
                values["Length"] = number(values["Length"])
                items.append(values)
        finally:
            document.unlink()

        def position(base, item):
            offset, length = item["Offset"], item["Length"]
            if offset > MAX_LONG-base:
                return None
            start = base + offset
            return start if start <= data_size and length <= data_size-start else None
        def dbpf(start, length):
            if start is None or length < 4:
                return False
            stream.seek(start)
            return stream.read(4) == b"DBPF"
        first = items[0]
        if dbpf(position(xml_end, first), first["Length"]):
            base = xml_end
        elif dbpf(position(0, first), first["Length"]):
            base = 0
        else:
            raise ValueError("first payload is not DBPF under relative or absolute offsets")
        for item in items:
            start = position(base, item)
            if start is None:
                raise ValueError(f"entry out of bounds: {item['Name']}")
            if not item["game_data"] and not dbpf(start, item["Length"]):
                raise ValueError(f"payload is not DBPF: {item['Name']}")
            expected = expected_crc(item["Crc"])
            stream.seek(start)
            remaining = item["Length"]
            crc = 0
            while remaining:
                block = stream.read(min(1024 * 1024, remaining))
                if not block:
                    raise ValueError(f"truncated payload: {item['Name']}")
                crc = binascii.crc32(block, crc)
                remaining -= len(block)
            if expected is not None and expected != (crc & 0xFFFFFFFF):
                raise ValueError(f"CRC mismatch: {item['Name']}")
        return len(items)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--title", default="")
    parser.add_argument("--entry", nargs=3, action="append", metavar=("TYPE", "NAME", "SRCPATH"))
    parser.add_argument("--entries-json", type=Path)
    parser.add_argument("--verify", type=Path)
    args = parser.parse_args()
    try:
        if args.verify:
            count = parse_pack(args.verify)
            print(f"VERIFY OK {count} entries")
            return 0
        if args.out is None:
            parser.error("--out is required unless --verify is used")
        entries = load_entries(args)
        build(args.out, args.title, entries)
        print(f"WROTE {args.out}")
        return 0
    except (OSError, ValueError, ET.ParseError, ExpatError, RuntimeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
