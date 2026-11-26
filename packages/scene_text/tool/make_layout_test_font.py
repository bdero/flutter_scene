"""Writes test/fonts/scene_text_layout.ttf, a synthetic font for layout
tests: Latin with an f_i ligature and kerning, digits, Hebrew, Arabic with
joining forms and a lam-alef ligature, a few CJK characters, a combining
acute, hyphens, an ellipsis and spaces. Glyphs are boxes whose advances
differ, so positions in tests follow from the advances alone.

    python3 tool/make_layout_test_font.py
"""

from pathlib import Path

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

OUT = Path(__file__).resolve().parent.parent / "test" / "fonts" / "scene_text_layout.ttf"

# Each glyph's name maps to its code point (None when unmapped) and advance.
GLYPHS = {".notdef": (None, 500)}


def add(name, cp, advance):
    GLYPHS[name] = (cp, advance)


add("space", 0x20, 250)
add("nbspace", 0xA0, 250)
add("ideographicspace", 0x3000, 1000)
for i in range(26):
    add(chr(0x41 + i), 0x41 + i, 600 + (i % 4) * 50)
    add(chr(0x61 + i), 0x61 + i, 400 + (i % 5) * 40)
add("f_i", None, 640)
for i in range(10):
    add("digit%d" % i, 0x30 + i, 500)
for name, cp, advance in [
    ("period", 0x2E, 250), ("comma", 0x2C, 250), ("exclam", 0x21, 300),
    ("question", 0x3F, 450), ("parenleft", 0x28, 300), ("parenright", 0x29, 300),
    ("hyphen", 0x2D, 330), ("hyphentwo", 0x2010, 310), ("ellipsis", 0x2026, 900),
    ("obj", 0xFFFC, 1000), ("acutecomb", 0x301, 0),
]:
    add(name, cp, advance)
for i in range(27):
    add("he%d" % i, 0x5D0 + i, 500 + (i % 3) * 100)
for cp in (0x4E00, 0x4E8C, 0x4E09, 0x4E2D, 0x6587, 0x3042, 0x3044, 0x3001, 0x3002):
    add("cjk%04X" % cp, cp, 1000)

# Arabic dual-joining letters take initial, medial and final forms; alef
# joins only on its right.
DUAL = {"beh": 0x628, "lam": 0x644, "meem": 0x645, "heh": 0x647,
        "yeh": 0x64A, "noon": 0x646, "seen": 0x633}
for i, (name, cp) in enumerate(DUAL.items()):
    add(name, cp, 600 + i * 20)
    add(name + ".init", None, 400 + i * 20)
    add(name + ".medi", None, 350 + i * 20)
    add(name + ".fina", None, 550 + i * 20)
add("alef", 0x627, 300)
add("alef.fina", None, 320)
add("lam_alef", None, 700)
add("lam_alef.fina", None, 720)

FEATURES = """
languagesystem DFLT dflt;
languagesystem latn dflt;
languagesystem arab dflt;
languagesystem hebr dflt;
languagesystem hani dflt;
languagesystem kana dflt;

@DUAL = [%(dual)s];
@DUAL_INIT = [%(init)s];
@DUAL_MEDI = [%(medi)s];
@DUAL_FINA = [%(fina)s];

feature init { sub @DUAL by @DUAL_INIT; } init;
feature medi { sub @DUAL by @DUAL_MEDI; } medi;
feature fina { sub @DUAL by @DUAL_FINA; sub alef by alef.fina; } fina;
feature rlig {
  sub lam.init alef.fina by lam_alef;
  sub lam.medi alef.fina by lam_alef.fina;
} rlig;
feature liga { sub f i by f_i; } liga;
feature kern {
  pos A V -80;
  pos V A -70;
  pos T o -60;
} kern;

table GDEF {
  GlyphClassDef , [f_i lam_alef lam_alef.fina], [acutecomb], ;
} GDEF;
""" % {
    "dual": " ".join(DUAL),
    "init": " ".join(n + ".init" for n in DUAL),
    "medi": " ".join(n + ".medi" for n in DUAL),
    "fina": " ".join(n + ".fina" for n in DUAL),
}


def box(advance, name):
    pen = TTGlyphPen(None)
    if name in ("space", "nbspace", "ideographicspace"):
        return pen.glyph()
    if name == "acutecomb":
        pen.moveTo((-200, 650)); pen.lineTo((-50, 650)); pen.lineTo((-50, 750)); pen.lineTo((-200, 750))
    else:
        inset = min(50, advance // 10)
        top = 700 if not name.startswith("he") else 600
        pen.moveTo((inset, 0)); pen.lineTo((advance - inset, 0))
        pen.lineTo((advance - inset, top)); pen.lineTo((inset, top))
    pen.closePath()
    return pen.glyph()


def main():
    order = list(GLYPHS)
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({cp: name for name, (cp, _) in GLYPHS.items() if cp is not None})
    fb.setupGlyf({name: box(advance, name) for name, (_, advance) in GLYPHS.items()})
    metrics = {}
    for name, (_, advance) in GLYPHS.items():
        g = fb.font["glyf"][name]
        g.recalcBounds(fb.font["glyf"])
        metrics[name] = (advance, getattr(g, "xMin", 0))
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=800, descent=-200, lineGap=0)
    fb.setupNameTable({"familyName": "Scene Layout", "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, sTypoLineGap=0,
                usWinAscent=800, usWinDescent=200, sxHeight=500, sCapHeight=700,
                fsSelection=0xC0, usWeightClass=400, version=4)
    fb.setupPost()
    fb.font["head"].created = fb.font["head"].modified = 3406620150
    fb.font.recalcTimestamp = False
    addOpenTypeFeaturesFromString(fb.font, FEATURES)
    fb.save(OUT)
    print(f"{OUT.name} {OUT.stat().st_size} bytes")


if __name__ == "__main__":
    main()
