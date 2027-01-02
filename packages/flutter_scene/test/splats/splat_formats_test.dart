// Decodes a fixture in each splat format and compares the result with what
// the format's own layout says it holds. The fixtures and their expected
// values are written by fixtures/generate.py, which shares no code with the
// decoders.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_codec.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_container_formats.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_data.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_gltf.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_sog.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_spz.dart';

import 'fixtures/splat_fixtures.g.dart';

Uint8List fixture(String name) => base64.decode(kSplatFixtures[name]!);

/// What a fixture decodes to, as generate.py wrote it.
({int count, int degree, List<Float32List> arrays}) expectedOf(String name) {
  final bytes = fixture('$name.expected');
  expect(String.fromCharCodes(bytes.sublist(0, 4)), 'FSX1');
  final view = ByteData.sublistView(bytes);
  final count = view.getUint32(4, Endian.little);
  final degree = view.getUint32(8, Endian.little);
  var offset = 12;
  Float32List take(int floats) {
    final list = Float32List(floats);
    for (var i = 0; i < floats; i++) {
      list[i] = view.getFloat32(offset + i * 4, Endian.little);
    }
    offset += floats * 4;
    return list;
  }

  final arrays = [
    take(count * 3),
    take(count * 3),
    take(count * 4),
    take(count * 3),
    take(count),
    take(count * SplatData.shRestCoeffCount(degree) * 3),
  ];
  expect(offset, bytes.length);
  return (count: count, degree: degree, arrays: arrays);
}

void expectClose(Float32List actual, Float32List expected, String what) {
  expect(actual.length, expected.length, reason: '$what length');
  for (var i = 0; i < expected.length; i++) {
    final tolerance = 1e-5 + expected[i].abs() * 1e-5;
    if ((actual[i] - expected[i]).abs() > tolerance) {
      fail('$what[$i] is ${actual[i]}, expected ${expected[i]}');
    }
  }
}

void expectMatches(SplatData data, String name) {
  final expected = expectedOf(name);
  expect(data.count, expected.count, reason: 'count');
  expect(data.shDegree, expected.degree, reason: 'SH degree');
  expectClose(data.positions, expected.arrays[0], 'positions');
  expectClose(data.scales, expected.arrays[1], 'scales');
  expectClose(data.rotations, expected.arrays[2], 'rotations');
  expectClose(data.colors, expected.arrays[3], 'colors');
  expectClose(data.opacities, expected.arrays[4], 'opacities');
  expectClose(data.sh ?? Float32List(0), expected.arrays[5], 'sh');
}

