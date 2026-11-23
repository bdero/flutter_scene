@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:scene_text/src/font/glyf.dart';
import 'package:scene_text/src/font/gvar.dart';
import 'package:scene_text/src/font/variations.dart';
import 'package:test/test.dart';

const _prefix = 'test/fonts/scene_text_variations';
final _font = File('$_prefix.ttf').readAsBytesSync();

void main() {
  _testAxisEdgeCases();
  _testStoresAndMaps();
  _testGlyphVariations();
  test('reads axes and named instance coordinates', () {
    final face = FontFace.parse(_font);
    expect(face.axes.length, 2);
    final weight = face.axes[0];
    expect(weight.tag, 'wght');
    expect(weight.minValue, 100);
    expect(weight.defaultValue, 400);
    expect(weight.maxValue, 900);
    expect(weight.flags, 0);
    expect(weight.nameId, greaterThanOrEqualTo(256));
    expect(face.axes[1].tag, 'wdth');
    expect(face.axes[1].flags, 1);
    expect(face.namedInstances.length, 2);
    final named = face.namedInstances[1];
    expect(named.nameId, greaterThanOrEqualTo(256));
    expect(named.flags, 0);
    expect(named.coordinates, {'wght': 650.0, 'wdth': 112.5});
    expect(named.postScriptNameId, isNotNull);
  });

  test('normalizes, applies avar and clamps coordinates', () {
    final face = FontFace.parse(_font);
    expect(face.normalizedCoordinates, [0, 0]);
    expect(face.instance({'wght': 650}).normalizedCoordinates, [0.75, 0]);
    expect(face.instance({'wdth': 87.5}).normalizedCoordinates, [0, -0.25]);
    expect(face.instance({'wght': 100}).normalizedCoordinates, [-1, 0]);
    expect(face.instance({'wght': 900}).normalizedCoordinates, [1, 0]);
    expect(face.instance({'wght': 10000, 'wdth': -100}).normalizedCoordinates, [
      1,
      -1,
    ]);
    expect(face.instance({'xxxx': 99}).normalizedCoordinates, [0, 0]);
    expect(
      face.instance({'wght': 900}).instance({
        'wdth': 125,
      }).normalizedCoordinates,
      [0, 1],
    );
    for (final value in face.instance({
      'wght': 573.123,
    }).normalizedCoordinates) {
      expect(value * 16384, (value * 16384).roundToDouble());
    }
  });

  test('keeps each instance outline cache separate', () {
    final face = FontFace.parse(_font);
    final original = face.outline(2);
    final bold = face.instance({'wght': 900});
    final light = face.instance({'wght': 100});
    expect(identical(original, face.outline(2)), isTrue);
    expect(identical(bold.outline(2), bold.outline(2)), isTrue);
    expect(identical(original, bold.outline(2)), isFalse);
    expect(bold.outline(2).points, isNot(original.points));
    expect(light.outline(2).points, isNot(bold.outline(2).points));
    expect(face.outline(2).points, original.points);
    expect(face.advanceOf(2), 600);
  });

  test('static instances preserve outlines, advances and metrics', () {
    final face = FontFace.parse(
      File('test/fonts/scene_text_test.ttf').readAsBytesSync(),
    );
    final instance = face.instance({});
    expect(instance.axes, isEmpty);
    expect(instance.namedInstances, isEmpty);
    expect(instance.normalizedCoordinates, isEmpty);
    for (var glyph = 0; glyph < face.glyphCount; glyph++) {
      expect(instance.outline(glyph).points, face.outline(glyph).points);
      expect(instance.outline(glyph).verbs, face.outline(glyph).verbs);
      expect(instance.advanceOf(glyph), face.advanceOf(glyph));
    }
    expect(_metrics(instance.metrics), _metrics(face.metrics));
  });

  test('coordinate copies cannot change an instance and defaults reset it', () {
    final face = FontFace.parse(_font);
    final instance = face.instance({'wght': 900, 'wdth': 125});
    final before = _glyphLine(instance, 2);
    final metrics = _metrics(instance.metrics);
    instance.normalizedCoordinates.fillRange(0, 2, -1);
    instance.interpolationCoordinates.fillRange(0, 2, -1);
    expect(instance.normalizedCoordinates, [1, 1]);
    expect(_glyphLine(instance, 2), before);
    expect(_metrics(instance.metrics), metrics);
    final reset = instance.instance({});
    for (var glyph = 0; glyph < face.glyphCount; glyph++) {
      expect(_glyphLine(reset, glyph), _glyphLine(face, glyph));
    }
    expect(_metrics(reset.metrics), _metrics(face.metrics));
    expect(
      identical(instance.tableBytes('gvar'), face.tableBytes('gvar')),
      true,
    );
    expect(
      identical(
        instance.horizontalVariationStore,
        face.horizontalVariationStore,
      ),
      true,
    );
  });

  for (final suffix in ['', '_map1', '_phantom']) {
    final data = File('$_prefix$suffix.ttf').readAsBytesSync();
    final cases =
        jsonDecode(File('$_prefix$suffix.json').readAsStringSync())
            as List<dynamic>;
    for (final value in cases) {
      final golden = value as Map<String, dynamic>;
      test('matches oracle $suffix at ${golden['name']}', () {
        final face = FontFace.parse(
          data,
        ).instance(_location(golden['location']));
        expect(face.normalizedCoordinates, golden['normalized']);
        final lines = golden['lines'] as List<dynamic>;
        expect(face.glyphCount, lines.length);
        for (var glyph = 0; glyph < face.glyphCount; glyph++) {
          expect(_glyphLine(face, glyph), lines[glyph], reason: 'glyph $glyph');
        }
        final metrics = golden['metrics'] as Map<String, dynamic>;
        for (final entry in _metrics(face.metrics).entries) {
          expect(
            entry.value,
            closeTo((metrics[entry.key] as num).toDouble(), 1e-9),
            reason: entry.key,
          );
        }
      });
    }
  }

  test('HVAR widths override phantom widths', () {
    final hvar = FontFace.parse(_font).instance({'wght': 900});
    final phantom = FontFace.parse(
      File('${_prefix}_phantom.ttf').readAsBytesSync(),
    ).instance({'wght': 900});
    expect(hvar.advanceOf(2), 720);
    expect(phantom.advanceOf(2), 690);
    expect(hvar.advanceOf(6), 40600);
    expect(phantom.advanceOf(6), 710);
  });

  test('throws only FontFormatException for 2000 corrupted variable fonts', () {
    final random = math.Random(157);
    var parsed = 0;
    for (var trial = 0; trial < 2000; trial++) {
      final bytes = Uint8List.fromList(_font);
      for (var edit = 0, count = 1 + random.nextInt(8); edit < count; edit++) {
        bytes[random.nextInt(bytes.length)] = random.nextInt(256);
      }
      final corrupted = random.nextInt(10) == 0
          ? Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length))
          : bytes;
      try {
        final face = FontFace.parse(corrupted);
        for (final location in <Map<String, double>>[
          {},
          {'wght': 900, 'wdth': 125},
          {'wght': 250, 'wdth': 87.5},
        ]) {
          final instance = face.instance(location);
          instance.normalizedCoordinates;
          _metrics(instance.metrics);
          for (var glyph = 0; glyph < instance.glyphCount; glyph++) {
            instance.outline(glyph);
            instance.advanceOf(glyph);
          }
        }
        parsed++;
      } on FontFormatException {
        // Corrupt tables and unsupported versions are expected.
      }
    }
    expect(parsed, greaterThan(0));
  });

  for (final path in [
    '/System/Library/Fonts/SFNS.ttf',
    '/System/Library/Fonts/NewYork.ttf',
    '/System/Library/Fonts/SFCompact.ttf',
    '/System/Library/Fonts/Supplemental/STIXTwoText.ttf',
    '/System/Library/Fonts/Supplemental/Skia.ttf',
  ]) {
    final file = File(path);
    test('instances every glyph of ${file.uri.pathSegments.last}', () {
      final face = FontFace.parse(file.readAsBytesSync());
      expect(face.axes, isNotEmpty);
      final instance = face.instance({
        for (final axis in face.axes) axis.tag: axis.maxValue,
      });
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        expect(instance.advanceOf(glyph).isFinite, isTrue);
        expect(instance.outline(glyph).points.every((v) => v.isFinite), isTrue);
      }
    }, skip: file.existsSync() ? false : 'System font absent');
  }
}

