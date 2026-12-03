// Compares the color glyph shader's CPU mirror (lib/src/text/
// color_coverage.dart) with HarfBuzz's rasterizer, glyph by glyph, for
// every COLR glyph of the given fonts. Writes the worst glyphs side by side
// (reference, mirror, difference times 4) as PNGs.
//
//   clang -O2 -o /tmp/color_raster_oracle tool/color_raster_oracle.c \
//     -I/opt/homebrew/include/harfbuzz -L/opt/homebrew/lib \
//     -lharfbuzz -lharfbuzz-raster
//   dart run tool/check_color_glyphs.dart --oracle /tmp/color_raster_oracle \
//     [--ppem 32,96] [--every n] [--out dir] <font>...
//
// Only the fonts' color glyphs are rendered, every nth of them with --every.
// Glyphs whose paint the program cannot express (drawn as their outline
// instead) are counted and listed.
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_world_3d/src/text/color_coverage.dart';
import 'package:scene_world_3d/src/text/color_glyphs.dart';
import 'package:scene_text/scene_text.dart';

const _foreground = Rgba(0x10 / 255, 0x20 / 255, 0x30 / 255, 1);

void main(List<String> arguments) {
  final args = [...arguments];
  String take(String flag, String fallback) {
    final i = args.indexOf(flag);
    if (i < 0) return fallback;
    final value = args[i + 1];
    args.removeRange(i, i + 2);
    return value;
  }

  final oracle = take('--oracle', 'color_raster_oracle');
  final sizes = take('--ppem', '32,96').split(',').map(double.parse).toList();
  final every = int.parse(take('--every', '1'));
  final out = Directory(
    take('--out', '${Directory.systemTemp.path}/color_glyphs'),
  )..createSync(recursive: true);
  var glyphs = 0, worstMax = 0, over16 = 0, pixels = 0, empty = 0;
  final fallbacks = <String>[];
  var sumMean = 0.0;
  final worst = <(int, String)>[];
  for (final path in args) {
    final face = FontFace.parse(File(path).readAsBytesSync());
    final colorGlyphs = [
      for (var g = 0; g < face.glyphCount; g++)
        if (face.isColorGlyph(g)) g,
    ];
    final checked = <int>[];
    for (var i = 0; i < colorGlyphs.length; i += every) {
      final glyph = colorGlyphs[i];
      final program = encodeColorGlyph(face, glyph);
      if (program == null) {
        fallbacks.add('${path.split('/').last} $glyph');
      } else if (program.isEmpty) {
        empty++;
      } else {
        checked.add(glyph);
      }
    }
    if (checked.isEmpty) continue;
    for (final ppem in sizes) {
      final result = Process.runSync(oracle, [
        path,
        '$ppem',
        '--foreground',
        '102030ff',
        '--glyphs',
        checked.join(','),
      ], stdoutEncoding: null);
      final bytes = result.stdout as List<int>;
      var at = 0;
      String line() {
        final end = bytes.indexOf(10, at);
        final s = String.fromCharCodes(bytes.sublist(at, end));
        at = end + 1;
        return s;
      }

      final box = line().split(' ');
      final left = int.parse(box[1]), bottom = int.parse(box[2]);
      final w = int.parse(box[3]), h = int.parse(box[4]);
      final s = ppem / face.unitsPerEm;
      while (at < bytes.length) {
        final glyph = int.parse(line().split(' ')[1]);
        final reference = Uint8List.fromList(bytes.sublist(at, at + w * h * 4));
        at += w * h * 4 + 1;
        final program = encodeColorGlyph(face, glyph)!;
        final mirror = Uint8List(w * h * 4);
        var maxDiff = 0, bad = 0;
        var total = 0;
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final fx = (x + 0.5 + left) / s, fy = (y + 0.5 + bottom) / s;
            final c = colorCoverage(
              program.texels,
              fx,
              fy,
              1 / s,
              1 / s,
              _foreground,
            );
            final o = (y * w + x) * 4;
            final values = [c.r, c.g, c.b, c.a];
            var pixelMax = 0;
            for (var k = 0; k < 4; k++) {
              final v = (values[k] * 255).round().clamp(0, 255);
              mirror[o + k] = v;
              final d = (v - reference[o + k]).abs();
              total += d;
              if (d > pixelMax) pixelMax = d;
            }
            if (pixelMax > maxDiff) maxDiff = pixelMax;
            if (pixelMax > 16) bad++;
          }
        }
        glyphs++;
        pixels += w * h;
        over16 += bad;
        final mean = total / (w * h * 4);
        sumMean += mean;
        if (maxDiff > worstMax) worstMax = maxDiff;
        final name = '${path.split('/').last}_${ppem.round()}_$glyph';
        worst.add((
          bad,
          '$name max $maxDiff mean ${mean.toStringAsFixed(3)} over16 $bad',
        ));
        if (bad > 0) {
          _writeComparison('${out.path}/$name.png', reference, mirror, w, h);
        }
      }
    }
  }
  worst.sort((a, b) => b.$1.compareTo(a.$1));
  for (final (_, text) in worst.take(15)) {
    stdout.writeln(text);
  }
  stdout.writeln(
    'glyphs $glyphs, worst max $worstMax, mean ${(sumMean / glyphs).toStringAsFixed(3)}, '
    'pixels over 16 levels $over16 of $pixels; comparisons in ${out.path}',
  );
  stdout.writeln(
    'empty paints $empty, fallbacks to outline ${fallbacks.length}'
    '${fallbacks.isEmpty ? '' : ': ${fallbacks.take(20).join(', ')}'}',
  );
}

// Reference, mirror and their difference times 4, side by side, top row
// first, over white.
void _writeComparison(String path, Uint8List a, Uint8List b, int w, int h) {
  final width = w * 3 + 2;
  final rows = <int>[];
  for (var y = h - 1; y >= 0; y--) {
    rows.add(0);
    for (var panel = 0; panel < 3; panel++) {
      for (var x = 0; x < w; x++) {
        final o = (y * w + x) * 4;
        for (var k = 0; k < 3; k++) {
          final v = switch (panel) {
            0 => 255 - a[o + 3] + a[o + k],
            1 => 255 - b[o + 3] + b[o + k],
            _ => 255 - ((a[o + k] - b[o + k]).abs() * 4).clamp(0, 255),
          };
          rows.add(v.clamp(0, 255));
        }
      }
      if (panel < 2) rows.addAll([0, 0, 0]);
    }
  }
  File(path).writeAsBytesSync(_png(width, h, rows));
}

List<int> _png(int width, int height, List<int> scanlines) {
  List<int> chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    return [..._u32(data.length), ...body, ..._u32(_crc(body))];
  }

  return [
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    ...chunk('IHDR', [..._u32(width), ..._u32(height), 8, 2, 0, 0, 0]),
    ...chunk('IDAT', zlib.encode(scanlines)),
    ...chunk('IEND', []),
  ];
}

List<int> _u32(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];

int _crc(List<int> bytes) {
  var c = 0xffffffff;
  for (final b in bytes) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xffffffff;
}
