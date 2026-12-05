import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

/// Mipmapped, tileable surface detail for snow and fractured ice.
class ShoreDetail {
  ShoreDetail({required bool ice}) {
    const size = 512;
    final heights = Float32List(size * size);
    final color = Uint8List(size * size * 4);
    final normal = Uint8List(size * size * 4);
    final finish = Uint8List(size * size * 4);

    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final u = x / size;
        final v = y / size;
        final coarse = coveNoise(u * 7, v * 7, period: 7);
        final wind = coveNoise(u * 16 + 7, v * 44, periodX: 16, periodY: 44);
        final grains = coveNoise(u * 141 + 137, v * 141, period: 141);
        final crystals = coveNoise(u * 227, v * 227, period: 227);
        final offset = (y * size + x) * 4;
        final wave = math.sin(2 * math.pi * (9 * v + 3 * u + .80 * coarse));
        if (ice) {
          final seam = math.pow((1 - wave.abs()).clamp(0, 1), 11).toDouble();
          heights[offset ~/ 4] = .20 * wind + .11 * grains - .21 * seam;
          final shade = .92 + .064 * coarse - .13 * seam;
          color.setRange(offset, offset + 4, [
            _byte(shade - .057 * seam),
            _byte(shade - .007 * seam),
            _byte(shade),
            255,
          ]);
          finish[offset + 1] = _byte(.68 + .28 * seam + .063 * coarse);
        } else {
          heights[offset ~/ 4] = .30 * wind + .14 * grains + .065 * crystals;
          final shade = .91 + .066 * wind + .033 * crystals;
          color.setRange(offset, offset + 4, [
            _byte(shade),
            _byte(shade + .010),
            _byte(shade + .019),
            255,
          ]);
          finish[offset + 1] = _byte(.76 + .18 * wind - .059 * crystals);
        }
        finish[offset + 3] = 255;
      }
    }

    double height(int x, int y) => heights[(y % size) * size + (x % size)];
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final dx = (height(x - 1, y) - height(x + 1, y)) * (ice ? 3.1 : 1.8);
        final dy = (height(x, y - 1) - height(x, y + 1)) * (ice ? 3.1 : 1.8);
        final n = Vector3(dx, dy, 1).normalized();
        final offset = (y * size + x) * 4;
        normal.setRange(offset, offset + 4, [
          _byte(.5 + .5 * n.x),
          _byte(.5 + .5 * n.y),
          _byte(.5 + .5 * n.z),
          255,
        ]);
      }
    }
    _color = Texture2D.fromPixels(color, size, size);
    _normal = Texture2D.fromPixels(
      normal,
      size,
      size,
      content: TextureContent.normal,
    );
    _finish = Texture2D.fromPixels(
      finish,
      size,
      size,
      content: TextureContent.data,
    );
  }

  late final Texture2D _color, _normal, _finish;

  void apply(PhysicallyBasedMaterial material, {required double strength}) {
    material
      ..baseColorTexture = _color
      ..normalTexture = _normal
      ..normalScale = strength
      ..metallicRoughnessTexture = _finish;
  }
}

int _byte(double value) => (value.clamp(0.0, 1.0) * 255).round();

/// Continuous value noise with optional independent tiling on each axis.
double coveNoise(
  double x,
  double y, {
  int period = 256,
  int? periodX,
  int? periodY,
  int seed = 41,
}) {
  final ix = x.floor();
  final iy = y.floor();
  final tx = _ease(x - ix);
  final ty = _ease(y - iy);
  final px = periodX ?? period;
  final py = periodY ?? period;
  double value(int x, int y) {
    var hash =
        (((x % px) * 73856093) ^ ((y % py) * 19349663) ^ seed) & 0x7fffffff;
    hash = ((hash ^ (hash >> 12)) * 48271) & 0x7fffffff;
    return (hash ^ (hash >> 16)) / 0x7fffffff;
  }

  final a = value(ix, iy);
  final b = value(ix + 1, iy);
  final c = value(ix, iy + 1);
  final d = value(ix + 1, iy + 1);
  final top = a + (b - a) * tx;
  final bottom = c + (d - c) * tx;
  return top + (bottom - top) * ty;
}

double _ease(double t) => t * t * (3 - 2 * t);
