"""Builds test/fonts/scene_text_emoji.ttf, a small synthetic color font for
emoji fallback tests: COLR and CPAL layers, a ZWJ sequence and a flag formed
by GSUB ligatures, and a heart whose default presentation is text. Needs
fontTools.

    python3 tool/make_emoji_test_font.py
"""
import os

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "test", "fonts", "scene_text_emoji.ttf")


def square(x0, y0, x1, y1):
    pen = TTGlyphPen(None)
    pen.moveTo((x0, y0))
    pen.lineTo((x1, y0))
    pen.lineTo((x1, y1))
    pen.lineTo((x0, y1))
    pen.closePath()
    return pen.glyph()


def empty():
    return TTGlyphPen(None).glyph()


emoji = ["smiley", "heart", "woman", "laptop", "ri_u", "ri_s", "flag_us",
         "woman_technologist"]
order = [".notdef", "space", "zwj", "layer_back", "layer_front"] + emoji
glyphs = {
    ".notdef": square(50, 0, 450, 700),
    "space": empty(),
    "zwj": empty(),
    "layer_back": square(0, -100, 1000, 900),
    "layer_front": square(250, 150, 750, 650),
}
for name in emoji:
    glyphs[name] = square(0, -100, 1000, 900)

fb = FontBuilder(1000, isTTF=True)
fb.setupGlyphOrder(order)
fb.setupCharacterMap({
    0x20: "space",
    0x200D: "zwj",
    0x1F600: "smiley",
    0x2764: "heart",
    0x1F469: "woman",
    0x1F4BB: "laptop",
    0x1F1FA: "ri_u",
    0x1F1F8: "ri_s",
})
fb.setupGlyf(glyphs)
metrics = {name: (1000, 0) for name in order}
metrics["space"] = (250, 0)
metrics["zwj"] = (0, 0)
fb.setupHorizontalMetrics(metrics)
fb.setupHorizontalHeader(ascent=900, descent=-100, lineGap=0)
fb.setupNameTable({"familyName": "Scene Emoji Test", "styleName": "Regular"})
fb.setupOS2(sTypoAscender=900, sTypoDescender=-100, sTypoLineGap=0,
            usWinAscent=900, usWinDescent=100, fsSelection=0x40,
            usWeightClass=400)
fb.setupPost()
fb.setupCPAL([[(1.0, 0.8, 0.0, 1.0), (0.8, 0.1, 0.1, 1.0)]])
fb.setupCOLR({
    name: [("layer_back", 0), ("layer_front", 1)] for name in emoji
})
addOpenTypeFeaturesFromString(fb.font, """
languagesystem DFLT dflt;
feature ccmp {
  sub woman zwj laptop by woman_technologist;
  sub ri_u ri_s by flag_us;
} ccmp;
""")
fb.save(OUT)
print(OUT, os.path.getsize(OUT))