void _testAxisEdgeCases() {
  test('zero-axis fvar ignores instances and avar', () {
    final fvar = ByteData(16)
      ..setUint16(0, 1)
      ..setUint16(4, 0xffff)
      ..setUint16(12, 0xffff);
    final variations = VariationTables.parse(
      FontBytes(fvar),
      FontBytes(ByteData(1)),
    );
    expect(variations.axes, isEmpty);
    expect(variations.namedInstances, isEmpty);
    expect(variations.normalize({'wght': 900}), isEmpty);
  });

  test('zero-axis fonts ignore glyph and metric variation tables', () {
    final bytes = Uint8List.fromList(_font);
    FontFace.parse(bytes).tableBytes('fvar')!.setUint16(8, 0);
    final face = FontFace.parse(bytes);
    final instance = face.instance({'wght': 900, 'wdth': 125});
    expect(face.axes, isEmpty);
    expect(face.namedInstances, isEmpty);
    expect(face.horizontalVariationStore, isNull);
    expect(face.metricVariationStore, isNull);
    expect(instance.normalizedCoordinates, isEmpty);
    expect(instance.interpolationCoordinates, isEmpty);
    expect(instance.advanceOf(2), 600);
    expect(_metrics(instance.metrics), _metrics(face.metrics));
    for (var glyph = 0; glyph < face.glyphCount; glyph++) {
      expect(instance.outline(glyph).points, face.outline(glyph).points);
      expect(instance.outline(glyph).verbs, face.outline(glyph).verbs);
      expect(instance.advanceOf(glyph), face.advanceOf(glyph));
    }
  });

  test('normalization rounds 16.16 and F2DOT14 ties toward positive', () {
    final fvar = ByteData(36)
      ..setUint16(0, 1)
      ..setUint16(4, 16)
      ..setUint16(8, 1)
      ..setUint16(10, 20)
      ..setUint16(14, 8)
      ..setUint32(16, tagOf('wght'))
      ..setInt32(20, -65536)
      ..setInt32(28, 65536);
    final variations = VariationTables.parse(FontBytes(fvar), null);
    final cases = <double, double>{
      1 / 32768: 1 / 16384,
      -1 / 32768: 0,
      3 / 32768: 2 / 16384,
      -3 / 32768: -1 / 16384,
      1.49 / 65536: 0,
      1.5 / 65536: 1 / 16384,
      -2.51 / 65536: -1 / 16384,
      -2.5 / 65536: 0,
    };
    for (final entry in cases.entries) {
      expect(variations.normalize({'wght': entry.key}), [
        entry.value,
      ], reason: '${entry.key}');
    }
    expect(variations.normalizeForInterpolation({'wght': 1 / 32768}), [
      1 / 32768,
    ]);
  });
}

