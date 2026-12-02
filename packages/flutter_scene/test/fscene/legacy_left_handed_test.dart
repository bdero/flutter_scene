// Covers the vertex and index conversions a geometry payload from a format 5
// or older document takes when realized: Z reflection of positions, normals,
// and tangents (with the tangent sign), and the triangle index swap that keeps
// the reflected triangles front facing.

import 'dart:typed_data';

import 'package:scene_world_3d/src/fscene/realize/resource_realizer.dart';
import 'package:scene_world_3d/src/geometry/primitives.dart';
import 'package:scene_world_3d/src/geometry/interleaved_layout.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

Uint8List _bytes(List<double> floats) =>
    Uint8List.sublistView(Float32List.fromList(floats));

List<double> _floats(Uint8List bytes) =>
    Float32List.sublistView(Uint8List.fromList(bytes));

void main() {
  group('legacy left-handed geometry', () {
    test(
      'interleaved unskinned vertices reflect position, normal, tangent',
      () {
        final vertex = [
          1.0, 2.0, 3.0, // position
          0.0, 0.5, 0.75, // normal
          0.25, 0.75, // tex_coords_0
          0.5, 0.5, // tex_coords_1
          1.0, 0.5, 0.25, 1.0, // color
          0.0, 0.75, -0.5, 1.0, // tangent
        ];
        final out = ResourceRealizer.reflectInterleavedZ(
          _bytes(vertex),
          1,
          skinned: false,
        );
        expect(out, [
          1.0, 2.0, -3.0, //
          0.0, 0.5, -0.75, //
          0.25, 0.75, 0.5, 0.5, //
          1.0, 0.5, 0.25, 1.0, //
          0.0, 0.75, 0.5, -1.0,
        ]);
      },
    );

    test('interleaved skinned vertices keep joints and weights', () {
      final vertex = [
        ...List<double>.generate(18, (i) => i + 1.0),
        1.0, 2.0, 3.0, 4.0, // joints
        0.5, 0.25, 0.125, 0.125, // weights
      ];
      final out = ResourceRealizer.reflectInterleavedZ(
        _bytes(vertex),
        1,
        skinned: true,
      );
      final expected = List<double>.of(vertex);
      for (final i in [2, 5, 16, 17]) {
        expected[i] = -expected[i];
      }
      expect(out, expected);
    });

    test('a zero tangent sign stays zero', () {
      final vertex = List<double>.filled(18, 0.0);
      final out = ResourceRealizer.reflectInterleavedZ(
        _bytes(vertex),
        1,
        skinned: false,
      );
      expect(out[17], 0.0);
      expect(out[17].isNegative, isFalse);
    });

    test('attribute streams reflect position, normal, tangent', () {
      final streams = UnskinnedAttributeStreams(
        position: _bytes([1, 2, 3, -4, 5, -6]),
        normal: _bytes([0, 0, 1, 1, 0, 0]),
        texCoord: _bytes([0.125, 0.25, 0.5, 0.75]),
        texCoord1: _bytes([0, 0, 0, 0]),
        color: _bytes([1, 1, 1, 1, 1, 1, 1, 1]),
        tangent: _bytes([1, 0, 0, 1, 0, 0, 1, -1]),
      );
      final out = ResourceRealizer.reflectSoaZ(streams);
      expect(_floats(out.position), [1, 2, -3, -4, 5, 6]);
      expect(_floats(out.normal), [0, 0, -1, 1, 0, 0]);
      expect(_floats(out.tangent), [1, 0, 0, -1, 0, 0, -1, 1]);
      expect(_floats(out.texCoord), _floats(streams.texCoord));
      // The source streams are left untouched.
      expect(_floats(streams.position), [1, 2, 3, -4, 5, -6]);
    });

    test('indices swap when exactly one legacy flag applies', () {
      bool swapped(bool winding, bool leftHanded) =>
          ResourceRealizer.legacyIndicesSwapped(
            legacyWinding: winding,
            legacyLeftHanded: leftHanded,
          );
      // Format 5, reflected only.
      expect(swapped(false, true), isTrue);
      // Format 4, reflected and wound clockwise, which cancel.
      expect(swapped(true, true), isFalse);
      expect(swapped(false, false), isFalse);
    });

    test('a triangle swap reverses each triangle in 16 and 32 bits', () {
      final u16 = Uint16List.fromList([0, 1, 2, 3, 4, 5]);
      final swapped16 = ResourceRealizer.swapTriangleWinding(
        Uint8List.sublistView(u16),
        uint32: false,
      );
      expect(Uint16List.sublistView(swapped16), [0, 2, 1, 3, 5, 4]);
      expect(u16, [0, 1, 2, 3, 4, 5]);

      final u32 = Uint32List.fromList([7, 70000, 9]);
      final swapped32 = ResourceRealizer.swapTriangleWinding(
        Uint8List.sublistView(u32),
        uint32: true,
      );
      expect(Uint32List.sublistView(swapped32), [7, 9, 70000]);
    });

    test('non-indexed geometry gets sequential indices to swap', () {
      final seq = ResourceRealizer.sequentialIndices(6, uint32: false);
      expect(Uint16List.sublistView(seq), [0, 1, 2, 3, 4, 5]);
      final wide = ResourceRealizer.sequentialIndices(3, uint32: true);
      expect(Uint32List.sublistView(wide), [0, 1, 2]);
      final swapped = ResourceRealizer.swapTriangleWinding(seq, uint32: false);
      expect(Uint16List.sublistView(swapped), [0, 2, 1, 3, 5, 4]);
    });

    test('a strip reverses by repeating its first index', () {
      final strip = Uint16List.fromList([4, 5, 6, 7]);
      final reversed = ResourceRealizer.reverseStripWinding(
        Uint8List.sublistView(strip),
        uint32: false,
      );
      // Triangle k of a strip winds (k, k+1, k+2) for even k and the reverse
      // for odd k, so the repeated index flips every real triangle.
      expect(Uint16List.sublistView(reversed), [4, 4, 5, 6, 7]);
      final strip32 = Uint32List.fromList([70000, 1, 2]);
      final reversed32 = ResourceRealizer.reverseStripWinding(
        Uint8List.sublistView(strip32),
        uint32: true,
      );
      expect(Uint32List.sublistView(reversed32), [70000, 70000, 1, 2]);

      // Each strip after a restart repeats its own first index.
      final restarted = ResourceRealizer.reverseStripWinding(
        Uint8List.sublistView(
          Uint16List.fromList([0, 1, 2, 3, 0xFFFF, 4, 5, 6, 7]),
        ),
        uint32: false,
      );
      expect(Uint16List.sublistView(restarted), [
        0, 0, 1, 2, 3, 0xFFFF, 4, 4, 5, 6, 7, //
      ]);
      final restarted32 = ResourceRealizer.reverseStripWinding(
        Uint8List.sublistView(
          Uint32List.fromList([0, 1, 2, 0xFFFFFFFF, 0xFFFFFFFF, 4, 5, 6]),
        ),
        uint32: true,
      );
      expect(Uint32List.sublistView(restarted32), [
        0, 0, 1, 2, 0xFFFFFFFF, 0xFFFFFFFF, 4, 4, 5, 6, //
      ]);
    });

    test('a legacy primitive reflects and keeps its old texture mapping', () {
      final plane = buildPlaneArrays(
        width: 2,
        depth: 4,
        segmentsX: 1,
        segmentsZ: 1,
      );
      final legacyPlane = legacyLeftHandedArrays(plane, restoreU: false);
      for (var i = 0; i < plane.positions.length; i += 3) {
        expect(legacyPlane.positions[i], plane.positions[i]);
        expect(legacyPlane.positions[i + 2], -plane.positions[i + 2]);
      }
      // The plane's mapping did not change, so its UVs pass through.
      expect(legacyPlane.texCoords, plane.texCoords);
      expect(legacyPlane.indices.sublist(0, 3), [
        plane.indices[0],
        plane.indices[2],
        plane.indices[1],
      ]);

      final cuboid = buildCuboidArrays(Vector3.all(1), debugColors: true);
      final legacyCuboid = legacyLeftHandedArrays(cuboid, restoreU: true);
      for (var i = 0; i < cuboid.texCoords!.length; i += 2) {
        expect(legacyCuboid.texCoords![i], 1 - cuboid.texCoords![i]);
        expect(legacyCuboid.texCoords![i + 1], cuboid.texCoords![i + 1]);
      }
      // Colors ride their vertices, so a face's debug colors reflect with it.
      expect(legacyCuboid.colors, cuboid.colors);
      expect(legacyCuboid.normals![2], -cuboid.normals![2]);
    });
  });
}
