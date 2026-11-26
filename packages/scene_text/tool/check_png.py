"""Checks scene_text's PNG decoder (tool/dump_png.dart) against references.

Synthetic images cover every color type, bit depth, scanline filter, tRNS
form and both interlace methods, written by an encoder here whose source
samples give the expected RGBA (16-bit samples keep their high byte, lower
depths scale to 0..255). Fonts compare every bitmap glyph of the requested
sbix and CBDT strikes with Pillow's RGBA conversion of the same PNG, through
fontTools.

    python3 tool/check_png.py [--font FONT PPEM,...]...
"""

import argparse
import io
import random
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

from fontTools.ttLib import TTFont
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
ADAM7 = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4),
         (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]
CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
DEPTHS = {0: [1, 2, 4, 8, 16], 2: [8, 16], 3: [1, 2, 4, 8], 4: [8, 16], 6: [8, 16]}


def chunk(tag, body):
    data = tag.encode() + body
    return struct.pack(">I", len(body)) + data + struct.pack(">I", zlib.crc32(data))


def pack_row(samples, depth):
    if depth == 8:
        return bytes(samples)
    if depth == 16:
        return b"".join(struct.pack(">H", s) for s in samples)
    out, acc, bits = bytearray(), 0, 0
    for s in samples:
        acc = (acc << depth) | s
        bits += depth
        if bits == 8:
            out.append(acc)
            acc, bits = 0, 0
    if bits:
        out.append(acc << (8 - bits))
    return bytes(out)


def filter_row(kind, row, prior, bpp):
    out = bytearray(len(row))
    for i, v in enumerate(row):
        a = row[i - bpp] if i >= bpp else 0
        b = prior[i]
        c = prior[i - bpp] if i >= bpp else 0
        if kind == 0:
            p = 0
        elif kind == 1:
            p = a
        elif kind == 2:
            p = b
        elif kind == 3:
            p = (a + b) >> 1
        else:
            pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
            p = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
        out[i] = (v - p) & 255
    return bytes(out)