void _testGlyphVariations() {
  test('implicit gvar regions stop at their peak', () {
    final data = ByteData(42)
      ..setUint16(0, 1)
      ..setUint16(4, 1)
      ..setUint32(8, 24)
      ..setUint16(12, 1)
      ..setUint32(16, 24)
      ..setUint16(22, 9)
      ..setUint16(24, 1)
      ..setUint16(26, 10)
      ..setUint16(28, 7)
      ..setUint16(30, 0x8000)
      ..setInt16(32, 8192)
      ..setUint8(34, 4)
      ..setInt8(35, 10)
      ..setUint8(40, 0x84);
    final gvar = GvarTable(FontBytes(data), axisCount: 1, glyphCount: 1);
    for (final (coordinate, expected) in [
      (-0.5, 100.0),
      (0.0, 100.0),
      (0.25, 105.0),
      (0.5, 110.0),
      (0.75, 100.0),
    ]) {
      final points = gvar.apply(0, [100], [200], [
        0,
      ], Float64List.fromList([coordinate]));
      expect(points.x.first, expected);
      expect(points.y.first, 200);
    }
  });

  test('bounds repeated empty composite expansion', () {
    const levels = 16, recordSize = 28;
    final data = ByteData(levels * recordSize);
    final loca = ByteData((levels + 2) * 4);
    for (var glyph = 0; glyph < levels; glyph++) {
      final start = glyph * recordSize;
      loca.setUint32(glyph * 4, start);
      data.setInt16(start, -1);
      for (var component = 0; component < 3; component++) {
        final offset = start + 10 + component * 6;
        data.setUint16(offset, component == 2 ? 2 : 0x22);
        data.setUint16(offset + 2, glyph + 1);
      }
    }
    loca.setUint32(levels * 4, data.lengthInBytes);
    loca.setUint32((levels + 1) * 4, data.lengthInBytes);
    final table = GlyfTable(
      FontBytes(data),
      FontBytes(loca),
      longOffsets: true,
      numGlyphs: levels + 1,
    );
    expect(() => table.points(0), throwsA(isA<FontFormatException>()));
  });
}

