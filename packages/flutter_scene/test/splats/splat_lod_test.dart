import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/geometry/splat_geometry.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_codec.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/splats/splat_container_formats.dart';

import 'fixtures/splat_fixtures.g.dart';

SplatData _random(int count, int seed, {int shDegree = 0}) {
  final random = math.Random(seed);
  final data = SplatData.zeroed(count, shDegree: shDegree);
  for (var i = 0; i < count; i++) {
    for (var k = 0; k < 3; k++) {
      data.positions[i * 3 + k] = random.nextDouble() * 4 - 2;
      data.scales[i * 3 + k] = 0.01 + random.nextDouble() * 0.2;
      data.colors[i * 3 + k] = random.nextDouble();
    }
    data.rotations[i * 4 + 3] = 1;
    data.opacities[i] = 0.05 + random.nextDouble() * 0.95;
  }
  final sh = data.sh;
  if (sh != null) {
    for (var i = 0; i < sh.length; i++) {
      sh[i] = random.nextDouble() - 0.5;
    }
  }
  return data;
}

double _importance(SplatData data, int i) =>
    data.opacities[i] *
    math.pow(
      data.scales[i * 3] * data.scales[i * 3 + 1] * data.scales[i * 3 + 2],
      2 / 3,
    );

/// The 32-byte-a-splat layout of [data], which decodes without loss.
Uint8List _splatFile(SplatData data) {
  final bytes = ByteData(data.count * 32);
  for (var i = 0; i < data.count; i++) {
    final o = i * 32;
    for (var k = 0; k < 3; k++) {
      bytes.setFloat32(o + k * 4, data.positions[i * 3 + k], Endian.little);
      bytes.setFloat32(o + 12 + k * 4, data.scales[i * 3 + k], Endian.little);
      bytes.setUint8(o + 24 + k, 128);
    }
    bytes.setUint8(o + 27, 255);
    bytes.setUint8(o + 28, 255);
    bytes.setUint8(o + 29, 128);
    bytes.setUint8(o + 30, 128);
    bytes.setUint8(o + 31, 128);
  }
  return bytes.buffer.asUint8List();
}

