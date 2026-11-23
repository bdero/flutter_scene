"""Build small web-font fixtures and optional system-font variants.

    python tool/make_web_fonts.py --system-dir /tmp/scene_text_web_fonts

Requires fontTools and Brotli. Untransformed tables retain the source bytes,
including head flags and checksum adjustment changed by the encoder.
"""

import argparse
import io
from pathlib import Path
import struct
import zlib

import brotli
from fontTools.misc.textTools import Tag
from fontTools.ttLib import TTCollection, TTFont, newTable, woff2
from fontTools.ttLib.sfnt import calcChecksum
from fontTools.ttLib.tables.ttProgram import Program


HERE = Path(__file__).resolve().parent
FONTS = HERE.parent / "test" / "fonts"
SOURCE = FONTS / "scene_text_test.ttf"
SYSTEM_FONTS = {
    "Roboto-Regular": Path.home()
    / "projects/flutter/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf",
    "Georgia": Path("/System/Library/Fonts/Supplemental/Georgia.ttf"),
    "SFNS": Path("/System/Library/Fonts/SFNS.ttf"),
    "STIXGeneral": Path("/System/Library/Fonts/Supplemental/STIXGeneral.otf"),
}


def padded(data):
    return data + b"\0" * (-len(data) % 4)


def table_data(source):
    font = TTFont(io.BytesIO(source), lazy=True, recalcTimestamp=False)
    return {tag: font.reader[tag] for tag in font.reader.keys()}


def sfnt(tables, flavor=b"\0\1\0\0"):
    count = len(tables)
    power = 1 << (count.bit_length() - 1)
    result = bytearray(struct.pack(">4s4H", flavor, count, power * 16,
                                   power.bit_length() - 1, (count - power) * 16))
    data = bytearray()
    for tag, value in sorted(tables.items()):
        checksum_data = value[:8] + b"\0" * 4 + value[12:] if tag == "head" else value
        result.extend(struct.pack(">4s3I", tag.encode("ascii"),
                                  calcChecksum(checksum_data),
                                  12 + count * 16 + len(data), len(value)))
        data.extend(padded(value))
    return bytes(result + data)


def preserve_woff(encoded, original):
    count = struct.unpack_from(">H", encoded, 12)[0]
    directory = bytearray()
    payload = bytearray()
    total = 12 + count * 16
    for index in range(count):
        tag, _, _, _, _ = struct.unpack_from(">4s4I", encoded, 44 + index * 20)
        raw = original[tag.decode("ascii")]
        compressed = zlib.compress(raw)
        stored = compressed if len(compressed) < len(raw) else raw
        checksum_data = raw[:8] + b"\0" * 4 + raw[12:] if tag == b"head" else raw
        directory.extend(struct.pack(">4s4I", tag, 44 + count * 20 + len(payload),
                                     len(stored), len(raw), calcChecksum(checksum_data)))
        payload.extend(padded(stored))
        total += len(padded(raw))
    header = bytearray(encoded[:44])
    struct.pack_into(">I", header, 8, 44 + len(directory) + len(payload))
    struct.pack_into(">I", header, 16, total)
    return bytes(header + directory + payload)


def woff2_parts(encoded):
    count = struct.unpack_from(">H", encoded, 12)[0]
    stream = io.BytesIO(encoded)
    stream.seek(48)
    entries = []
    for _ in range(count):
        entry = woff2.WOFF2DirectoryEntry()
        entry.fromFile(stream)
        entries.append(entry)
    compressed_size = struct.unpack_from(">I", encoded, 20)[0]
    raw = brotli.decompress(stream.read(compressed_size))
    offset = 0
    for entry in entries:
        entry.data = raw[offset:offset + entry.length]
        offset += entry.length
    assert offset == len(raw)
    return entries