Map<String, double> _location(dynamic value) => (value as Map<String, dynamic>)
    .map((key, value) => MapEntry(key, (value as num).toDouble()));

String _number(double value) {
  final scaled = value * 1000;
  final lower = scaled.floor();
  final integer = scaled - lower == 0.5
      ? (lower.isEven ? lower : lower + 1)
      : scaled.round();
  final rounded = integer / 1000;
  return rounded == rounded.roundToDouble()
      ? rounded.toInt().toString()
      : rounded.toString();
}

String _glyphLine(FontFace face, int glyph) {
  final sink = _InstanceSink();
  face.outline(glyph).replay(sink);
  return [
    '$glyph',
    ...sink.parts,
    'A',
    _number(face.advanceOf(glyph)),
  ].join(' ');
}

Map<String, double> _metrics(FontMetrics metrics) => {
  'ascender': metrics.ascender,
  'descender': metrics.descender,
  'lineGap': metrics.lineGap,
  'capHeight': metrics.capHeight,
  'xHeight': metrics.xHeight,
  'underlinePosition': metrics.underlinePosition,
  'underlineThickness': metrics.underlineThickness,
  'strikeoutPosition': metrics.strikeoutPosition,
  'strikeoutThickness': metrics.strikeoutThickness,
};

final class _InstanceSink implements PathSink {
  final List<String> parts = [];

  @override
  void moveTo(double x, double y) => parts.add('M ${_number(x)} ${_number(y)}');

  @override
  void lineTo(double x, double y) => parts.add('L ${_number(x)} ${_number(y)}');

  @override
  void quadTo(double cx, double cy, double x, double y) =>
      parts.add('Q ${_number(cx)} ${_number(cy)} ${_number(x)} ${_number(y)}');

  @override
  void cubicTo(
    double a,
    double b,
    double c,
    double d,
    double x,
    double y,
  ) => parts.add(
    'C ${_number(a)} ${_number(b)} ${_number(c)} ${_number(d)} ${_number(x)} ${_number(y)}',
  );

  @override
  void close() => parts.add('Z');
}

