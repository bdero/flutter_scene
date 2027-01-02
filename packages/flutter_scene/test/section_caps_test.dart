// The polygons that fill cut faces: each plane's square around the scene,
// cut by every other plane, wound to face the side that was cut away.

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/render/section_caps.dart';
import 'package:vector_math/vector_math.dart';

Float32List _rows(List<Plane> planes, [SectionBox? box]) {
  final rows = Float32List((planes.length + (box == null ? 0 : 6)) * 4);
  for (var i = 0; i < planes.length; i++) {
    rows[i * 4] = planes[i].normal.x;
    rows[i * 4 + 1] = planes[i].normal.y;
    rows[i * 4 + 2] = planes[i].normal.z;
    rows[i * 4 + 3] = planes[i].constant;
  }
  box?.writePlanes(rows, planes.length * 4);
  return rows;
}

List<Vector3> _cap(Float32List rows, int row, {double reach = 10}) {
  final positions = Float32List(16 * 3);
  final count = cutSectionCap(
    rows,
    rows.length ~/ 4,
    row,
    Vector3.zero(),
    reach,
    positions,
  );
  return [
    for (var i = 0; i < count; i++)
      Vector3(positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2]),
  ];
}

Vector3 _facing(List<Vector3> corners) {
  final normal = Vector3.zero();
  for (var i = 1; i + 1 < corners.length; i++) {
    normal.add((corners[i] - corners[0]).cross(corners[i + 1] - corners[0]));
  }
  return normal..normalize();
}

double _area(List<Vector3> corners) {
  var area = 0.0;
  for (var i = 1; i + 1 < corners.length; i++) {
    area +=
        (corners[i] - corners[0]).cross(corners[i + 1] - corners[0]).length / 2;
  }
  return area;
}

void main() {
  test('one plane gets its whole square, facing the cut side', () {
    // Keeps y >= 1, so the cap faces down toward what was removed.
    final rows = _rows([Plane.normalconstant(Vector3(0, 1, 0), -1)]);
    final corners = _cap(rows, 0, reach: 3);
    expect(corners, hasLength(4));
    for (final corner in corners) {
      expect(corner.y, closeTo(1, 1e-6));
    }
    expect(_area(corners), closeTo(36, 1e-3));
    expect(_facing(corners).y, closeTo(-1, 1e-6));
  });

  test('a second plane cuts the first plane\'s cap', () {
    final rows = _rows([
      Plane.normalconstant(Vector3(0, 1, 0), 0),
      // Keeps x <= 1.
      Plane.normalconstant(Vector3(-1, 0, 0), 1),
    ]);
    final corners = _cap(rows, 0, reach: 3);
    expect(corners, hasLength(4));
    for (final corner in corners) {
      expect(corner.x, lessThanOrEqualTo(1 + 1e-6));
    }
    // x runs from -3 to 1, z from -3 to 3.
    expect(_area(corners), closeTo(24, 1e-3));
  });

  test('each face of a section box is capped with that face', () {
    final box = SectionBox(
      center: Vector3(1, 2, 3),
      halfExtents: Vector3(2, 1, 0.5),
    );
    final rows = _rows(const [], box);
    final areas = [for (var row = 0; row < 6; row++) _area(_cap(rows, row))];
    // Low and high faces along x, then y, then z.
    expect(areas[0], closeTo(2 * 1, 1e-3));
    expect(areas[1], closeTo(2 * 1, 1e-3));
    expect(areas[2], closeTo(4 * 1, 1e-3));
    expect(areas[3], closeTo(4 * 1, 1e-3));
    expect(areas[4], closeTo(4 * 2, 1e-3));
    expect(areas[5], closeTo(4 * 2, 1e-3));
    for (var row = 0; row < 6; row++) {
      final corners = _cap(rows, row);
      // Every corner is on the box, and the cap faces out of it.
      final middle =
          corners.reduce((a, b) => a + b) / corners.length.toDouble();
      for (final corner in corners) {
        expect(box.contains(corner * 0.999 + box.center * 0.001), isTrue);
      }
      expect(_facing(corners).dot(middle - box.center), greaterThan(0));
    }
  });

  test('a plane the others leave nothing of has no cap', () {
    final rows = _rows([
      Plane.normalconstant(Vector3(0, 1, 0), 0),
      // Keeps x >= 50, past the scene's reach.
      Plane.normalconstant(Vector3(1, 0, 0), -50),
      // A parallel plane that keeps y >= 5, which leaves none of y = 0.
      Plane.normalconstant(Vector3(0, 1, 0), -5),
    ]);
    expect(_cap(rows, 0), isEmpty);
  });

  test('many planes stay within the corner budget', () {
    final planes = [
      Plane.normalconstant(Vector3(0, 1, 0), 0),
      for (var i = 0; i < 5; i++)
        Plane.normalconstant(
          Vector3(i.isEven ? 1 : -1, 0, (i - 2) * 0.4)..normalize(),
          2.0 + i * 0.1,
        ),
    ];
    final rows = _rows(planes, SectionBox(halfExtents: Vector3.all(4)));
    for (var row = 0; row < rows.length ~/ 4; row++) {
      expect(_cap(rows, row).length, lessThanOrEqualTo(16));
    }
  });
}
