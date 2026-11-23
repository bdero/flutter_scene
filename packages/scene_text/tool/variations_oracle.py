"""Print variable outlines and advances, or rebuild the synthetic fixtures.

    python3 tool/variations_oracle.py font.ttf wght=650 wdth=110
    python3 tool/variations_oracle.py --build
    python3 tool/variations_oracle.py --locations font.ttf
"""
import argparse
import json
import math
from pathlib import Path
import random
import struct
import subprocess
import sys
import time
import tempfile

from fontTools.pens.basePen import BasePen
from fontTools.ttLib import TTFont


def n(value):
    value = round(value * 1000) / 1000
    return str(int(value)) if value == int(value) else repr(value)


class TextPen(BasePen):
    def __init__(self, glyph_set):
        super().__init__(glyph_set)
        self.parts = []

    def _moveTo(self, p):
        self.parts.append(f"M {n(p[0])} {n(p[1])}")

    def _lineTo(self, p):
        self.parts.append(f"L {n(p[0])} {n(p[1])}")

    def _qCurveToOne(self, c, p):
        self.parts.append(f"Q {n(c[0])} {n(c[1])} {n(p[0])} {n(p[1])}")

    def _curveToOne(self, a, b, p):
        self.parts.append(
            f"C {n(a[0])} {n(a[1])} {n(b[0])} {n(b[1])} {n(p[0])} {n(p[1])}")

    def _closePath(self):
        self.parts.append("Z")

    def _endPath(self):
        self.parts.append("Z")


def outline_lines(font, location):
    glyph_set = font.getGlyphSet(location=location, normalized=False)
    lines = []
    for gid, name in enumerate(font.getGlyphOrder()):
        pen = TextPen(glyph_set)
        glyph = glyph_set[name]
        glyph.draw(pen)
        parts = [str(gid), *pen.parts, "A", n(glyph.width)]
        lines.append(" ".join(parts))
    return lines


def locations(font):
    axes = font["fvar"].axes
    result = [{"name": "default", "coordinates": {}}]
    for axis in axes:
        for label, value in [("minimum", axis.minValue), ("maximum", axis.maxValue)]:
            result.append({"name": f"{axis.axisTag}-{label}",
                           "coordinates": {axis.axisTag: value}})
    for i, instance in enumerate(font["fvar"].instances):
        result.append({"name": f"named-{i}", "coordinates": instance.coordinates})
    rng = random.Random(157)
    for i in range(2):
        result.append({"name": f"interior-{i}", "coordinates": {
            axis.axisTag: rng.uniform(axis.minValue, axis.maxValue) for axis in axes}})
    return result


def compare(binary, font, path, shard=(0, 1)):
    failures = 0
    for index, case in enumerate(locations(font)):
        if index % shard[1] != shard[0]:
            continue
        start = time.perf_counter()
        location = case["coordinates"]
        expected = "\n".join(outline_lines(font, location)) + "\n"
        process = subprocess.run(
            [binary, str(path), *[f"{tag}={value}" for tag, value in location.items()]],
            capture_output=True, text=True, check=True)
        actual = process.stdout
        with tempfile.TemporaryDirectory(prefix="scene_variations_") as directory:
            oracle_file, dart_file = Path(directory) / "oracle.txt", Path(directory) / "dart.txt"
            oracle_file.write_text(expected)
            dart_file.write_text(actual)
            diff = subprocess.run(["diff", "-q", str(oracle_file), str(dart_file)],
                                  capture_output=True, text=True)
        failures += diff.returncode != 0
        mismatched_glyphs = 0
        different_numbers = 0
        max_difference = 0
        structural = 0
        examples = []
        expected_lines, actual_lines = expected.splitlines(), actual.splitlines()
        structural += abs(len(expected_lines) - len(actual_lines))
        for left, right in zip(expected_lines, actual_lines):
            if left == right:
                continue
            mismatched_glyphs += 1
            if len(examples) < 3:
                examples.append(left.split()[0])
            left_tokens, right_tokens = left.split(), right.split()
            if len(left_tokens) != len(right_tokens):
                structural += 1
                continue
            for a, b in zip(left_tokens, right_tokens):
                if a == b:
                    continue
                try:
                    difference = abs(float(a) - float(b))
                except ValueError:
                    structural += 1
                    continue
                different_numbers += 1
                max_difference = max(max_difference, difference)
        print(json.dumps({"font": Path(path).name, **case, "glyphs": len(expected_lines),
                          "diff_exit": diff.returncode, "mismatched_glyphs": mismatched_glyphs,
                          "different_numbers": different_numbers,
                          "max_difference": max_difference, "structural": structural,
                          "examples": examples, "seconds": time.perf_counter() - start}), flush=True)
    return 1 if failures else 0