void _testStoresAndMaps() {
  FontBytes bytes(ByteData data) => FontBytes(data);
  ByteData storeData() {
    final d = ByteData(78);
    d.setUint16(0, 1);
    d.setUint32(2, 16);
    d.setUint16(6, 2);
    d.setUint32(12, 56);
    d.setUint16(16, 2);
    d.setUint16(18, 3);
    const regions = [
      0.0,
      1.0,
      1.0,
      -1.0,
      -1.0,
      0.0,
      -1.0,
      -0.5,
      0.0,
      0.0,
      0.5,
      1.0,
      0.0,
      0.0,
      0.0,
      0.0,
      0.0,
      0.0,
    ];
    for (var i = 0; i < regions.length; i++) {
      d.setInt16(20 + i * 2, (regions[i] * 16384).round());
    }
    d.setUint16(56, 1);
    d.setUint16(58, 0x8002);
    d.setUint16(60, 3);
    d.setUint16(64, 1);
    d.setUint16(66, 2);
    d.setInt32(68, 70000);
    d.setInt32(72, -30000);
    d.setInt16(76, 100);
    return d;
  }

  test('item store combines signed long deltas and two-axis regions', () {
    final store = ItemVariationStore.parse(bytes(storeData()), 0, axisCount: 2);
    expect(store.scalars([0.5, -0.5]), [0.25, 0, 1]);
    expect(store.scalars([-0.25, 0.25]), [0, 0.25, 1]);
    expect(store.delta(1, 0, [0.5, -0.5]), 17600);
    expect(store.delta(1, 0, [-0.25, 0.25]), -7400);
    expect(store.delta(1, 0, [0, 0]), 100);
    expect(store.delta(0, 65535, [0, 0]), 0);
    expect(store.delta(0xffff, 0xffff, [0, 0]), 0);
    expect(
      () => store.delta(2, 0, [0, 0]),
      throwsA(isA<FontFormatException>()),
    );
    expect(
      () => store.delta(1, 1, [0, 0]),
      throwsA(isA<FontFormatException>()),
    );
    expect(() => store.scalars([0]), throwsA(isA<FontFormatException>()));
  });

  test('item store bounds counts, indices and truncated long deltas', () {
    for (final offset in [6, 16, 18, 56, 58, 60, 64]) {
      final d = storeData()..setUint16(offset, 0xffff);
      expect(
        () => ItemVariationStore.parse(bytes(d), 0, axisCount: 2),
        throwsA(isA<FontFormatException>()),
        reason: 'offset $offset',
      );
    }
    final d = storeData();
    for (var length = 0; length < d.lengthInBytes; length++) {
      expect(
        () => ItemVariationStore.parse(
          FontBytes(ByteData.sublistView(d, 0, length)),
          0,
          axisCount: 2,
        ),
        throwsA(isA<FontFormatException>()),
        reason: 'length $length',
      );
    }
  });

  test('delta index maps decode both formats and repeat the final entry', () {
    final small = ByteData(10)
      ..setUint8(1, 0x21)
      ..setUint16(2, 2)
      ..setUint8(4, 3)
      ..setUint16(5, 0xffff)
      ..setUint8(7, 2)
      ..setUint16(8, 0xaaaa);
    final a = DeltaSetIndexMap.parse(bytes(small), 0);
    expect(a.index(0), (outer: 65535, inner: 3));
    expect(a.index(1), (outer: 43690, inner: 2));
    expect(a.index(60000), a.index(1));
    final large = ByteData(14)
      ..setUint8(0, 1)
      ..setUint8(1, 0x3f)
      ..setUint32(2, 2)
      ..setUint32(6, 0x8123fedc)
      ..setUint32(10, 0xffffffff);
    final b = DeltaSetIndexMap.parse(bytes(large), 0);
    expect(b.index(0), (outer: 0x8123, inner: 0xfedc));
    expect(b.index(99), (outer: 0xffff, inner: 0xffff));
    large.setUint32(2, 0xffffffff);
    expect(
      () => DeltaSetIndexMap.parse(bytes(large), 0),
      throwsA(isA<FontFormatException>()),
    );
  });

  test('CFF2 blends follow the instance', () {
    // TODO(text-cff2-fixture): build a synthetic CFF2 variable font with
    // the oracle's goldens, so this runs without system fonts.
    const path = '/System/Library/Fonts/ZitherIndia.otf';
    if (!File(path).existsSync()) {
      markTestSkipped('$path is absent');
      return;
    }
    final face = FontFace.parse(File(path).readAsBytesSync());
    final glyph = face.glyphOf(0x41);
    final bold = face.instance({'wght': 700});
    expect(face.instance({}).outline(glyph).points, face.outline(glyph).points);
    expect(bold.outline(glyph).points, isNot(face.outline(glyph).points));
    expect(bold.advanceOf(glyph), isNot(face.advanceOf(glyph)));
  });
}
