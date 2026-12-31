import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';

/// The bytes of [text] as a file would hold them.
Uint8List textBytes(String text) => utf8.encode(text);

/// Expects [actual] to match [expected] entry by entry within [epsilon].
void expectClose(
  List<num> actual,
  List<num> expected, {
  double epsilon = 1e-6,
  String? reason,
}) {
  expect(actual.length, expected.length, reason: reason);
  for (var i = 0; i < expected.length; i++) {
    expect(
      actual[i],
      closeTo(expected[i], epsilon),
      reason: '${reason ?? 'entry'} $i',
    );
  }
}

/// A matcher for a [FormatException] whose message contains every one of
/// [parts].
Matcher throwsFormat(List<String> parts) => throwsA(
  isA<FormatException>().having(
    (e) => e.message,
    'message',
    allOf([for (final part in parts) contains(part)]),
  ),
);

/// The corners of a unit cube centered on the origin.
const List<double> cubeCorners = [
  -0.5, -0.5, -0.5, //
  0.5, -0.5, -0.5,
  0.5, 0.5, -0.5,
  -0.5, 0.5, -0.5,
  -0.5, -0.5, 0.5,
  0.5, -0.5, 0.5,
  0.5, 0.5, 0.5,
  -0.5, 0.5, 0.5,
];

/// The cube's faces as quads, counter-clockwise seen from outside.
const List<List<int>> cubeQuads = [
  [4, 5, 6, 7],
  [1, 0, 3, 2],
  [5, 1, 2, 6],
  [0, 4, 7, 3],
  [7, 6, 2, 3],
  [0, 1, 5, 4],
];

/// The cube's faces fan triangulated.
Uint32List cubeTriangleIndices() {
  final indices = <int>[];
  for (final quad in cubeQuads) {
    indices.addAll([quad[0], quad[1], quad[2], quad[0], quad[2], quad[3]]);
  }
  return Uint32List.fromList(indices);
}

/// The smallest and largest value of each of the three position components.
({List<double> min, List<double> max}) bounds(Float32List positions) {
  final min = [double.infinity, double.infinity, double.infinity];
  final max = [
    double.negativeInfinity,
    double.negativeInfinity,
    double.negativeInfinity,
  ];
  for (var i = 0; i < positions.length; i++) {
    final value = positions[i];
    if (value < min[i % 3]) min[i % 3] = value;
    if (value > max[i % 3]) max[i % 3] = value;
  }
  return (min: min, max: max);
}
