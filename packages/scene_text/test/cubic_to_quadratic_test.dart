@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

const _stixPath = '/System/Library/Fonts/Supplemental/STIXGeneral.otf';

List<double> _numbers(Object? value) =>
    (value as List).map((v) => (v as num).toDouble()).toList();

List<double> _convert(List<double> curve, double tolerance) => cubicToQuadratic(
  curve[0],
  curve[1],
  curve[2],
  curve[3],
  curve[4],
  curve[5],
  curve[6],
  curve[7],
  tolerance,
);

void _compare(List<double> actual, List<double> expected, String label) {
  expect(actual.length, expected.length, reason: '$label point count');
  for (var i = 0; i < expected.length; i++) {
    expect(
      actual[i],
      closeTo(expected[i], 1e-9),
      reason: '$label coordinate $i',
    );
  }
}

String? _oraclePython() {
  for (final executable in [
    if (Platform.environment['SCENE_TEXT_PYTHON'] case final String value)
      value,
    'python3',
    '/usr/bin/python3',
  ]) {
    try {
      final result = Process.runSync(executable, [
        '-c',
        'import fontTools.cu2qu, fontTools.ttLib',
      ]);
      if (result.exitCode == 0) return executable;
    } on ProcessException {
      // Try the next interpreter.
    }
  }
  return null;
}

List<List<double>> _cubics(GlyphOutline outline) {
  final curves = <List<double>>[];
  var offset = 0;
  var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0;
  for (final verb in outline.verbs) {
    switch (verb) {
      case 0:
        x = startX = outline.points[offset++];
        y = startY = outline.points[offset++];
      case 1:
        x = outline.points[offset++];
        y = outline.points[offset++];
      case 2:
        offset += 2;
        x = outline.points[offset++];
        y = outline.points[offset++];
      case 3:
        curves.add([x, y, ...outline.points.sublist(offset, offset + 6)]);
        offset += 4;
        x = outline.points[offset++];
        y = outline.points[offset++];
      default:
        x = startX;
        y = startY;
    }
  }
  return curves;
}

void main() {
  test('matches the reference on random cubics at three tolerances', () {
    final golden =
        jsonDecode(
              File('test/fonts/cubic_to_quadratic.json').readAsStringSync(),
            )
            as Map<String, dynamic>;
    final cases = golden['cases'] as List;
    final counts = <double, int>{};
    for (var i = 0; i < cases.length; i++) {
      final entry = cases[i] as Map<String, dynamic>;
      final tolerance = (entry['tolerance'] as num).toDouble();
      counts.update(tolerance, (value) => value + 1, ifAbsent: () => 1);
      final curve = _numbers(entry['curve']);
      final expected = _numbers(entry['spline']);
      _compare(_convert(curve, tolerance), expected, 'case $i');
    }
    // tool/make_cff_test_fonts.py commits 60 cubics per tolerance; set
    // CUBIC_CASES to regenerate more for a fuller local check.
    expect(counts.keys, unorderedEquals([0.05, 0.5, 2.0]));
    expect(counts.values.toSet().single, greaterThanOrEqualTo(60));
  });

  test('handles exact quadratics and coincident points', () {
    for (final tolerance in [0.0, 0.05]) {
      expect(cubicToQuadratic(0, 0, 2, 2, 4, 2, 6, 0, tolerance), [
        0,
        0,
        3,
        3,
        6,
        0,
      ]);
      expect(cubicToQuadratic(5, -7, 5, -7, 5, -7, 5, -7, tolerance), [
        5,
        -7,
        5,
        -7,
        5,
        -7,
      ]);
    }
    expect(
      cubicToQuadratic(0, 0, 0, 0, 0, 0, 6, 3, 0.05).length,
      greaterThanOrEqualTo(6),
    );
  });

  test('rejects invalid inputs and unattainable tolerance', () {
    for (final tolerance in [0.0, -1.0, double.nan, double.infinity]) {
      expect(
        () => cubicToQuadratic(0, 0, 1, 2, 2, 1, 3, 3, tolerance),
        throwsA(isA<FontFormatException>()),
      );
    }
    for (final coordinate in [
      double.nan,
      double.infinity,
      double.negativeInfinity,
    ]) {
      expect(
        () => cubicToQuadratic(coordinate, 0, 1, 2, 2, 1, 3, 3, 1),
        throwsA(isA<FontFormatException>()),
      );
    }
    expect(
      () => cubicToQuadratic(0, 0, 100, 100, -100, 100, 0, 0, 1e-20),
      throwsA(isA<FontFormatException>()),
    );
  });

  test('expands implied points and preserves other outline segments', () {
    final builder = OutlineBuilder()
      ..moveTo(0, 0)
      ..lineTo(25, 25)
      ..quadTo(50, 0, 50, 50)
      ..cubicTo(100, 150, 150, 100, 200, 50)
      ..close()
      ..moveTo(0, 0)
      ..cubicTo(2, 2, 4, 2, 6, 0)
      ..close();
    final original = builder.build();
    final result = original.toQuadratic(1);
    expect(result.hasCubics, isFalse);
    expect(original.hasCubics, isTrue);
    expect(result.contourCount, 2);
    expect(result.verbs, [0, 1, 2, 2, 2, 2, 2, 4, 0, 2, 4]);
    _compare(result.points, [
      0,
      0,
      25,
      25,
      50,
      0,
      50,
      50,
      68.75,
      87.5,
      87.5,
      99.609375,
      106.25,
      111.71875,
      125,
      106.25,
      143.75,
      100.78125,
      162.5,
      84.765625,
      181.25,
      68.75,
      200,
      50,
      0,
      0,
      3,
      3,
      6,
      0,
    ], 'outline');
    expect(identical(result.toQuadratic(0.5), result), isTrue);
    expect(
      identical(GlyphOutline.empty.toQuadratic(1), GlyphOutline.empty),
      isTrue,
    );
  });

  final hasStix = File(_stixPath).existsSync();
  final python = hasStix ? _oraclePython() : null;
  test(
    'matches every STIXGeneral cubic at tolerance 0.5',
    () {
      final oracle = Process.runSync(python!, [
        'tool/make_cff_test_fonts.py',
        '--cu2qu-font',
        _stixPath,
      ]);
      expect(oracle.exitCode, 0, reason: '${oracle.stderr}');
      final golden =
          jsonDecode(oracle.stdout as String) as Map<String, dynamic>;
      final cases = golden['cases'] as List;
      final face = FontFace.parse(File(_stixPath).readAsBytesSync());
      expect(face.hasOutlines, isTrue);
      var index = 0;
      for (var glyph = 0; glyph < face.glyphCount; glyph++) {
        final curves = _cubics(face.outline(glyph));
        for (var segment = 0; segment < curves.length; segment++) {
          final entry = cases[index++] as Map<String, dynamic>;
          expect(entry['glyph'], glyph);
          expect(entry['segment'], segment);
          final label = 'glyph $glyph cubic $segment';
          _compare(curves[segment], _numbers(entry['curve']), '$label source');
          _compare(
            _convert(curves[segment], 0.5),
            _numbers(entry['spline']),
            label,
          );
        }
      }
      expect(index, cases.length);
      expect(index, greaterThan(0));
    },
    skip: !hasStix
        ? 'STIXGeneral.otf is absent'
        : python == null
        ? 'Python with fontTools is absent'
        : false,
  );
}