def synthetic(rng, ctype, depth, interlace, trns):
    w, h = rng.randint(1, 19), rng.randint(1, 13)
    channels = CHANNELS[ctype]
    top = (1 << depth) - 1
    palette = None
    if ctype == 3:
        palette = [tuple(rng.randrange(256) for _ in range(3)) for _ in range(min(256, top + 1))]
        top = len(palette) - 1
    pixels = [[[rng.randint(0, top) for _ in range(channels)] for _ in range(w)] for _ in range(h)]
    key = None
    if trns and ctype in (0, 2):
        key = list(pixels[0][0])
    alphas = [rng.randrange(256) for _ in range(len(palette))] if trns and ctype == 3 else None

    def to8(v):
        if ctype == 3:
            return v
        return v >> 8 if depth == 16 else (v if depth == 8 else v * 255 // ((1 << depth) - 1))

    expected = bytearray(w * h * 4)
    for y in range(h):
        for x in range(w):
            p = pixels[y][x]
            o = (y * w + x) * 4
            if ctype == 0:
                g = to8(p[0])
                expected[o:o + 4] = bytes([g, g, g, 0 if key == p else 255])
            elif ctype == 2:
                expected[o:o + 4] = bytes([to8(p[0]), to8(p[1]), to8(p[2]), 0 if key == p else 255])
            elif ctype == 3:
                r, g, b = palette[p[0]]
                a = alphas[p[0]] if alphas and p[0] < len(alphas) else 255
                expected[o:o + 4] = bytes([r, g, b, a])
            elif ctype == 4:
                g = to8(p[0])
                expected[o:o + 4] = bytes([g, g, g, to8(p[1])])
            else:
                expected[o:o + 4] = bytes(to8(v) for v in p)

    bpp = max(1, channels * depth // 8)
    raw = bytearray()
    passes = ADAM7 if interlace else [(0, 0, 1, 1)]
    for x0, y0, dx, dy in passes:
        xs, ys = range(x0, w, dx), range(y0, h, dy)
        if not xs or not ys:
            continue
        prior = bytes(len(pack_row([0] * channels * len(xs), depth)))
        for y in ys:
            row = pack_row([s for x in xs for s in pixels[y][x]], depth)
            kind = rng.randrange(5)
            raw += bytes([kind]) + filter_row(kind, row, prior, bpp)
            prior = row
    png = b"\x89PNG\r\n\x1a\n" + chunk("IHDR", struct.pack(">IIBBBBB", w, h, depth, ctype, 0, 0, interlace))
    if palette:
        png += chunk("PLTE", b"".join(bytes(c) for c in palette))
    if key is not None:
        png += chunk("tRNS", b"".join(struct.pack(">H", v) for v in key))
    if alphas:
        png += chunk("tRNS", bytes(alphas))
    data = zlib.compress(bytes(raw), rng.randint(0, 9))
    cut = rng.randint(0, len(data))
    png += chunk("IDAT", data[:cut]) + chunk("IDAT", data[cut:]) + chunk("IEND", b"")
    return png, bytes(expected)


def fnv(data):
    h = 0xCBF29CE484222325
    for b in data:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


def dump(args):
    out = subprocess.run(["dart", "run", "tool/dump_png.dart", *args], cwd=ROOT,
                         capture_output=True, text=True, check=True).stdout
    return out.splitlines()


def check_synthetic():
    rng = random.Random(15948)
    cases = []
    with tempfile.TemporaryDirectory() as tmp:
        for ctype, depths in DEPTHS.items():
            for depth in depths:
                for interlace in (0, 1):
                    for trns in (False, True):
                        for n in range(4):
                            png, expected = synthetic(rng, ctype, depth, interlace, trns)
                            path = Path(tmp) / f"t{ctype}_d{depth}_i{interlace}_k{int(trns)}_{n}.png"
                            path.write_bytes(png)
                            cases.append((path, expected))
        lines = dump([str(p) for p, _ in cases])
    failures = 0
    for (path, expected), line in zip(cases, lines):
        got = line.rsplit(" ", 1)[-1]
        if got != fnv(expected):
            failures += 1
            if failures <= 10:
                print("mismatch", path.name, line)
    print(f"synthetic: {len(cases)} images, {failures} mismatches")
    return failures


def reference_rgba(png):
    image = Image.open(io.BytesIO(png))
    return image.width, image.height, image.convert("RGBA").tobytes()


def check_font(path, ppems):
    font = TTFont(path, fontNumber=0, lazy=True)
    order = font.getGlyphOrder()
    expected = {}
    if "sbix" in font:
        for ppem, strike in font["sbix"].strikes.items():
            if ppem not in ppems:
                continue
            for name, glyph in strike.glyphs.items():
                seen = 0
                while glyph.graphicType == "dupe" and seen < 8:
                    target = getattr(glyph, "referenceGlyphName", None)
                    if target is None and glyph.imageData:
                        target = order[struct.unpack(">H", glyph.imageData[:2])[0]]
                    glyph = strike.glyphs.get(target)
                    seen += 1
                    if glyph is None:
                        break
                if glyph is not None and glyph.graphicType == "png ":
                    expected[(ppem, font.getGlyphID(name))] = reference_rgba(glyph.imageData)
    if "CBDT" in font:
        cblc = font["CBLC"]
        for index, strike in enumerate(font["CBDT"].strikeData):
            ppem = max(cblc.strikes[index].bitmapSizeTable.ppemX, cblc.strikes[index].bitmapSizeTable.ppemY)
            if ppem not in ppems:
                continue
            for name, glyph in strike.items():
                # The reader hands out formats 17 and 18, as HarfBuzz paints.
                if type(glyph).__name__[-2:] not in ("17", "18"):
                    continue
                data = getattr(glyph, "imageData", None)
                if data and data[:8] == b"\x89PNG\r\n\x1a\n":
                    expected[(ppem, font.getGlyphID(name))] = reference_rgba(data)
    lines = dump(["--font", str(path), ",".join(map(str, ppems))])
    failures, compared = 0, 0
    for line in lines:
        ppem, glyph, rest = line.split(" ", 2)
        key = (int(ppem), int(glyph))
        if key not in expected:
            continue
        compared += 1
        w, h, rgba = expected[key]
        want = f"{w}x{h} {fnv(rgba)}"
        if rest != want:
            failures += 1
            if failures <= 10:
                print("mismatch", Path(path).name, key, rest, "want", want)
    # References the reader does not paint (CBLC index formats 2, 4 and 5,
    # as HarfBuzz) are counted but not failed; tool/check_paint.sh holds the
    # reader to HarfBuzz's paint stream.
    print(f"{Path(path).name}: {compared} of {len(expected)} reference bitmaps compared, {failures} mismatches")
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font", nargs=2, action="append", default=[], metavar=("FONT", "PPEMS"))
    args = parser.parse_args()
    failures = check_synthetic()
    for path, ppems in args.font:
        failures += check_font(path, [int(p) for p in ppems.split(",")])
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
