"""Builds test/fonts/scene_text_test.ttf, a small synthetic font covering the
reader's cases, and the outline golden beside it (with
tool/outlines_oracle.py). Needs fontTools.

    python3 tool/make_test_font.py
"""
import io
import os
import subprocess
import sys

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "test", "fonts", "scene_text_test.ttf")

order = [".notdef", "space", "A", "V", "T", "o", "acute", "Aacute", "small",
         "ring", "smiley"]


def draw(pen, contours):
    for points in contours:
        pen.moveTo(points[0])
        for p in points[1:]:
            if isinstance(p, tuple) and len(p) == 2 and isinstance(p[0], tuple):
                pen.qCurveTo(*p)
            else:
                pen.lineTo(p)
        pen.closePath()


def glyph(contours=(), components=(), glyph_set=None):
    pen = TTGlyphPen(glyph_set)
    draw(pen, contours)
    for name, transform in components:
        pen.addComponent(name, transform)
    return pen.glyph()


glyphs = {
    ".notdef": glyph([[(50, 0), (450, 0), (450, 700), (50, 700)],
                      [(100, 50), (100, 650), (400, 650), (400, 50)]]),
    "space": glyph(),
    # A triangle with a triangular counter.
    "A": glyph([[(0, 0), (600, 0), (300, 700)],
                [(200, 150), (300, 450), (400, 150)]]),
    "V": glyph([[(0, 700), (300, 0), (600, 700), (450, 700), (300, 300),
                 (150, 700)]]),
    "T": glyph([[(0, 600), (0, 700), (600, 700), (600, 600), (350, 600),
                 (350, 0), (250, 0), (250, 600)]]),
    "acute": glyph([[(250, 750), (400, 900), (450, 850), (300, 720)]]),
}
# A composite: A plus the acute, offset.
glyphs["Aacute"] = glyph(components=[("A", (1, 0, 0, 1, 0, 0)),
                                     ("acute", (1, 0, 0, 1, 20, 0))],
                         glyph_set=glyphs)
# A scaled and rotated component.
glyphs["small"] = glyph(components=[("V", (0.5, 0.25, -0.25, 0.5, 100, 50))],
                        glyph_set=glyphs)

# Quadratic contours, one of them all off-curve, drawn with qCurveTo and the
# None on-curve terminator.
pen = TTGlyphPen(None)
pen.qCurveTo((300, 0), (600, 350), (300, 700), (0, 350), None)
pen.closePath()
pen.moveTo((300, 150))
pen.qCurveTo((150, 150), (150, 350))
pen.qCurveTo((150, 550), (300, 550))
pen.qCurveTo((450, 550), (450, 350))
pen.qCurveTo((450, 150), (300, 150))
pen.closePath()
glyphs["o"] = pen.glyph()
glyphs["ring"] = glyph([[(100, 100), (500, 100), (500, 500), (100, 500)]])
glyphs["smiley"] = glyph([[(0, 0), (700, 0), (700, 700), (0, 700)]])

fb = FontBuilder(1000, isTTF=True)
fb.setupGlyphOrder(order)
fb.setupCharacterMap({0x20: "space", 0x41: "A", 0x56: "V", 0x54: "T",
                      0x6f: "o", 0xb4: "acute", 0xc1: "Aacute",
                      0x2218: "ring", 0x1f600: "smiley"})
fb.setupGlyf(glyphs)
advances = {".notdef": 500, "space": 250, "A": 600, "V": 600, "T": 600,
            "o": 600, "acute": 300, "Aacute": 600, "small": 400, "ring": 600,
            "smiley": 700}
metrics = {}
for name in order:
    g = fb.font["glyf"][name]
    g.recalcBounds(fb.font["glyf"])
    metrics[name] = (advances[name], getattr(g, "xMin", 0))
fb.setupHorizontalMetrics(metrics)
fb.setupHorizontalHeader(ascent=800, descent=-200, lineGap=100)
fb.setupNameTable({"familyName": "Scene Test", "styleName": "Regular"})
fb.setupOS2(sTypoAscender=750, sTypoDescender=-250, sTypoLineGap=0,
            usWinAscent=900, usWinDescent=250, sxHeight=500, sCapHeight=700,
            fsSelection=0x40, usWeightClass=400)
fb.setupPost()
addOpenTypeFeaturesFromString(fb.font, """
languagesystem DFLT dflt;
languagesystem latn dflt;
@LEFT = [T];
@RIGHT = [o A];
feature kern {
  pos A V -80;
  pos V A -70;
  pos @LEFT @RIGHT -50;
} kern;
""")
fb.save(OUT)
golden = subprocess.run([sys.executable, "-I", os.path.join(HERE, "outlines_oracle.py"), OUT],
                        capture_output=True, text=True, check=True).stdout
with open(OUT.replace(".ttf", "_outlines.txt"), "w") as f:
    f.write(golden)
print(OUT, os.path.getsize(OUT))