void main() {
  group('SPZ', () {
    test('version 2, gzip with three-byte rotations', () {
      final data = parseSplatSpz(fixture('splats_v2.spz'));
      // One of the 24 splats is too faint to keep.
      expect(data.count, 23);
      expectMatches(data, 'splats_v2.spz');
    });

    test('version 3, smallest-three rotations, degree 3 cut to 2', () {
      final data = parseSplatSpz(fixture('splats_v3.spz'));
      expect(data.shDegree, 2);
      expectMatches(data, 'splats_v3.spz');
    });

    test('version 4, a Zstandard frame per attribute', () {
      expectMatches(parseSplatSpz(fixture('splats_v4.spz')), 'splats_v4.spz');
    });

    test('version 4 without spherical harmonics has one stream fewer', () {
      final data = parseSplatSpz(fixture('splats_v4_plain.spz'));
      expect(data.sh, isNull);
      expectMatches(data, 'splats_v4_plain.spz');
    });

    test('maxShDegree drops the rest coefficients', () {
      final data = parseSplatSpz(
        fixture('splats_v4.spz'),
        options: const SplatDecodeOptions(maxShDegree: 0),
      );
      expect(data.shDegree, 0);
      expect(data.sh, isNull);
    });

    test('a zero cull threshold keeps every splat', () {
      final data = parseSplatSpz(
        fixture('splats_v2.spz'),
        options: const SplatDecodeOptions(alphaCullThreshold: 0),
      );
      expect(data.count, 24);
    });

    test('truncated and foreign data is rejected', () {
      final bytes = fixture('splats_v4.spz');
      expect(
        () => parseSplatSpz(Uint8List.sublistView(bytes, 0, bytes.length - 40)),
        throwsFormatException,
      );
      expect(
        () => parseSplatSpz(Uint8List.fromList([1, 2, 3, 4])),
        throwsFormatException,
      );
    });
  });

  group('compressed PLY', () {
    test('two chunks with color bounds and degree 1', () {
      final data = decodeContainerSplats(
        fixture('splats.compressed.ply'),
        SplatFormat.compressedPly,
      ).data;
      expect(data.count, 299);
      expectMatches(data, 'splats.compressed.ply');
    });

    test('a file without color bounds or spherical harmonics', () {
      expectMatches(
        decodeContainerSplats(
          fixture('splats_plain.compressed.ply'),
          SplatFormat.compressedPly,
        ).data,
        'splats_plain.compressed.ply',
      );
    });

    test('a truncated file is rejected', () {
      final bytes = fixture('splats.compressed.ply');
      expect(
        () => decodeContainerSplats(
          Uint8List.sublistView(bytes, 0, bytes.length - 100),
          SplatFormat.compressedPly,
        ),
        throwsFormatException,
      );
    });
  });

  group('SOG', () {
    test('version 2, smallest-three rotations and 16-bit labels', () {
      expectMatches(parseSplatSog(fixture('splats_v2.sog')), 'splats_v2.sog');
    });

    test('version 3, rotation vectors, curved opacity, degree 3 cut to 2', () {
      final data = parseSplatSog(fixture('splats_v3.sog'));
      expect(data.shDegree, 2);
      expectMatches(data, 'splats_v3.sog');
    });

    test('a zip without meta.json is rejected', () {
      // An empty archive, the end-of-central-directory record alone behind a
      // local header magic.
      final empty = Uint8List.fromList([
        0x50, 0x4B, 0x05, 0x06, ...List.filled(18, 0), //
      ]);
      expect(() => parseSplatSog(empty), throwsFormatException);
    });
  });

  group('glTF', () {
    test('accessors, quantized rotation and opacity, linear colors', () {
      final gltf = parseSplatGltf(fixture('splats.glb'));
      expect(gltf.colorSpace, SplatColorSpace.linear);
      expectMatches(gltf.data, 'splats.glb');
    });

    test('an SPZ file in a buffer view', () {
      final gltf = parseSplatGltf(fixture('splats_spz.glb'));
      expect(gltf.colorSpace, SplatColorSpace.displayReferred);
      expectMatches(gltf.data, 'splats_spz.glb');
    });

    test('a glTF without the extension is rejected', () {
      final json = utf8.encode('{"asset":{"version":"2.0"},"meshes":[]}');
      expect(
        () => parseSplatGltf(Uint8List.fromList(json)),
        throwsFormatException,
      );
    });
  });

  group('sniffing', () {
    test('each fixture is told apart by its leading bytes', () {
      const formats = {
        'splats_v2.spz': SplatFormat.spz,
        'splats_v4.spz': SplatFormat.spz,
        'splats.compressed.ply': SplatFormat.compressedPly,
        'splats_v2.sog': SplatFormat.sog,
        'splats.glb': SplatFormat.gltf,
      };
      for (final MapEntry(key: name, value: format) in formats.entries) {
        expect(sniffSplatFormat(fixture(name)), format, reason: name);
      }
    });

    test('a file name picks the format the bytes cannot', () {
      expect(
        splatFormatOfPath('a/scene.compressed.ply'),
        SplatFormat.compressedPly,
      );
      expect(splatFormatOfPath('a/scene.PLY'), SplatFormat.ply);
      expect(splatFormatOfPath('a/scene.splat?v=2'), SplatFormat.splat);
      expect(splatFormatOfPath('scene.spz'), SplatFormat.spz);
      expect(splatFormatOfPath('scene.sog'), SplatFormat.sog);
      expect(splatFormatOfPath('sog/meta.json'), SplatFormat.sog);
      expect(splatFormatOfPath('scene.glb'), SplatFormat.gltf);
      expect(splatFormatOfPath('scene.bin'), isNull);
    });

    test('every format packs for the renderer', () {
      for (final name in const [
        'splats_v3.spz',
        'splats.compressed.ply',
        'splats_v3.sog',
        'splats.glb',
      ]) {
        final bytes = fixture(name);
        final packed = decodeContainerSplats(bytes, sniffSplatFormat(bytes));
        expect(packed.data.count, expectedOf(name).count, reason: name);
        expect(
          packed.paramsTexels.length,
          packed.paramsWidth * packed.paramsHeight * 4,
          reason: name,
        );
        expect(
          packed.fileColorSpace,
          name == 'splats.glb' ? SplatColorSpace.linear : null,
          reason: name,
        );
      }
    });

    test('a loose SOG decodes from its files by name', () {
      // The bundled fixture's entries, read back out as loose files.
      final files = <String, Uint8List>{};
      final zip = fixture('splats_v2.sog');
      final view = ByteData.sublistView(zip);
      // Stored entries, so each local header is followed by its bytes.
      var offset = 0;
      while (view.getUint32(offset, Endian.little) == 0x04034B50) {
        final size = view.getUint32(offset + 18, Endian.little);
        final nameLength = view.getUint16(offset + 26, Endian.little);
        final extraLength = view.getUint16(offset + 28, Endian.little);
        final name = String.fromCharCodes(
          zip.sublist(offset + 30, offset + 30 + nameLength),
        );
        final start = offset + 30 + nameLength + extraLength;
        files[name] = Uint8List.sublistView(zip, start, start + size);
        offset = start + size;
      }
      expect(sogImageNames(files['meta.json']!), hasLength(7));
      expectMatches(parseSplatSogFiles(files), 'splats_v2.sog');
    });
  });
}