def pack_woff2(encoded, entries, collection=b""):
    directory = b"".join(entry.toString() for entry in entries)
    compressed = brotli.compress(b"".join(entry.data for entry in entries),
                                 mode=brotli.MODE_FONT)
    header = bytearray(encoded[:48])
    struct.pack_into(">H", header, 12, len(entries))
    struct.pack_into(">I", header, 20, len(compressed))
    total = 12 + 16 * len(entries) + sum((entry.origLength + 3) & ~3
                                        for entry in entries)
    if collection:
        header[4:8] = b"ttcf"
        total += 20 + 12 + 16 * len(entries)
        if struct.unpack_from(">I", collection)[0] == 0x00020000:
            total += 12
    struct.pack_into(">I", header, 16, total)
    result = padded(bytes(header) + directory + collection + compressed)
    header = bytearray(result)
    struct.pack_into(">I", header, 8, len(header))
    return bytes(header)


def preserve_woff2(encoded, original):
    entries = woff2_parts(encoded)
    index_format = struct.unpack_from(">h", original["head"], 50)[0]
    for entry in entries:
        if not entry.transformed:
            entry.data = original[entry.tag]
            entry.origLength = entry.length = len(entry.data)
        elif entry.tag == "glyf":
            raw = bytearray(entry.data)
            struct.pack_into(">H", raw, 6, index_format)
            entry.data = bytes(raw)
        elif entry.tag == "loca":
            entry.origLength = len(original["loca"])
    present = {entry.tag for entry in entries}
    for tag in sorted(original.keys() - present):
        entry = woff2.WOFF2DirectoryEntry()
        entry.tag = Tag(tag)
        entry.flags = woff2.getKnownTagIndex(tag)
        entry.data = original[tag]
        entry.origLength = entry.length = len(entry.data)
        entries.append(entry)
    return pack_woff2(encoded, entries)


def encode(source, flavor, transformed=None):
    font = TTFont(io.BytesIO(source), lazy=True, recalcBBoxes=False,
                  recalcTimestamp=False)
    font.flavor = flavor
    if flavor == "woff2":
        font.flavorData = woff2.WOFF2FlavorData(transformedTables=transformed)
    target = io.BytesIO()
    font.save(target)
    encoded = target.getvalue()
    original = table_data(source)
    return (preserve_woff(encoded, original) if flavor == "woff"
            else preserve_woff2(encoded, original))


def write(path, data):
    path.write_bytes(data)
    print(f"{path} {len(data)} bytes")


def variants(source, directory, stem, include_null=False):
    write(directory / f"{stem}.woff", encode(source, "woff"))
    plain = encode(source, "woff2")
    write(directory / f"{stem}.woff2", plain)
    transformed = encode(source, "woff2", {"glyf", "loca", "hmtx"})
    write(directory / f"{stem}_hmtx.woff2", transformed)
    changed = [entry.tag for entry in woff2_parts(transformed) if entry.transformed]
    print(f"{stem} transformed tables {','.join(changed) or 'none'}")
    if include_null:
        write(directory / f"{stem}_null.woff2", encode(source, "woff2", set()))
    return plain


def collection(encoded, version=0x00010000, wide_indices=False):
    entries = woff2_parts(encoded)
    loca = next(entry for entry in entries if entry.tag == "loca")
    entries.remove(loca)
    glyf = next(index for index, entry in enumerate(entries) if entry.tag == "glyf")
    entries.insert(glyf + 1, loca)
    uint16 = (lambda value: b"\xfd" + struct.pack(">H", value)) if wide_indices else woff2.pack255UShort
    face = uint16(len(entries)) + b"\0\1\0\0"
    face += b"".join(uint16(index) for index in range(len(entries)))
    directory = struct.pack(">I", version) + uint16(2) + face + face
    return pack_woff2(encoded, entries, directory)


def edge_source():
    font = TTFont(SOURCE, recalcTimestamp=False)
    glyf = font["glyf"]
    glyf[".notdef"].flags[0] |= 0x40
    for name in (".notdef", "Aacute"):
        program = Program()
        program.fromBytecode([0xb0, 0x00, 0x2f])
        glyf[name].program = program
    advance, bearing = font["hmtx"].metrics["smiley"]
    font["hmtx"].metrics["smiley"] = (600, bearing)
    custom = newTable("TEST")
    custom.data = b"arbitrary tag\0\1\2\3"
    font["TEST"] = custom
    stream = io.BytesIO()
    font.save(stream)
    tables = table_data(stream.getvalue())
    head = bytearray(tables["head"])
    if struct.unpack_from(">h", head, 50)[0] == 0:
        short = tables["loca"]
        tables["loca"] = b"".join(struct.pack(">I", value * 2)
                                  for value in struct.unpack(f">{len(short) // 2}H", short))
    struct.pack_into(">h", head, 50, 1)
    tables["head"] = bytes(head)
    return sfnt(tables)


