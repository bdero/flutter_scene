"""Writes test/fonts/scene_text_color_bitmap.ttf, an sbix font whose images
are large and detailed enough to test drawing bitmap glyphs: strike choice,
halved levels of detail and bilinear filtering. Every image keeps a
transparent margin, so a quad edge never cuts a visible texel and drawing
reads the same single sampled and multisampled.

Three glyphs at U+E000 to U+E002 (a translucent color wheel, a fine
checkerboard in a rounded square, a face), each one em square from -0.2 to
0.8 em, in strikes of 40 and 160 pixels per em. Pixels are computed here,
supersampled four by four, so the font does not depend on an image library.

    python3 tool/make_bitmap_test_font.py
"""

import colorsys
import math
import struct
import zlib
from pathlib import Path

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import newTable
from fontTools.ttLib.tables.sbixGlyph import Glyph
from fontTools.ttLib.tables.sbixStrike import Strike

OUT = Path(__file__).resolve().parent.parent / "test" / "fonts" / "scene_text_color_bitmap.ttf"
NAMES = ["wheel", "checker", "face"]


def png(width, height, rgba):
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    raw = b"".join(b"\0" + bytes(rgba[y * width * 4:(y + 1) * width * 4]) for y in range(height))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def wheel(u, v):
    dx, dy = u - 0.5, v - 0.5
    r = math.hypot(dx, dy) / 0.46
    if r > 1:
        return (0, 0, 0, 0)
    hue = (math.atan2(dy, dx) / (2 * math.pi)) % 1
    red, green, blue = colorsys.hsv_to_rgb(hue, min(1, r * 1.2), 1)
    return (red, green, blue, 0.35 + 0.65 * (1 - r))


def checker(u, v):
    if min(u, v, 1 - u, 1 - v) < 0.04:
        return (0, 0, 0, 0)
    cell = (int(u * 40) + int(v * 40)) % 2
    stripe = (u + v) % 0.25 < 0.06
    if stripe:
        return (0.9, 0.2, 0.1, 1)
    return (0.1, 0.1, 0.2, 1) if cell else (0.95, 0.9, 0.3, 1)


def face(u, v):
    dx, dy = u - 0.5, v - 0.5
    if dx * dx + dy * dy > 0.22:
        return (0, 0, 0, 0)
    for ex in (0.36, 0.64):
        if (u - ex) ** 2 + (v - 0.4) ** 2 < 0.004:
            return (0.25, 0.15, 0.1, 1)
    if 0.6 < v < 0.68 and abs(dx) < 0.18 and (dx * dx) * 3 + 0.6 < v:
        return (0.6, 0.15, 0.15, 1)
    shade = 1 - 0.5 * (dx * dx + dy * dy)
    return (1.0 * shade, 0.8 * shade, 0.2, 1)


def image(paint, size):
    out = bytearray(size * size * 4)
    for y in range(size):
        for x in range(size):
            acc = [0.0, 0.0, 0.0, 0.0]
            for sy in range(4):
                for sx in range(4):
                    r, g, b, a = paint((x + (sx + 0.5) / 4) / size, (y + (sy + 0.5) / 4) / size)
                    acc[0] += r * a
                    acc[1] += g * a
                    acc[2] += b * a
                    acc[3] += a
            a = acc[3] / 16
            o = (y * size + x) * 4
            if a > 0:
                out[o:o + 3] = bytes(round(min(1, c / 16 / a) * 255) for c in acc[:3])
            out[o + 3] = round(a * 255)
    return bytes(out)


def main():
    order = [".notdef", *NAMES]
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({0xE000 + i: name for i, name in enumerate(NAMES)})
    glyphs = {}
    for name in order:
        pen = TTGlyphPen(None)
        if name == ".notdef":
            pen.moveTo((50, -200))
            pen.lineTo((950, -200))
            pen.lineTo((950, 800))
            pen.lineTo((50, 800))
            pen.closePath()
        glyphs[name] = pen.glyph()
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics({name: (1000, 0) for name in order})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({"familyName": "Scene Color Bitmap", "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800, usWinDescent=200)
    fb.setupPost()
    fb.font["head"].created = fb.font["head"].modified = 3406620150
    fb.font.recalcTimestamp = False
    table = newTable("sbix")
    table.version = 1
    table.flags = 1
    table.strikes = {}
    for ppem in (40, 160):
        strike = Strike(ppem=ppem, resolution=72)
        for name, paint in zip(NAMES, (wheel, checker, face)):
            strike.glyphs[name] = Glyph(glyphName=name, originOffsetX=0,
                                        originOffsetY=-ppem // 5, graphicType="png ",
                                        imageData=png(ppem, ppem, image(paint, ppem)))
        table.strikes[ppem] = strike
    fb.font["sbix"] = table
    fb.save(OUT)
    print(f"{OUT.name} {OUT.stat().st_size} bytes")


if __name__ == "__main__":
    main()