def metrics_at(font, location):
    from fontTools.varLib.varStore import VarStoreInstancer
    os2, hhea, post = font["OS/2"], font["hhea"], font["post"]
    values = {
        "ascender": hhea.ascent, "descender": hhea.descent,
        "lineGap": hhea.lineGap, "xHeight": os2.sxHeight,
        "capHeight": os2.sCapHeight, "underlinePosition": post.underlinePosition,
        "underlineThickness": post.underlineThickness,
        "strikeoutPosition": os2.yStrikeoutPosition,
        "strikeoutThickness": os2.yStrikeoutSize,
    }
    tags = {"hasc": "ascender", "hdsc": "descender", "hlgp": "lineGap",
            "xhgt": "xHeight", "cpht": "capHeight", "undo": "underlinePosition",
            "unds": "underlineThickness", "strs": "strikeoutThickness",
            "stro": "strikeoutPosition"}
    table = font["MVAR"].table
    store = VarStoreInstancer(table.VarStore, font["fvar"].axes,
                             font.normalizeLocation(location))
    for record in table.ValueRecord:
        if record.ValueTag in tags:
            values[tags[record.ValueTag]] += store[record.VarIdx]
    return values


def build_fixtures():
    from fontTools.designspaceLib import AxisDescriptor
    from fontTools.fontBuilder import FontBuilder
    from fontTools.pens.ttGlyphPen import TTGlyphPen
    from fontTools.ttLib import newTable
    from fontTools.ttLib.tables import otTables
    from fontTools.ttLib.tables.DefaultTable import DefaultTable
    from fontTools.ttLib.tables.TupleVariation import TupleVariation
    from fontTools.varLib.builder import (
        buildDeltaSetIndexMap, buildVarData, buildVarRegionList, buildVarStore)

    out = Path(__file__).resolve().parent.parent / "test" / "fonts"
    order = [".notdef", "space", "box", "curve", "composite", "scaled", "dense"]

    def polygon(points):
        pen = TTGlyphPen(None)
        pen.moveTo(points[0])
        for point in points[1:]:
            pen.lineTo(point)
        pen.closePath()
        return pen.glyph()

    glyphs = {
        ".notdef": polygon([(0, 0), (400, 0), (400, 600), (0, 600)]),
        "space": TTGlyphPen(None).glyph(),
        "box": polygon([(0, 0), (200, 0), (400, 0), (400, 600),
                        (200, 600), (0, 600)]),
        "dense": polygon([(round(250 + 200 * math.cos(i * math.tau / 300)),
                           round(250 + 200 * math.sin(i * math.tau / 300)))
                          for i in range(300)]),
    }
    pen = TTGlyphPen(None)
    pen.moveTo((0, 0))
    pen.qCurveTo((0, 600), (400, 600), (400, 0))
    pen.closePath()
    glyphs["curve"] = pen.glyph()
    pen = TTGlyphPen(glyphs)
    pen.addComponent("box", (1, 0, 0, 1, 0, 0))
    pen.addComponent("curve", (1, 0, 0, 1, 100, 700))
    glyphs["composite"] = pen.glyph()
    pen = TTGlyphPen(glyphs)
    pen.addComponent("composite", (0.5, 0.25, -0.25, 0.5, 350, 100))
    glyphs["scaled"] = pen.glyph()

    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({32: "space", 65: "box", 66: "curve", 67: "composite",
                          68: "scaled", 69: "dense"})
    fb.setupGlyf(glyphs)
    metrics = {}
    for name in order:
        g = fb.font["glyf"][name]
        g.recalcBounds(fb.font["glyf"])
        metrics[name] = (250 if name == "space" else 600, getattr(g, "xMin", 0))
    fb.setupHorizontalMetrics(metrics)
    fb.setupHorizontalHeader(ascent=800, descent=-200, lineGap=100)
    fb.setupNameTable({"familyName": "Scene Variations", "styleName": "Regular"})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, sTypoLineGap=100,
                usWinAscent=1500, usWinDescent=300, sxHeight=500, sCapHeight=700,
                yStrikeoutSize=50, yStrikeoutPosition=300, fsSelection=0x40)
    fb.setupPost(underlinePosition=-100, underlineThickness=50)
    axis_specs = [("wght", 100, 400, 900, "Weight"), ("wdth", 75, 100, 125, "Width")]
    instances = [
        {"location": {"wght": 400, "wdth": 100}, "stylename": "Regular",
         "postscriptfontname": "SceneVariations-Regular"},
        {"location": {"wght": 650, "wdth": 112.5}, "stylename": "Wide Bold",
         "postscriptfontname": "SceneVariations-WideBold"},
    ]
    fb.setupFvar(axis_specs, instances)
    fb.font["fvar"].axes[1].flags = 1
    descriptors = []
    for tag, minimum, default, maximum, name in axis_specs:
        axis = AxisDescriptor()
        axis.tag, axis.name = tag, name
        axis.minimum, axis.default, axis.maximum = minimum, default, maximum
        axis.map = ([(100, 100), (400, 400), (650, 775), (900, 900)] if tag == "wght"
                    else [(75, 75), (87.5, 93.75), (100, 100), (125, 125)])
        descriptors.append(axis)
    fb.setupAvar(descriptors)

    positive = {"wght": (0, 1, 1)}
    negative = {"wght": (-1, -1, 0)}
    width = {"wdth": (0, 1, 1)}
    intermediate = {"wght": (0.25, 0.5, 0.75), "wdth": (0, 1, 1)}
    variations = {}
    for gid, name in enumerate(order):
        g = glyphs[name]
        count = len(g.components) if g.isComposite() else len(getattr(g, "coordinates", []))
        primary = [None] * (count + 4)
        if count:
            primary[0] = (0, 10)
            primary[count - 1] = (70 + gid, 150)
        primary[count:count + 4] = [(0, 0), (80 + gid * 5, 0), (0, 0), (0, 0)]
        secondary = [None] * (count + 4)
        if count:
            secondary[0] = (0, -10)
            secondary[count - 1] = (-30, -50)
        secondary[count:count + 4] = [(0, 0), (-40, 0), (0, 0), (0, 0)]
        broad = [(10 if i < count else 0, 0) for i in range(count + 4)]
        broad[count + 1] = (30, 0)
        local = [None] * (count + 4)
        if count:
            local[min(1, count - 1)] = (160, -140)
        local[count:count + 4] = [(0, 0), (20, 0), (0, 0), (0, 0)]
        variations[name] = [TupleVariation(positive, primary),
                            TupleVariation(negative, secondary),
                            TupleVariation(width, broad),
                            TupleVariation(intermediate, local)]
    dense_subset = [(12, -8)] * 130 + [None] * 170 + [(0, 0)] * 4
    variations["dense"].append(TupleVariation({"wght": (0, 0.25, 0.5)}, dense_subset))
    fb.setupGvar(variations)
    regions = buildVarRegionList([positive, width, negative], ["wght", "wdth"])
    hvar = newTable("HVAR")
    hvar.table = otTables.HVAR()
    hvar.table.Version = 0x00010000
    rows = [[100 + gid * 10, 30, -40] for gid in range(len(order))]
    long_rows = [[40000, 300, -30]]
    hvar.table.VarStore = buildVarStore(
        regions, [buildVarData([0, 1, 2], rows[::-1]),
                  buildVarData([0, 1, 2], long_rows)])
    hvar.table.AdvWidthMap = buildDeltaSetIndexMap([len(order) - 1 - i for i in range(len(order))])
    hvar.table.AdvWidthMap.mapping[-1] = 0x10000
    hvar.table.LsbMap = None
    hvar.table.RsbMap = None
    fb.font["HVAR"] = hvar

    mvar = newTable("MVAR")
    mvar.table = otTables.MVAR()
    mvar.table.Version = 0x00010000
    mvar.table.Reserved = 0
    tags = sorted(["hasc", "hdsc", "hlgp", "xhgt", "cpht", "undo", "unds", "strs", "stro"])
    mvar.table.ValueRecordSize = 8
    mvar.table.ValueRecordCount = len(tags)
    mvar.table.ValueRecord = []
    metric_rows = []
    for i, tag in enumerate(tags):
        record = otTables.MetricsValueRecord()
        record.ValueTag, record.VarIdx = tag, i
        mvar.table.ValueRecord.append(record)
        metric_rows.append([(i + 1) * 10, -(i + 1) * 2, i + 1])
    mvar.table.VarStore = buildVarStore(regions, [buildVarData([0, 1, 2], metric_rows)])
    fb.font["MVAR"] = mvar
    fonts = []
    main_path = out / "scene_text_variations.ttf"
    fb.save(main_path)
    fonts.append(main_path)

    raw_hvar = hvar.compile(fb.font)
    map_offset = struct.unpack_from(">I", raw_hvar, 8)[0]
    assert raw_hvar[map_offset] == 0
    format1 = (raw_hvar[:map_offset] + bytes([1, raw_hvar[map_offset + 1]]) + b"\0\0" +
               raw_hvar[map_offset + 2:])
    for offset_position in [4, 8, 12, 16]:
        offset = struct.unpack_from(">I", format1, offset_position)[0]
        if offset > map_offset:
            mutable = bytearray(format1)
            struct.pack_into(">I", mutable, offset_position, offset + 2)
            format1 = bytes(mutable)
    table = DefaultTable("HVAR")
    table.data = format1
    fb.font["HVAR"] = table
    map1_path = out / "scene_text_variations_map1.ttf"
    fb.save(map1_path)
    fonts.append(map1_path)
    del fb.font["HVAR"]
    phantom_path = out / "scene_text_variations_phantom.ttf"
    fb.save(phantom_path)
    fonts.append(phantom_path)

    cases = [({}, "default"), ({"wght": 100}, "weight-minimum"),
             ({"wght": 900}, "weight-maximum"), ({"wdth": 75}, "width-minimum"),
             ({"wdth": 125}, "width-maximum"),
             ({"wght": 650, "wdth": 112.5}, "named-wide-bold"),
             ({"wght": 525, "wdth": 125}, "intermediate"),
             ({"wght": 250, "wdth": 87.5}, "negative-interior"),
             ({"wght": 9000, "wdth": 1}, "clamped")]
    for path in fonts:
        font = TTFont(path)
        data = [{"name": name, "location": location,
                 "normalized": list(font.normalizeLocation(location).values()),
                 "lines": outline_lines(font, location), "metrics": metrics_at(font, location)}
                for location, name in cases]
        golden = path.with_suffix(".json")
        golden.write_text(json.dumps(data, indent=2) + "\n")
        print(f"{path.name} {path.stat().st_size} bytes, {golden.name} {len(data)} locations")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", action="store_true")
    parser.add_argument("--locations", action="store_true")
    parser.add_argument("--compare", metavar="DART_EXECUTABLE")
    parser.add_argument("--shard", default="0/1", metavar="INDEX/COUNT")
    parser.add_argument("font", nargs="?")
    parser.add_argument("location", nargs="*")
    args = parser.parse_args()
    if args.build:
        build_fixtures()
        return
    if not args.font:
        parser.error("provide a font or --build")
    font = TTFont(args.font)
    if args.compare:
        shard = tuple(map(int, args.shard.split("/")))
        if len(shard) != 2 or not 0 <= shard[0] < shard[1]:
            parser.error("shard must satisfy 0 <= INDEX < COUNT")
        sys.exit(compare(args.compare, font, args.font, shard))
    if args.locations:
        print(json.dumps(locations(font), indent=2))
        return
    location = {tag: float(value) for tag, value in
                (arg.split("=", 1) for arg in args.location)}
    sys.stdout.write("\n".join(outline_lines(font, location)) + "\n")


if __name__ == "__main__":
    main()