void main() {
  group('importance order', () {
    test('runs from the most important splat to the least', () {
      final data = _random(2000, 1, shDegree: 1);
      final ordered = orderSplatsByImportance(data);
      expect(ordered.count, data.count);
      // Keys are quantized, so allow neighbors a small inversion.
      for (var i = 1; i < ordered.count; i++) {
        expect(
          _importance(ordered, i),
          lessThanOrEqualTo(_importance(ordered, i - 1) * 1.001),
        );
      }
      // The first tenth carries far more than a tenth of the importance.
      double sum(SplatData d, int n) {
        var total = 0.0;
        for (var i = 0; i < n; i++) {
          total += _importance(d, i);
        }
        return total;
      }

      expect(sum(ordered, 200) / sum(ordered, 2000), greaterThan(0.3));
    });

    test('keeps each splat whole', () {
      final data = _random(300, 2, shDegree: 2);
      final ordered = orderSplatsByImportance(data);
      // Match splats by position, which is unique here.
      final source = {
        for (var i = 0; i < data.count; i++) data.positions[i * 3]: i,
      };
      for (var i = 0; i < ordered.count; i += 7) {
        final s = source[ordered.positions[i * 3]]!;
        expect(ordered.opacities[i], data.opacities[s]);
        expect(
          ordered.scales.sublist(i * 3, i * 3 + 3),
          data.scales.sublist(s * 3, s * 3 + 3),
        );
        expect(
          ordered.sh!.sublist(i * 24, i * 24 + 24),
          data.sh!.sublist(s * 24, s * 24 + 24),
        );
      }
    });
  });

  group('stride', () {
    test('keeps one splat in every stride', () {
      final data = _random(100, 3);
      final thinned = strideSplats(data, 16);
      expect(thinned.count, 7);
      expect(thinned.positions[3], data.positions[16 * 3]);
      expect(identical(strideSplats(data, 1), data), isTrue);
    });

    test('the .splat layout skips the rest at decode', () {
      final data = _random(100, 4);
      final bytes = _splatFile(data);
      final coarse = parseSplatFile(
        bytes,
        options: const SplatDecodeOptions(stride: 8),
      );
      final whole = parseSplatFile(bytes);
      expect(coarse.count, 13);
      expect(coarse.positions, strideSplats(whole, 8).positions);
    });

    test('a compressed format thins after it decodes', () {
      final bytes = base64.decode(kSplatFixtures['splats_v3.spz']!);
      final whole = decodeContainerSplats(bytes, SplatFormat.spz).data;
      final packed = decodeContainerSplats(
        bytes,
        SplatFormat.spz,
        options: const SplatDecodeOptions(stride: 4),
      );
      expect(packed.stride, 4);
      expect(packed.data.count, (whole.count + 3) ~/ 4);
      expect(packed.data.positions[3], whole.positions[4 * 3]);
    });
  });

  group('level of detail', () {
    final ordered = GaussianSplats.fromData(
      _random(1000, 5),
      orderByImportance: true,
    );

    test('a set draws whole until a limit is set', () {
      final geometry = SplatGeometry(ordered);
      expect(geometry.lodCount(10), 1000);
      geometry.maxSplats = 250;
      expect(geometry.lodCount(10000), 250);
    });

    test('the count follows the area the set covers', () {
      final geometry = SplatGeometry(ordered)..lodPixelSize = 400;
      expect(geometry.lodCount(400), 1000);
      expect(geometry.lodCount(800), 1000);
      expect(geometry.lodCount(200), 250);
      expect(geometry.lodCount(100), 63);
      // Never under the floor.
      expect(geometry.lodCount(1), 20);
      geometry.maxSplats = 100;
      expect(geometry.lodCount(200), 100);
    });

    test('a set in the order given is never thinned', () {
      final plain = GaussianSplats.fromData(_random(1000, 5));
      expect(plain.isOrderedByImportance, isFalse);
      final geometry = SplatGeometry(plain)
        ..lodPixelSize = 400
        ..maxSplats = 10;
      expect(geometry.lodCount(10), 1000);
    });
  });

  group('progressive load', () {
    test('yields a coarse set and then the whole one', () async {
      final bytes = _splatFile(_random(400, 6));
      final passes = await GaussianSplats.passesFromBytes(
        bytes,
        format: SplatFormat.splat,
        coarseStride: 16,
      ).toList();
      // The whole set may land first, and is then the only pass.
      expect(passes, isNotEmpty);
      final whole = passes.last;
      expect(whole.count, 400);
      expect(whole.stride, 1);
      expect(whole.coverageScale, 1.0);
      expect(whole.isOrderedByImportance, isTrue);
      if (passes.length == 2) {
        expect(passes.first.count, 25);
        expect(passes.first.stride, 16);
        expect(passes.first.coverageScale, 4.0);
      }
    });

    test('a container format decodes off the calling thread', () async {
      // The decoders are a deferred library, which the decoding isolate
      // loads for itself.
      final bytes = base64.decode(kSplatFixtures['splats_v4.spz']!);
      final splats = await GaussianSplats.fromBytes(bytes);
      expect(splats.count, 23);
      expect(splats.isOrderedByImportance, isTrue);
      final passes = await GaussianSplats.passesFromBytes(
        base64.decode(kSplatFixtures['splats_v3.sog']!),
        coarseStride: 4,
      ).toList();
      expect(passes.last.count, 39);
    });

    test('a component draws each pass and keeps its settings', () async {
      final coarse = GaussianSplats.fromData(_random(20, 7));
      final whole = GaussianSplats.fromData(_random(200, 7));
      final component = await SplatComponent.fromPasses(
        Stream.fromIterable([coarse, whole]),
      );
      component
        ..opacity = 0.5
        ..maxSplats = 99;
      // Let the second pass arrive.
      await Future<void>.delayed(Duration.zero);
      expect(component.splats, same(whole));
      expect(component.opacity, 0.5);
      expect(component.maxSplats, 99);
    });

    test('a load that fails before its first pass reports it', () {
      expect(
        SplatComponent.fromPasses(Stream.error(const FormatException('bad'))),
        throwsFormatException,
      );
    });
  });
}
