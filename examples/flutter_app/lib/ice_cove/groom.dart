import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/gpu.dart' show IndexType;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'coat_light.dart';

Vector3 mix(Vector3 a, Vector3 b, double t) => a * (1 - t) + b * t;

double smooth(double a, double b, double value) {
  final t = ((value - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

/// A feathered keep-clear region in the local space of a mirrored eye pair.
double eyeClearance(
  Vector3 point, {
  required double x,
  required double y,
  required double z,
  required double turn,
  required double width,
  required double height,
}) {
  final dx = point.x.abs() - x;
  final dz = point.z - z;
  final sine = math.sin(turn);
  final cosine = math.cos(turn);
  if (sine * dx + cosine * dz < -.050) return 1;
  final u = (cosine * dx - sine * dz) / width;
  final v = (point.y - y) / height;
  return smooth(1.03, 1.40, math.sqrt(u * u + v * v));
}

typedef Pigment = Vector3 Function(Vector3 unit);
typedef Shape = Vector3 Function(Vector3 unit);

typedef CoatAmount = double Function(Vector3 unit);

/// The skin, undercoat and flyaways use the same surface and rest-pose weights.
class CoatSurface {
  CoatSurface({
    required this.point,
    required this.normal,
    required this.pigment,
    required this.length,
    required this.steps,
    required this.bands,
    this.headWeight,
    this.strandClearance,
  });

  factory CoatSurface.ellipsoid({
    required Vector3 radius,
    required Pigment pigment,
    required CoatAmount length,
    double taper = 0,
    int steps = 42,
    int bands = 24,
  }) => CoatSurface(
    point: (d) {
      final width = 1 + taper * d.y;
      return Vector3(
        d.x * radius.x * width,
        d.y * radius.y,
        d.z * radius.z * width,
      );
    },
    normal: (d) {
      final width = 1 + taper * d.y;
      return Vector3(
        d.x / (radius.x * width),
        (d.y - taper * (1 - d.y * d.y) / width) / radius.y,
        d.z / (radius.z * width),
      ).normalized();
    },
    pigment: pigment,
    length: length,
    steps: steps,
    bands: bands,
  );

  final Shape point, normal;
  final Pigment pigment;
  final CoatAmount length;
  final CoatAmount? headWeight;
  final CoatAmount? strandClearance;
  final int steps, bands;

  _CoatPoint _sample(Vector3 d) {
    final p = point(d);
    final n = normal(d);
    final field = 2 * _groomNoise(p, 16, 17) - 1;
    final waves = 2 * _groomNoise(p, 37, 41) - 1;
    final pull = Vector3(0.10 + 0.29 * field + 0.15 * waves, -1, 0.13 * field);
    final tangent = pull - n * n.dot(pull);
    final baseLength = length(d);
    return _CoatPoint(
      p,
      n,
      tangent * (1 / math.max(tangent.length, 0.32)),
      pigment(d),
      baseLength,
      baseLength * (1.0 + 0.24 * field + 0.14 * waves),
      headWeight?.call(d) ?? 0,
    );
  }

  Geometry skin() => _surface(lofted: false);

  Geometry undercoat(CoatLight light) => _surface(lofted: true, light: light);

  Geometry _surface({required bool lofted, CoatLight? light}) {
    final chart = [
      for (var row = 0; row <= bands; row++)
        for (var column = 0; column <= steps; column++)
          _sample(
            _direction(math.pi * row / bands, 2 * math.pi * column / steps),
          ),
    ];
    final amounts = [
      for (final sample in chart)
        lofted
            ? 0.27 +
                  0.15 *
                      smooth(0.13, 0.88, _groomNoise(sample.position, 12, 63))
            : 0.0,
    ];
    final vertices = [
      for (var i = 0; i < chart.length; i++)
        chart[i].position +
            chart[i].normal * (chart[i].baseLength * amounts[i]) +
            chart[i].flow * (chart[i].baseLength * amounts[i] * 0.16),
    ];
    final data = _MeshData(
      chart.length,
      steps * bands * 6,
      attributeName: lofted ? 'coat_root' : null,
      skinned: headWeight != null,
    );
    final stride = steps + 1;
    for (var index = 0; index < chart.length; index++) {
      final sample = chart[index];
      final row = index ~/ stride;
      final column = index % stride;
      var shadingNormal = sample.normal;
      if (lofted && row > 0 && row < bands) {
        final rowStart = row * stride;
        final left = rowStart + (column - 1 + steps) % steps;
        final right = rowStart + (column + 1) % steps;
        final across = vertices[right] - vertices[left];
        final downward = vertices[index + stride] - vertices[index - stride];
        final loftNormal = across.cross(downward).normalized();
        shadingNormal = mix(sample.normal, loftNormal, 0.17).normalized();
      }
      data.vertex(
        vertices[index],
        shadingNormal,
        sample.color,
        column / steps,
        lofted ? row / bands : -1,
        lofted ? sample.position : null,
        lofted ? amounts[index] : 1,
        sample.headWeight,
      );
      if (column < steps && row < bands) {
        final below = index + stride;
        data.triangle(index, index + 1, below);
        data.triangle(index + 1, below + 1, below);
      }
    }
    return data.upload(light);
  }

  ({StrandGeometry geometry, CoatLight light}) flyaways(int count, int seed) {
    final random = math.Random(seed);
    final positions = <double>[];
    final normals = <double>[];
    final tangents = <double>[];
    final pigments = <double>[];
    final radii = <double>[];
    final coordinates = <double>[];
    final offsets = <int>[0];
    final joints = <int>[];
    final weights = <double>[];
    final skinned = headWeight != null;
    const fibersPerTuft = 38;
    final tuftCount = (count / fibersPerTuft).ceil();
    final tufts = [
      for (var i = 0; i < tuftCount; i++) _tuft(i, tuftCount, random),
    ];

    for (var i = 0; i < count; i++) {
      final tuft = tufts[i ~/ fibersPerTuft];
      final spread = tuft.spread * math.sqrt(random.nextDouble());
      final offset = random.nextDouble() * math.pi * 2;
      final rootDirection =
          (tuft.direction +
                  tuft.across * (spread * math.cos(offset)) +
                  tuft.along * (spread * math.sin(offset)))
              .normalized();
      final sample = _sample(rootDirection);
      final n = sample.normal;
      final across = Vector3(0.001, 1, 0.0007).cross(n).normalized();
      final reach = random.nextDouble();
      final fine = i % 7 != 0;
      final length =
          sample.length *
          tuft.reach *
          (fine ? 1.03 + 0.59 * reach : 1.78 + 0.88 * reach);
      if (length < 0.006) continue;
      final comb =
          sample.flow * 0.36 +
          tuft.surface.flow * tuft.sweep +
          across * (tuft.turn + (random.nextDouble() - 0.50) * 0.20);
      final convergence = tuft.surface.position - sample.position;
      final phase = tuft.phase + (random.nextDouble() - 0.5) * 1.65;
      random.nextDouble(); // Preserve the deterministic tuft sequence.
      final width = fine
          ? 0.00076 + random.nextDouble() * 0.00079
          : 0.00097 + random.nextDouble() * 0.00087;
      final pigment =
          sample.color * tuft.tint * (0.96 + 0.09 * random.nextDouble());
      for (final height in const [0.0, 0.24, 0.49, 0.75, 1.0]) {
        final h2 = height * height;
        final lateralCurl = math.sin(phase + 4.7 * height) * 0.235;
        final position =
            sample.position -
            n * 0.0015 +
            n * (length * height * (1.0 - height * 0.28)) +
            comb * (length * h2 * .64) +
            convergence * (h2 * tuft.clump) +
            across * (length * h2 * lateralCurl);
        final tangent =
            (n * (length * (1 - 0.56 * height)) +
                    (comb * (length * .64) + convergence * tuft.clump) *
                        (2 * height) +
                    across *
                        (length *
                            (2 * height * lateralCurl +
                                h2 * 1.1045 * math.cos(phase + 4.7 * height))))
                .normalized();
        positions.addAll(position.storage);
        normals.addAll(n.storage);
        tangents.addAll(tangent.storage);
        final gradient = .69 + .33 * smooth(0, .90, height);
        pigments.addAll([
          for (final color in pigment.storage) color * gradient,
          1,
        ]);
        final clearance = strandClearance?.call(position) ?? 1;
        radii.add(height == 1 ? 0 : width * (1 - height * .88) * clearance);
        coordinates.add(height);
        if (skinned) {
          joints.addAll(const [0, 1, 0, 0]);
          weights.addAll([1 - sample.headWeight, sample.headWeight, 0, 0]);
        }
      }
      offsets.add(radii.length);
    }
    final points = Float32List.fromList(positions);
    final widths = Float32List.fromList(radii);
    final ranges = Uint32List.fromList(offsets);
    final light = CoatLight.fromStrands(points, widths, ranges);
    return (
      geometry: StrandGeometry.fromArrays(
        radiusSpace: StrandRadiusSpace.world,
        positions: points,
        adjustableDensity: true,
        opacitySampleLimit: 1600,
        radii: widths,
        offsets: ranges,
        normals: Float32List.fromList(normals),
        tangents: Float32List.fromList(tangents),
        colors: Float32List.fromList(pigments),
        coordinates: Float32List.fromList(coordinates),
        jointIndices: skinned ? Uint16List.fromList(joints) : null,
        jointWeights: skinned ? Float32List.fromList(weights) : null,
        attributes: {
          'light_depth': MeshAttributeData(
            light.sampleVertices(points, widths.length, strands: true),
            components: 3,
          ),
        },
      ),
      light: light,
    );
  }

  _Tuft _tuft(int i, int count, math.Random rng) {
    final y =
        (1 -
                2 * (i + rng.nextDouble()) / count +
                (rng.nextDouble() - 0.5) * 0.047)
            .clamp(-1.0, 1.0);
    final direction = _direction(
      math.acos(y),
      i * 2.399963229728653 + (rng.nextDouble() - 0.5) * 0.18,
    );
    final across = Vector3(0.001, 1, 0.0007).cross(direction).normalized();
    return _Tuft(
      direction: direction,
      across: across,
      along: direction.cross(across),
      surface: _sample(direction),
      spread: 0.048 + rng.nextDouble() * 0.057,
      sweep: 0.54 + rng.nextDouble() * 0.60,
      turn: (rng.nextDouble() - 0.5) * 0.54,
      reach: 0.77 + rng.nextDouble() * 0.57,
      tint: 0.87 + rng.nextDouble() * 0.29,
      clump: 0.31 + rng.nextDouble() * 0.22,
      phase: rng.nextDouble() * 2 * math.pi,
    );
  }
}

/// A fixed 3D field gives the loft irregular tufts without bands around the
/// spherical mesh or a visible texture seam.
double _groomNoise(Vector3 p, double frequency, int seed) {
  final sx = p.x * frequency;
  final sy = p.y * frequency;
  final sz = p.z * frequency;
  final x = sx.floor(), y = sy.floor(), z = sz.floor();
  final fx = smooth(0, 1, sx - x);
  final fy = smooth(0, 1, sy - y);
  final fz = smooth(0, 1, sz - z);

  double hash(int a, int b, int c) {
    var n =
        ((a * 73856093) ^
            (b * 19349663) ^
            (c * 83492791) ^
            (seed * 2654435761)) &
        0x7FFFFFFF;
    n ^= n >> 15;
    n = (n * 1277) & 0x7FFFFFFF;
    return ((n ^ (n >> 11)) & 0xFFFFFF) / 0xFFFFFF;
  }

  double lerp(double a, double b, double t) => a + (b - a) * t;
  double slice(int layer) => lerp(
    lerp(hash(x, y, layer), hash(x + 1, y, layer), fx),
    lerp(hash(x, y + 1, layer), hash(x + 1, y + 1, layer), fx),
    fy,
  );
  return lerp(slice(z), slice(z + 1), fz);
}

Vector3 _direction(double theta, double phi) => Vector3(
  math.sin(theta) * math.cos(phi),
  math.cos(theta),
  math.sin(theta) * math.sin(phi),
);

class _Tuft {
  _Tuft({
    required this.direction,
    required this.across,
    required this.along,
    required this.surface,
    required this.spread,
    required this.sweep,
    required this.turn,
    required this.reach,
    required this.tint,
    required this.clump,
    required this.phase,
  });

  final Vector3 direction, across, along;
  final _CoatPoint surface;
  final double spread, sweep, turn, reach, tint, clump, phase;
}

class _CoatPoint {
  _CoatPoint(
    this.position,
    this.normal,
    this.flow,
    this.color,
    this.baseLength,
    this.length,
    this.headWeight,
  );

  final Vector3 position, normal, flow, color;
  final double baseLength, length, headWeight;
}

MeshGeometry ellipsoid({
  required Shape point,
  required Shape normal,
  required Pigment pigment,
  bool coatBase = false,
  int steps = 42,
  int bands = 24,
}) {
  final data = _MeshData((bands + 1) * (steps + 1), bands * steps * 6);
  for (var row = 0; row <= bands; row++) {
    final theta = math.pi * row / bands;
    for (var column = 0; column <= steps; column++) {
      final phi = 2 * math.pi * column / steps;
      final direction = Vector3(
        math.sin(theta) * math.cos(phi),
        math.cos(theta),
        math.sin(theta) * math.sin(phi),
      );
      data.vertex(
        point(direction),
        normal(direction),
        pigment(direction),
        column / steps,
        coatBase ? -1 : row / bands,
      );
      if (row < bands && column < steps) {
        final a = row * (steps + 1) + column;
        final b = a + steps + 1;
        data.triangle(a, a + 1, b);
        data.triangle(a + 1, b + 1, b);
      }
    }
  }
  return data.upload() as MeshGeometry;
}

class _MeshData {
  _MeshData(
    int vertexCapacity,
    int indexCapacity, {
    this.attributeName,
    bool skinned = false,
  }) : positions = Float32List(vertexCapacity * 3),
       normals = Float32List(vertexCapacity * 3),
       colors = Float32List(vertexCapacity * 4),
       uv = Float32List(vertexCapacity * 2),
       attribute = attributeName == null
           ? null
           : Float32List(vertexCapacity * 3),
       headWeights = skinned ? Float32List(vertexCapacity) : null,
       indices = Uint32List(indexCapacity);

  final Float32List positions, normals, colors, uv;
  final String? attributeName;
  final Float32List? attribute, headWeights;
  final Uint32List indices;
  int vertexCount = 0;
  int _indexCount = 0;

  void vertex(
    Vector3 p,
    Vector3 n,
    Vector3 color,
    double u,
    double v, [
    Vector3? data,
    double alpha = 1,
    double headWeight = 0,
  ]) {
    final xyz = vertexCount * 3;
    p.copyIntoArray(positions, xyz);
    n.copyIntoArray(normals, xyz);
    if (data != null) data.copyIntoArray(attribute!, xyz);
    headWeights?[vertexCount] = headWeight;
    color.copyIntoArray(colors, vertexCount * 4);
    colors[vertexCount * 4 + 3] = alpha;
    uv[vertexCount * 2] = u;
    uv[vertexCount * 2 + 1] = v;
    vertexCount++;
  }

  void triangle(int a, int b, int c) {
    indices[_indexCount++] = a;
    indices[_indexCount++] = b;
    indices[_indexCount++] = c;
  }

  Geometry upload([CoatLight? light]) {
    final elements = Uint32List.sublistView(indices, 0, _indexCount);
    final weights = headWeights;
    final uv1 = light?.sampleVertices(positions, vertexCount);
    final geometry = weights == null
        ? MeshGeometry.fromArrays(
            positions: Float32List.sublistView(positions, 0, vertexCount * 3),
            normals: Float32List.sublistView(normals, 0, vertexCount * 3),
            texCoords: Float32List.sublistView(uv, 0, vertexCount * 2),
            texCoords1: uv1 == null
                ? null
                : Float32List.sublistView(uv1, 0, vertexCount * 2),
            colors: Float32List.sublistView(colors, 0, vertexCount * 4),
            indices: elements,
            retainCpuData: false,
          )
        : _uploadSkinned(weights, elements, uv1);
    final stream = attribute;
    if (stream != null) {
      geometry.setCustomAttribute(
        attributeName!,
        Float32List.sublistView(stream, 0, vertexCount * 3),
        components: 3,
      );
    }
    return geometry;
  }

  SkinnedGeometry _uploadSkinned(
    Float32List weights,
    Uint32List elements,
    Float32List? uv1,
  ) {
    // Flutter Scene's skinned layout is 26 floats per vertex.
    // Joints 0 and 1 are the body and head.
    const stride = 26;
    final packed = Float32List(vertexCount * stride);
    for (var i = 0; i < vertexCount; i++) {
      final base = i * stride;
      final xyz = i * 3;
      final tex = i * 2;
      final rgba = i * 4;
      for (var axis = 0; axis < 3; axis++) {
        packed[base + axis] = positions[xyz + axis];
        packed[base + 3 + axis] = normals[xyz + axis];
      }
      packed[base + 6] = uv[tex];
      packed[base + 7] = uv[tex + 1];
      packed[base + 8] = uv1?[tex] ?? 0;
      packed[base + 9] = uv1?[tex + 1] ?? 0;
      for (var channel = 0; channel < 4; channel++) {
        packed[base + 10 + channel] = colors[rgba + channel];
      }
      packed[base + 14] = 1;
      packed[base + 17] = 1;
      packed[base + 19] = 1;
      packed[base + 22] = 1 - weights[i];
      packed[base + 23] = weights[i];
    }
    return SkinnedGeometry()..uploadVertexData(
      packed,
      vertexCount,
      elements,
      indexType: IndexType.int32,
    );
  }
}
