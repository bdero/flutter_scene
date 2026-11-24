"""Build deterministic color fixtures and paint traces with fontTools.

Run with the fontTools 4.68 environment supplied for this workspace.
The oracle must already exist at .delegate/paint_oracle.
"""
from pathlib import Path
import argparse
import base64
import json
import struct
import subprocess
import zlib

from fontTools.colorLib.builder import buildCOLR, buildCPAL, ColorPaletteType
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import newTable
from fontTools.ttLib.tables.DefaultTable import DefaultTable
from fontTools.ttLib.tables.sbixGlyph import Glyph
from fontTools.ttLib.tables.sbixStrike import Strike
from fontTools.varLib.builder import (
    buildDeltaSetIndexMap, buildVarData, buildVarRegionList, buildVarStore,
)

ROOT = Path(__file__).resolve().parents[3]
OUT = Path(__file__).resolve().parents[1] / 'test' / 'fonts'
PALETTES = [
    [(1, 0.125, 0.25, 1), (0.125, 0.75, 1, 0.5), (0.25, 1, 0.125, 0.75)],
    [(0, 0.25, 1, 0.75), (1, 0.5, 0, 1), (0.75, 0.125, 1, 0.5)],
]


def font(order, family):
    fb = FontBuilder(1000, isTTF=True)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({0xE000 + i: name for i, name in enumerate(order[1:])})
    glyphs = {}
    for name in order:
        pen = TTGlyphPen(None)
        pen.moveTo((20, -30))
        pen.lineTo((420, -30))
        pen.lineTo((420, 670))
        pen.lineTo((20, 670))
        pen.closePath()
        glyphs[name] = pen.glyph()
    fb.setupGlyf(glyphs)
    fb.setupHorizontalMetrics({name: (600, 20) for name in order})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({'familyName': family, 'styleName': 'Regular'})
    fb.setupOS2(sTypoAscender=800, sTypoDescender=-200, usWinAscent=800,
                usWinDescent=200, sxHeight=500, sCapHeight=700)
    fb.setupPost()
    fb.font['head'].created = fb.font['head'].modified = 3406620150
    fb.font.recalcTimestamp = False
    return fb


def solid(index=0, alpha=0.75):
    return dict(Format=2, PaletteIndex=index, Alpha=alpha)


def clipped(paint):
    return dict(Format=10, Glyph='outline', Paint=paint)


