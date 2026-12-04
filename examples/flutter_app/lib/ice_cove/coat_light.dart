import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' show PreprocessedMaterial;
import 'package:vector_math/vector_math.dart' show Vector3;

Vector3 get coatKeyAxis => Vector3(-.67, .78, 1.03);
double get coatKeyAzimuthDegrees {
  final axis = coatKeyAxis;
  return (math.atan2(-axis.z, -axis.x) * 180 / math.pi) % 360;
}

double get coatKeyElevationDegrees {
  final axis = coatKeyAxis;
  return math.asin(axis.y / axis.length) * 180 / math.pi;
}

Vector3 get _coatRimAxis => Vector3(.40, .52, -1.0);
Vector3 get _coatFillAxis => Vector3(.94, .08, .53);

void configureCoatLight({
  required PreprocessedMaterial skin,
  required PreprocessedMaterial undercoat,
  required PreprocessedMaterial strands,
}) {
  for (final material in [skin, undercoat, strands]) {
    material.parameters
      ..setVec3('coat_key_axis', coatKeyAxis)
      ..setVec3('coat_rim_axis', _coatRimAxis);
  }
  strands.parameters.setVec3('coat_fill_axis', _coatFillAxis);
}

/// A rest-pose estimate of how much down lies between a point and each light.
///
/// Rasterized ribbon centerlines deposit extinction into a small uniform grid.
/// Sweeping the grid toward each light integrates that extinction. The result
/// is sampled at the rest-pose points, so animation needs no volume pass.
class CoatLight {
  CoatLight._(this._grid, this._keyDepth, this._rimDepth, this._fillDepth);

  factory CoatLight.fromStrands(
    Float32List positions,
    Float32List radii,
    Uint32List offsets,
  ) {
    final grid = _Grid(positions, radii.length);
    for (var strand = 0; strand < offsets.length - 1; strand++) {
      var front = _center(positions, radii, offsets[strand]);
      for (var p = offsets[strand] + 1; p < offsets[strand + 1]; p++) {
        final next = _center(positions, radii, p);
        grid.addSegment(front, next);
        front = next;
      }
    }
    return CoatLight._(
      grid,
      grid.integrate(coatKeyAxis),
      grid.integrate(_coatRimAxis),
      grid.integrate(_coatFillAxis),
    );
  }

  final _Grid _grid;
  final Float32List _keyDepth, _rimDepth, _fillDepth;

  Float32List sampleVertices(
    Float32List positions,
    int count, {
    bool strands = false,
  }) {
    final stride = strands ? 3 : 2;
    final values = Float32List(count * stride);
    for (var index = 0; index < count; index++) {
      final x = (positions[index * 3] - _grid.minX) / _Grid.cell;
      final y = (positions[index * 3 + 1] - _grid.minY) / _Grid.cell;
      final z = (positions[index * 3 + 2] - _grid.minZ) / _Grid.cell;
      if (!_grid.contains(x, y, z)) continue;
      // Discount part of the current cell so a wisp does not count its own
      // deposited footprint as a fully separate occluder.
      final current = _grid.sample(_grid.extinction, x, y, z) * 0.38;
      values[index * stride] = math.max(
        0,
        _grid.sample(_keyDepth, x, y, z) - current,
      );
      values[index * stride + 1] = math.max(
        0,
        _grid.sample(_rimDepth, x, y, z) - current,
      );
      if (strands) {
        values[index * stride + 2] = math.max(
          0,
          _grid.sample(_fillDepth, x, y, z) - current,
        );
      }
    }
    return values;
  }
}

typedef _Center = ({double x, double y, double z, double diameter});

_Center _center(Float32List points, Float32List radii, int vertex) {
  final index = vertex * 3;
  return (
    x: points[index],
    y: points[index + 1],
    z: points[index + 2],
    diameter: 2 * radii[vertex],
  );
}

