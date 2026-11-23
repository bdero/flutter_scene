"""Build small CFF fonts and outline and cubic conversion reference data.

    python3 tool/make_cff_test_fonts.py
    python3 tool/make_cff_test_fonts.py --cu2qu-font /path/to/font.otf

Requires fontTools. The optional font mode prints JSON without writing files.
"""

import os
import argparse
import copy
import json
import random
from pathlib import Path

from fontTools.cffLib import FDArrayIndex, FDSelect, FontDict, SubrsIndex
from fontTools.cffLib.CFFToCFF2 import convertCFFToCFF2
from fontTools.cu2qu import curve_to_quadratic
from fontTools.fontBuilder import FontBuilder
from fontTools.misc.psCharStrings import T2CharString
from fontTools.pens.basePen import BasePen
from fontTools.pens.t2CharStringPen import T2CharStringPen
from fontTools.ttLib import TTFont
from fontTools.varLib.builder import buildVarData

from outlines_oracle import TextPen

OUT = Path(__file__).resolve().parent.parent / "test" / "fonts"


def charstring(program):
    return T2CharString(program=program)


def setup_font(programs, family):
    fb = FontBuilder(1000, isTTF=False)
    order = list(programs)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({0x20 + i: name for i, name in enumerate(order[1:])})
    fb.setupHorizontalMetrics({name: (500 + i * 10, 0)
                               for i, name in enumerate(order)})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({"familyName": family, "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200,
                usWinAscent=1000, usWinDescent=300,
                sxHeight=500, sCapHeight=700)
    fb.setupPost()
    fb.font["head"].created = fb.font["head"].modified = 2082844800
    return fb


def save_font(font, stem):
    path = OUT / f"{stem}.otf"
    font.recalcTimestamp = False
    font.save(path)
    loaded = TTFont(path)
    glyph_set = loaded.getGlyphSet()
    lines = []
    for gid, name in enumerate(loaded.getGlyphOrder()):
        pen = TextPen(glyph_set)
        glyph_set[name].draw(pen)
        lines.append(f"{gid} {' '.join(pen.parts)}".rstrip())
    (OUT / f"{stem}_outlines.txt").write_text("\n".join(lines) + "\n")
    (OUT / f"{stem}_metrics.json").write_text(json.dumps({
        "advances": [loaded["hmtx"][name][0]
                     for name in loaded.getGlyphOrder()],
        "names": loaded.getGlyphOrder(),
    }, separators=(",", ":")) + "\n")
    print(f"{path.name} {path.stat().st_size} bytes {len(lines)} glyphs")
    return loaded


def make_name_keyed():
    programs = {
        ".notdef": [100, 0, 0, "rmoveto", 100, 0, 0, 100, -100, 0,
                    "rlineto", "endchar"],
        "space": [110, "endchar"],
        "A": [120, 20, 0, "rmoveto", 180, 500, 180, -500, "rlineto",
              "endchar"],
        "acute": [130, 100, 600, "rmoveto", 50, 80, 30, -20, -50, -80,
                  "rlineto", "endchar"],
        "Aacute": [140, 20, 30, 65, 194, "endchar"],
        "subrs": [150, 10, 10, "rmoveto", -107, "callsubr", -107,
                  "callgsubr", "endchar"],
        "hints": [160, 0, 10, "hstem", 20, 10, "hstemhm", 0, 10, "vstem",
                  20, 10, "vstemhm", 40, 10, 60, 10, 80, 10, 100, 10,
                  120, 10, "hintmask", b"\xff\x80", 0, 0, "rmoveto",
                  100, 0, "rlineto", "cntrmask", b"\xaa\x80", 0, 100,
                  "rlineto", "endchar"],
        "flex": [170, 0, 0, "rmoveto", 20, 10, 30, 40, 50, -10,
                 60, -10, 30, -40, 20, 10, 50, "flex", "endchar"],
        "hflex": [180, 0, 0, "rmoveto", 20, 30, 40, 50, 60, 30, 20,
                  "hflex", "endchar"],
        "hflex1": [190, 0, 0, "rmoveto", 20, 10, 30, 40, 50, 60,
                   30, -20, 20, "hflex1", "endchar"],
        "flex1x": [200, 0, 0, "rmoveto", 20, 10, 30, 40, 50, -10,
                   60, -10, 30, -20, 20, "flex1", "endchar"],
        "flex1y": [210, 0, 0, "rmoveto", 10, 20, 40, 30, -10, 50,
                   -10, 60, -20, 30, 20, "flex1", "endchar"],
        "lines": [220, 50, "hmoveto", 100, 50, -100, "hlineto",
                  40, 50, -40, "vlineto", 20, "vmoveto", 10, 20, -10, 30,
                  "rlineto", "endchar"],
        "rrcurveto": [230, 0, 0, "rmoveto", 10, 20, 30, 40, 50, 60,
                      -10, -20, -30, -40, -50, -60, "rrcurveto", "endchar"],
        "hhcurveto": [240, 0, 0, "rmoveto", 5, 10, 20, 30, 40,
                      10, 20, 30, 40, "hhcurveto", "endchar"],
        "vvcurveto": [250, 0, 0, "rmoveto", 5, 10, 20, 30, 40,
                      10, 20, 30, 40, "vvcurveto", "endchar"],
        "hvcurveto": [260, 0, 0, "rmoveto", 10, 20, 30, 40,
                      50, 60, 70, 80, 90, "hvcurveto", "endchar"],
        "vhcurveto": [270, 0, 0, "rmoveto", 10, 20, 30, 40,
                      50, 60, 70, 80, 90, "vhcurveto", "endchar"],
        "hvlast": [280, 0, 0, "rmoveto", 10, 20, 30, 40, 50,
                   "hvcurveto", "endchar"],
        "vhlast": [290, 0, 0, "rmoveto", 10, 20, 30, 40, 50,
                   "vhcurveto", "endchar"],
        "rcurveline": [300, 0, 0, "rmoveto", 10, 20, 30, 40, 50, 60,
                       10, 20, "rcurveline", "endchar"],
        "rlinecurve": [310, 0, 0, "rmoveto", 10, 20, 30, 40,
                       10, 20, 30, 40, 50, 60, "rlinecurve", "endchar"],
        "fraction": [320, 0.25, -0.5, "rmoveto", 1500, 0.125, 0.5, -500,
                     "rlineto", "endchar"],
        "defaultwidth": [0, 0, "rmoveto", 0, 100, "rlineto", "endchar"],
        "vmovewidth": [340, 20, "vmoveto", 20, 30, "rlineto", "endchar"],
        "closedline": [350, 0, 0, "rmoveto", 100, 0, -100, 0, "rlineto",
                       "endchar"],
        "emptymove": [360, 20, 30, "rmoveto", "endchar"],
    }
    fb = setup_font(programs, "Scene CFF Test")
    fb.setupCFF("SceneCFFTest", {},
                {name: charstring(p) for name, p in programs.items()},
                {"nominalWidthX": 400, "defaultWidthX": 730})
    cff = fb.font["CFF "].cff
    top = cff.topDictIndex[0]
    subrs = top.Private.Subrs = SubrsIndex()
    for program in ([80, 0, "rlineto", -106, "callsubr", "return"],
                    [0, 60, "rlineto", "return"]):
        subrs.append(T2CharString(program=program, private=top.Private,
                                 globalSubrs=cff.GlobalSubrs))
    cff.GlobalSubrs.append(T2CharString(
        program=[-80, 0, "rlineto", "return"], private=top.Private,
        globalSubrs=cff.GlobalSubrs))
    font = save_font(fb.font, "scene_text_cff")
    glyph_set = font.getGlyphSet()
    pen = T2CharStringPen(540, glyph_set)
    glyph_set["Aacute"].draw(pen)
    top = font["CFF "].cff.topDictIndex[0]
    top.CharStrings["Aacute"] = pen.getCharString(
        private=top.Private, globalSubrs=font["CFF "].cff.GlobalSubrs)
    convertCFFToCFF2(font)
    save_font(font, "scene_text_cff2")


def make_cid():
    programs = {".notdef": ["endchar"]}
    for i in range(1, 5):
        programs[f"cid{i:05}"] = [i * 20, 0, "rmoveto", -107, "callsubr",
                                   "endchar"]
    fb = setup_font(programs, "Scene CID Test")
    fb.setupCFF("SceneCIDTest", {},
                {name: charstring(p) for name, p in programs.items()},
                {"defaultWidthX": 500})
    cff = fb.font["CFF "].cff
    top = cff.topDictIndex[0]
    top.ROS = ("Adobe", "Identity", 0)
    top.CIDCount = len(programs)
    top.FDArray = FDArrayIndex()
    top.FDArray.strings = None
    top.FDArray.GlobalSubrs = cff.GlobalSubrs
    for index in range(2):
        fd = FontDict()
        fd.FontName = f"SceneCIDTest{index}"
        fd.Private = copy.deepcopy(top.Private)
        fd.Private.Subrs = SubrsIndex()
        fd.Private.Subrs.append(T2CharString(
            program=[40 + 20 * index, 50 + 30 * index, "rlineto", "return"],
            private=fd.Private, globalSubrs=cff.GlobalSubrs))
        top.FDArray.append(fd)
    del top.Private
    top.FDSelect = FDSelect(format=0)
    top.FDSelect.gidArray = [0, 0, 1, 1, 0]
    top.CharStrings.fdArray = top.FDArray
    top.CharStrings.fdSelect = top.FDSelect
    for i, name in enumerate(programs):
        cs = top.CharStrings[name]
        cs.fdSelectIndex = top.FDSelect[i]
        cs.private = top.FDArray[top.FDSelect[i]].Private
    for fmt in (0, 3):
        top.FDSelect.format = fmt
        save_font(fb.font, f"scene_text_cid{fmt}")
    converted = TTFont(OUT / "scene_text_cid3.otf")
    converted.getGlyphOrder()
    convertCFFToCFF2(converted)
    for fmt in (0, 3, 4):
        converted["CFF2"].cff.topDictIndex[0].FDSelect.format = fmt
        save_font(converted, f"scene_text_cff2_fd{fmt}")


def make_blend():
    programs = {
        ".notdef": [],
        "blend": [10, 20, 100, -100, 2, "blend", "rmoveto",
                  1, "vsindex", 30, 40, 200, 300, -200, -300, 2, "blend",
                  "rlineto", 0, "vsindex", 10, 20, 30, 40, 50, 60,
                  100, 100, 100, 100, 100, 100, 6, "blend", "rrcurveto"],
    }
    fb = setup_font(programs, "Scene CFF2 Blend Test")
    fb.setupFvar([("wght", 100, 400, 900, "Weight")], [])
    fb.setupCFF2({name: charstring(p) for name, p in programs.items()},
                 regions=[{"wght": (0, 1, 1)}])
    store = fb.font["CFF2"].cff.topDictIndex[0].VarStore.otVarStore
    store.VarData.append(buildVarData([0, 0], None, optimize=False))
    store.VarDataCount = 2
    save_font(fb.font, "scene_text_cff2_blend")


def conversion_case(curve, tolerance, **extra):
    spline = curve_to_quadratic(list(zip(curve[::2], curve[1::2])), tolerance)
    return {"curve": curve, "tolerance": tolerance,
            "spline": [v for point in spline for v in point], **extra}


def make_random_curves():
    random_source = random.Random(73191)
    curves = [[random_source.uniform(-1000, 1000) for _ in range(8)]
              for _ in range(int(os.environ.get("CUBIC_CASES", "60")))]
    cases = [conversion_case(curve, tolerance)
             for curve in curves for tolerance in (0.05, 0.5, 2)]
    path = OUT / "cubic_to_quadratic.json"
    path.write_text(json.dumps({"cases": cases}, separators=(",", ":")) + "\n")
    print(f"{path.name} {path.stat().st_size} bytes {len(cases)} cases")


def font_curves(path):
    font = TTFont(path)
    glyph_set = font.getGlyphSet()
    cases = []

    class CurvePen(BasePen):
        def _moveTo(self, point):
            pass

        def _lineTo(self, point):
            pass

        def _qCurveToOne(self, control, point):
            pass

        def _curveToOne(self, first, second, end):
            points = (self._getCurrentPoint(), first, second, end)
            curve = [value for point in points for value in point]
            cases.append(conversion_case(curve, 0.5, glyph=gid,
                                         segment=self.segment))
            self.segment += 1

    for gid, name in enumerate(font.getGlyphOrder()):
        pen = CurvePen(glyph_set)
        pen.segment = 0
        glyph_set[name].draw(pen)
    print(json.dumps({"cases": cases}, separators=(",", ":")))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cu2qu-font")
    args = parser.parse_args()
    if args.cu2qu_font:
        font_curves(args.cu2qu_font)
        return
    OUT.mkdir(exist_ok=True)
    make_name_keyed()
    make_cid()
    make_blend()
    make_random_curves()


if __name__ == "__main__":
    main()