def colrv1():
    names = [f'paint{i:02}' for i in range(1, 33)]
    composite_names = [f'composite{i:02}' for i in range(28)]
    order = ['.notdef', 'outline'] + names + composite_names + [
        'cycleSelf', 'cycleA', 'cycleB', 'unclipped', 'invalidPalette',
        'foreground', 'varClip', 'nestedLayers',
    ]
    fb = font(order, 'Scene Color Paint')
    fb.setupFvar([('wght', 100, 400, 900, 'Weight'),
                  ('wdth', 75, 100, 125, 'Width')], [
        dict(location={'wght': 100, 'wdth': 100}, stylename='Light'),
        dict(location={'wght': 650, 'wdth': 100}, stylename='Medium'),
        dict(location={'wght': 900, 'wdth': 100}, stylename='Heavy'),
        dict(location={'wght': 713, 'wdth': 89}, stylename='Mixed'),
    ])
    deltas = []

    def var(values):
        first = len(deltas)
        deltas.extend(values)
        return first

    def line(extend, variable=False):
        stops = []
        # Deliberately unsorted, with repeated offsets and foreground.
        for offset, palette, alpha in [(0.75, 1, 0.5), (0, 0, 1),
                                       (0.75, 0xFFFF, 0.625), (1, 2, 0.75)]:
            stop = dict(StopOffset=offset, PaletteIndex=palette, Alpha=alpha)
            if variable:
                stop['VarIndexBase'] = var([512, -1024])
            stops.append(stop)
        return dict(Extend=extend, ColorStop=stops)

    paints = {
        1: dict(Format=1, Layers=[clipped(solid()), clipped(solid(1, 0.5))]),
        2: solid(),
        3: dict(Format=3, PaletteIndex=1, Alpha=0.625,
                VarIndexBase=var([2048])),
        10: clipped(solid(2, 0.5)),
        11: dict(Format=11, Glyph='paint10'),
    }
    for fmt in (4, 5):
        paints[fmt] = dict(Format=fmt, ColorLine=line(1, fmt == 5),
                          x0=20, y0=30, x1=420, y1=70, x2=10, y2=650)
        if fmt == 5:
            paints[fmt]['VarIndexBase'] = var([30, -20, 50, 15, -10, 40])
    for fmt in (6, 7):
        paints[fmt] = dict(Format=fmt, ColorLine=line(2, fmt == 7),
                          x0=50, y0=70, r0=30, x1=270, y1=350, r1=200)
        if fmt == 7:
            paints[fmt]['VarIndexBase'] = var([20, 40, 10, -30, 30, 50])
    for fmt in (8, 9):
        paints[fmt] = dict(Format=fmt, ColorLine=line(0, fmt == 9),
                          centerX=200, centerY=300, startAngle=-90, endAngle=225)
        if fmt == 9:
            paints[fmt]['VarIndexBase'] = var([40, -30, 1024, -2048])
    for fmt in (12, 13):
        transform = dict(xx=0.875, yx=0.125, xy=-0.25, yy=1.125, dx=30, dy=-20)
        if fmt == 13:
            transform['VarIndexBase'] = var([4096, 2048, -4096, 8192,
                                            10 * 65536, -15 * 65536])
        paints[fmt] = dict(Format=fmt, Paint=clipped(solid()), Transform=transform)
    specs = {
        14: (dict(dx=45, dy=-30), [20, 25]),
        16: (dict(scaleX=0.75, scaleY=1.125), [2048, -1024]),
        18: (dict(scaleX=1.25, scaleY=0.625, centerX=220, centerY=300),
             [-2048, 4096, 30, -50]),
        20: (dict(scale=0.875), [2048]),
        22: (dict(scale=1.125, centerX=220, centerY=300), [-2048, 30, -50]),
        24: (dict(angle=30), [2048]),
        26: (dict(angle=-45, centerX=220, centerY=300), [1024, -30, 50]),
        28: (dict(xSkewAngle=15, ySkewAngle=-25), [1024, -1024]),
        30: (dict(xSkewAngle=-30, ySkewAngle=10, centerX=220, centerY=300),
             [1024, -1024, 30, -50]),
    }
    for fmt, (fields, values) in specs.items():
        for variant in (fmt, fmt + 1):
            paints[variant] = dict(Format=variant, Paint=clipped(solid(1)), **fields)
            if variant % 2:
                paints[variant]['VarIndexBase'] = var(values)
    paints[32] = dict(Format=32, SourcePaint=clipped(solid(0)),
                      CompositeMode=3, BackdropPaint=clipped(solid(1)))
    color = {f'paint{fmt:02}': paint for fmt, paint in paints.items()}
    for mode in range(28):
        color[f'composite{mode:02}'] = dict(
            Format=32, SourcePaint=clipped(solid(0, 0.5)), CompositeMode=mode,
            BackdropPaint=clipped(solid(2, 0.75)))
    color.update({
        'cycleSelf': dict(Format=11, Glyph='cycleSelf'),
        'cycleA': dict(Format=11, Glyph='cycleB'),
        'cycleB': dict(Format=11, Glyph='cycleA'),
        'unclipped': clipped(solid(1, 0.5)),
        'invalidPalette': clipped(solid(10)),
        'foreground': clipped(solid(0xFFFF, 0.375)),
        'varClip': clipped(solid()),
        'nestedLayers': dict(Format=1, Layers=[
            dict(Format=11, Glyph='paint01'), dict(Format=11, Glyph='paint10')]),
    })
    clips = {name: (-40, -60, 480, 720) for name in color if name != 'unclipped'}
    clips['varClip'] = (-40, -60, 480, 720, var([-10, -20, 30, 40]))
    regions = buildVarRegionList([
        {'wght': (-1, -1, 0)},
        {'wght': (0, 1, 1)},
        {'wght': (0, 0.75, 1), 'wdth': (-1, -0.5, 0)},
        {'wght': (0.25, 0.5, 1), 'wdth': (-1, -0.75, 0)},
    ], ['wght', 'wdth'])
    items = [[-value, value, value * 7 // 5, -value * 3 // 7]
             for value in reversed(deltas)]
    store = buildVarStore(regions, [buildVarData([0, 1, 2, 3], items, optimize=True)])
    index_map = buildDeltaSetIndexMap(list(reversed(range(len(deltas)))))
    fb.font['COLR'] = buildCOLR(color, version=1,
                                glyphMap=fb.font.getReverseGlyphMap(),
                                varStore=store, varIndexMap=index_map, clipBoxes=clips)
    fb.font['CPAL'] = buildCPAL(PALETTES,
                                paletteTypes=[ColorPaletteType.USABLE_WITH_LIGHT_BACKGROUND,
                                              ColorPaletteType.USABLE_WITH_DARK_BACKGROUND],
                                paletteLabels=['Day', 'Night'],
                                paletteEntryLabels=['First', 'Second', 'Third'],
                                nameTable=fb.font['name'])
    return fb


def colrv0():
    fb = font(['.notdef', 'outline', 'layers', 'foreground', 'invalidPalette'],
              'Scene Color Layers')
    fb.font['COLR'] = buildCOLR({
        'layers': [('outline', 0), ('outline', 1), ('outline', 2)],
        'foreground': [('outline', 0xFFFF)],
        'invalidPalette': [('outline', 50)],
    }, version=0, glyphMap=fb.font.getReverseGlyphMap())
    fb.font['CPAL'] = buildCPAL(PALETTES)
    return fb


def png(width, height, color):
    def chunk(tag, data):
        return struct.pack('>I', len(data)) + tag + data + struct.pack(
            '>I', zlib.crc32(tag + data))
    raw = b''.join(b'\0' + bytes(color) * width for _ in range(height))
    return b'\x89PNG\r\n\x1a\n' + chunk(
        b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)) + chunk(
        b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b'')