class _Grid {
  _Grid(Float32List vertices, int count) {
    var lowerX = double.infinity, upperX = double.negativeInfinity;
    var lowerY = lowerX, upperY = upperX;
    var lowerZ = lowerX, upperZ = upperX;
    for (var i = 0; i < count * 3; i += 3) {
      lowerX = math.min(lowerX, vertices[i]);
      lowerY = math.min(lowerY, vertices[i + 1]);
      lowerZ = math.min(lowerZ, vertices[i + 2]);
      upperX = math.max(upperX, vertices[i]);
      upperY = math.max(upperY, vertices[i + 1]);
      upperZ = math.max(upperZ, vertices[i + 2]);
    }
    minX = lowerX - 2 * cell;
    minY = lowerY - 2 * cell;
    minZ = lowerZ - 2 * cell;
    width = ((upperX - minX) / cell).ceil() + 3;
    height = ((upperY - minY) / cell).ceil() + 3;
    depth = ((upperZ - minZ) / cell).ceil() + 3;
    extinction = Float32List(width * height * depth);
  }

  static const cell = 0.027;
  late final double minX, minY, minZ;
  late final int width, height, depth;
  late final Float32List extinction;

  int get _slice => width * height;

  bool contains(double x, double y, double z) =>
      x >= 0 &&
      x < width - 1 &&
      y >= 0 &&
      y < height - 1 &&
      z >= 0 &&
      z < depth - 1;

  void addSegment(_Center start, _Center end) {
    final dx = end.x - start.x;
    final dy = end.y - start.y;
    final dz = end.z - start.z;
    final length = math.sqrt(dx * dx + dy * dy + dz * dz);
    final halfArea = length * (start.diameter + end.diameter) * 0.25;
    final mass = halfArea / (cell * cell) * 0.86;
    _deposit(
      start.x + dx * 0.25,
      start.y + dy * 0.25,
      start.z + dz * 0.25,
      mass,
    );
    _deposit(
      start.x + dx * 0.75,
      start.y + dy * 0.75,
      start.z + dz * 0.75,
      mass,
    );
  }

  void _deposit(double x, double y, double z, double mass) {
    final gx = (x - minX) / cell;
    final gy = (y - minY) / cell;
    final gz = (z - minZ) / cell;
    final ix = gx.floor(), iy = gy.floor(), iz = gz.floor();
    final dx = gx - ix, dy = gy - iy, dz = gz - iz;
    final base = iz * _slice + iy * width + ix;
    for (var layer = 0; layer < 2; layer++) {
      final weight = mass * (layer == 0 ? 1 - dz : dz);
      final row = base + layer * _slice;
      extinction[row] += weight * (1 - dx) * (1 - dy);
      extinction[row + 1] += weight * dx * (1 - dy);
      extinction[row + width] += weight * (1 - dx) * dy;
      extinction[row + width + 1] += weight * dx * dy;
    }
  }

  /// Integrate light incident along a fixed vector by sweeping one z slice
  /// at a time and interpolating the accumulated depth in the previous slice.
  Float32List integrate(Vector3 axis) {
    final Vector3(x: lx, y: ly, z: lz) = axis;
    final values = Float32List(extinction.length);
    final direction = lz > 0 ? 1 : -1;
    final shiftX = lx / lz.abs(), shiftY = ly / lz.abs();
    final path = math.sqrt(lx * lx + ly * ly + lz * lz) / lz.abs();
    for (
      var z = direction > 0 ? depth - 1 : 0;
      z >= 0 && z < depth;
      z -= direction
    ) {
      final nextZ = z + direction;
      final hasNext = nextZ >= 0 && nextZ < depth;
      for (var y = 0; y < height; y++) {
        final nextY = y + shiftY;
        for (var x = 0; x < width; x++) {
          final nextX = x + shiftX;
          final index = z * _slice + y * width + x;
          final upstream =
              hasNext &&
                  nextX >= 0 &&
                  nextX < width - 1 &&
                  nextY >= 0 &&
                  nextY < height - 1
              ? _plane(values, nextX, nextY, nextZ)
              : 0.0;
          values[index] = math.min(8, extinction[index] * path + upstream);
        }
      }
    }
    return values;
  }

  double sample(Float32List data, double x, double y, double z) {
    final iz = z.floor();
    final dz = z - iz;
    return _plane(data, x, y, iz) * (1 - dz) + _plane(data, x, y, iz + 1) * dz;
  }

  double _plane(Float32List data, double x, double y, int z) {
    final ix = x.floor(), iy = y.floor();
    final dx = x - ix, dy = y - iy;
    final base = z * _slice + iy * width + ix;
    final a = data[base] * (1 - dx) + data[base + 1] * dx;
    final b = data[base + width] * (1 - dx) + data[base + width + 1] * dx;
    return a * (1 - dy) + b * dy;
  }
}