def hmtx_array_variant(encoded, source, flags):
    tables = table_data(source)
    count = struct.unpack_from(">H", tables["hhea"], 34)[0]
    metrics = tables["hmtx"]
    raw = bytes([flags]) + b"".join(metrics[index * 4:index * 4 + 2]
                                   for index in range(count))
    if flags & 1 == 0:
        raw += b"".join(metrics[index * 4 + 2:index * 4 + 4]
                        for index in range(count))
    if flags & 2 == 0:
        raw += metrics[count * 4:]
    entries = woff2_parts(encoded)
    for entry in entries:
        if entry.tag == "hmtx":
            entry.data = raw
            entry.length = len(raw)
    return pack_woff2(encoded, entries)


def explicit_simple_bounds(encoded, source):
    entries = woff2_parts(encoded)
    for entry in entries:
        if entry.tag != "glyf" or not entry.transformed:
            continue
        raw = bytearray(entry.data)
        count = struct.unpack_from(">H", raw, 4)[0]
        sizes = list(struct.unpack_from(">7I", raw, 8))
        start = 36 + sum(sizes[:5])
        bitmap_size = ((count + 31) // 32) * 4
        assert raw[start] & 0x80 == 0
        raw[start] |= 0x80
        insert = start + bitmap_size
        raw[insert:insert] = table_data(source)["glyf"][2:10]
        struct.pack_into(">I", raw, 28, sizes[5] + 8)
        entry.data = bytes(raw)
        entry.length = len(raw)
    return pack_woff2(encoded, entries)


def try_system_collection(directory):
    path = Path("/System/Library/Fonts/Helvetica.ttc")
    if not path.exists():
        print("Helvetica collection skipped, source absent")
        return
    try:
        fonts = TTCollection(path, lazy=True, recalcTimestamp=False)
        for font in fonts:
            font.flavor = "woff2"
        result = io.BytesIO()
        fonts.save(result)
        data = result.getvalue()
        if data[:8] != b"wOF2ttcf":
            raise ValueError(f"collection writer produced signature {data[:8]!r}")
        write(directory / "Helvetica.woff2", data)
    except Exception as error:
        print(f"Helvetica WOFF2 collection unsupported by fontTools, {type(error).__name__}, {error}")
        print("Collection coverage uses two synthetic faces sharing all tables")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--system-dir", type=Path)
    args = parser.parse_args()
    source = SOURCE.read_bytes()
    plain = variants(source, FONTS, "scene_text_test", include_null=True)
    write(FONTS / "scene_text_collection.woff2", collection(plain))
    write(FONTS / "scene_text_collection_v2.woff2", collection(plain, 0x00020000, True))
    edge = edge_source()
    write(FONTS / "scene_text_edge.woff", encode(edge, "woff"))
    transformed = explicit_simple_bounds(
        encode(edge, "woff2", {"glyf", "loca", "hmtx"}), edge)
    write(FONTS / "scene_text_edge.woff2", transformed)
    write(FONTS / "scene_text_edge_hmtx_only.woff2", encode(edge, "woff2", {"hmtx"}))
    for flags in (1, 2):
        write(FONTS / f"scene_text_edge_hmtx_{flags}.woff2",
              hmtx_array_variant(transformed, edge, flags))
    if args.system_dir:
        args.system_dir.mkdir(parents=True, exist_ok=True)
        for stem, path in SYSTEM_FONTS.items():
            if path.exists():
                variants(path.read_bytes(), args.system_dir, stem)
            else:
                print(f"{stem} skipped, source absent")
        try_system_collection(args.system_dir)


if __name__ == "__main__":
    main()