def sbix():
    fb = font(['.notdef', 'png', 'duplicate', 'unsupported', 'outline'],
              'Scene Color Sbix')
    table = newTable('sbix')
    table.version = 1
    table.flags = 1
    table.strikes = {}
    for ppem in (16, 20, 64, 109):
        strike = Strike(ppem=ppem, resolution=72)
        strike.glyphs['png'] = Glyph(
            glyphName='png', originOffsetX=-2, originOffsetY=3,
            graphicType='png ', imageData=png(2 + ppem % 3, 3, (40, ppem, 90, 255)))
        strike.glyphs['duplicate'] = Glyph(
            glyphName='duplicate', referenceGlyphName='png', graphicType='dupe')
        strike.glyphs['unsupported'] = Glyph(
            glyphName='unsupported', graphicType='jpg ', imageData=b'not a JPEG')
        table.strikes[ppem] = strike
    fb.font['sbix'] = table
    return fb


def raw_table(font, tag, data):
    table = DefaultTable(tag)
    table.data = data
    font[tag] = table


def cbdt():
    order = ['.notdef', 'index1image17', 'index2image19', 'index3image18',
             'index4image17', 'index5image19', 'index1image19', 'outline']
    fb = font(order, 'Scene Color Cbdt')
    data = bytearray(struct.pack('>I', 0x00030000))
    strikes = []
    arrays = []
    ppems = (16, 20, 64, 109)
    array_offset = 8 + 48 * len(ppems)
    for ppem in ppems:
        records, subtables = [], bytearray()
        count = 6
        for gid, (index_format, image_format) in enumerate(
                [(1, 17), (2, 19), (3, 18), (4, 17), (5, 19), (1, 19)], 1):
            width, height = 2 + gid % 3, 3
            image = png(width, height, (20 * gid, ppem, 80, 255))
            metrics = struct.pack('>BBbbBbbB', height, width, -2, 4, 5, -1, 2, 6)
            image_data = (metrics[:5] if image_format == 17 else
                          metrics if image_format == 18 else b'')
            image_data += struct.pack('>I', len(image)) + image
            sub = struct.pack('>HHI', index_format, image_format, len(data))
            data.extend(image_data)
            if index_format == 1:
                sub += struct.pack('>II', 0, len(image_data))
            elif index_format == 2:
                sub += struct.pack('>I', len(image_data)) + metrics
            elif index_format == 3:
                sub += struct.pack('>HH', 0, len(image_data))
            elif index_format == 4:
                sub += struct.pack('>IHHHH', 1, gid, 0, gid + 1, len(image_data))
            else:
                sub += struct.pack('>I', len(image_data)) + metrics
                sub += struct.pack('>IH', 1, gid) + b'\0\0'
            records.append(struct.pack('>HHI', gid, gid, count * 8 + len(subtables)))
            subtables.extend(sub)
        array = b''.join(records) + subtables
        line_metrics = struct.pack('>bbBbbbbbbbbb', 4, -2, 5, 1, 0, 0, 0, 0, 4, -2, 0, 0)
        strike = struct.pack('>IIII', array_offset, len(array), count, 0)
        strike += line_metrics * 2 + struct.pack('>HHBBBB', 1, 6, ppem, ppem, 32, 1)
        strikes.append(strike)
        arrays.append(array)
        array_offset += len(array)
    raw_table(fb.font, 'CBLC', struct.pack('>II', 0x00030000, len(strikes)) +
              b''.join(strikes) + b''.join(arrays))
    raw_table(fb.font, 'CBDT', bytes(data))
    return fb


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--oracle', type=Path, default=ROOT / '.delegate' / 'paint_oracle')
    parser.add_argument('--fonts-only', action='store_true')
    args = parser.parse_args()
    fixtures = [('scene_text_color_colrv1', colrv1()),
                ('scene_text_color_colrv0', colrv0()),
                ('scene_text_color_sbix', sbix()),
                ('scene_text_color_cbdt', cbdt())]
    manifest = []
    for stem, fb in fixtures:
        path = OUT / f'{stem}.ttf'
        fb.save(path)
        if 'colrv1' in stem:
            runs = [(f'p{palette}_{label}', ['--palette', str(palette)] + options)
                    for palette in (0, 1)
                    for label, options in [
                        ('default', []), ('min', ['--variations', 'wght=100']),
                        ('max', ['--variations', 'wght=900']),
                        ('medium', ['--variations', 'wght=650']),
                        ('mixed', ['--variations', 'wght=713,wdth=89'])]]
        elif 'colrv0' in stem:
            runs = [(f'p{palette}', ['--palette', str(palette)]) for palette in (0, 1)]
        else:
            runs = [(f'ppem{ppem}', ['--ppem', str(ppem)])
                    for ppem in (0, 16, 20, 64, 109, 160)]
        print(f'{path.name} {path.stat().st_size} bytes {len(fb.font.getGlyphOrder())} glyphs')
        for label, options in runs:
            options += ['--foreground', '12345680']
            golden = OUT / f'{stem}_{label}.txt'
            manifest.append(dict(font=path.name, golden=golden.name, arguments=options))
            if not args.fonts_only:
                result = subprocess.run([str(args.oracle), str(path), *options],
                                        check=True, capture_output=True)
                golden.write_bytes(result.stdout)
                print(f'{golden.name} {len(result.stdout.splitlines())} lines')
    (OUT / 'scene_text_color_manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    if not args.fonts_only:
        write_dart_fixtures(manifest)


def write_dart_fixtures(manifest):
    destination = OUT.parent / 'support' / 'color_fixtures.dart'
    destination.parent.mkdir(parents=True, exist_ok=True)
    text = ["// Generated by tool/make_color_test_fonts.py.\n",
            "import 'dart:convert';\nimport 'dart:typed_data';\n\n",
            "/// An embedded color font and its reference paint stream.\n",
            "final class ColorPaintFixture {\n",
            "  /// Creates a reference case.\n",
            "  const ColorPaintFixture({required this.name, required this.font,\n",
            "    required this.golden, this.palette = 0, this.ppem = 0,\n",
            "    this.variations = const {}});\n",
            "  /// The case name.\n  final String name;\n",
            "  /// The font filename.\n  final String font;\n",
            "  /// The expected paint stream.\n  final String golden;\n",
            "  /// The selected palette.\n  final int palette;\n",
            "  /// The bitmap size request.\n  final int ppem;\n",
            "  /// Design coordinates.\n  final Map<String, double> variations;\n",
            "  /// The foreground in ARGB.\n  int get foreground => 0x80123456;\n",
            "  /// The font bytes.\n",
            "  Uint8List get bytes => base64Decode(colorFontBase64[font]!);\n",
            "}\n\n/// Embedded synthetic fonts keyed by filename.\n",
            "const colorFontBase64 = <String, String>{\n"]
    for filename in dict.fromkeys(item['font'] for item in manifest):
        encoded = base64.b64encode((OUT / filename).read_bytes()).decode('ascii')
        text.append(f"  '{filename}':\n")
        text.extend(f"    '{encoded[i:i+76]}'\n" for i in range(0, len(encoded), 76))
        text.append('  ,\n')
    text.append('};\n\n/// Reference runs for each supported color format.\n')
    text.append('const colorPaintFixtures = <ColorPaintFixture>[\n')
    for case in manifest:
        arguments = dict(zip(case['arguments'][::2], case['arguments'][1::2]))
        text.append('  ColorPaintFixture(\n')
        text.append(f"    name: '{Path(case['golden']).stem}',\n")
        text.append(f"    font: '{case['font']}',\n")
        text.append(f"    palette: {arguments.get('--palette', 0)},\n")
        text.append(f"    ppem: {arguments.get('--ppem', 0)},\n")
        if '--variations' in arguments:
            coordinates = [f"'{tag}': {float(value)}"
                           for tag, value in (item.split('=') for item in
                                              arguments['--variations'].split(','))]
            text.append("    variations: {" + ', '.join(coordinates) + "},\n")
        text.append("    golden: r'''\n" + (OUT / case['golden']).read_text() + "''',\n")
        text.append('  ),\n')
    text.append('];\n')
    destination.write_text(''.join(text))
    print(f'{destination.name} {destination.stat().st_size} bytes')


if __name__ == '__main__':
    main()
