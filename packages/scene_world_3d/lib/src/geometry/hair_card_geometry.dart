import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'mesh_data.dart';

/// One sampled point along the center of a hair card.
///
/// [width] is the full width in model units. [across] gives the direction
/// towards increasing U. Omit it to carry the previous frame along the
/// curve. [normal] can override the computed shading normal, for example
/// to make a set of cards shade like the surrounding clump.
final class HairCardSample {
  HairCardSample({
    required Vector3 position,
    required this.width,
    Vector3? across,
    Vector3? normal,
    this.v,
  }) : _position = position.clone(),
       _across = across?.clone(),
       _normal = normal?.clone() {
    if (!width.isFinite ||
        width < 0 ||
        v != null && (!v!.isFinite || v! < 0 || v! > 1) ||
        [position, if (across != null) across, if (normal != null) normal].any(
          (value) => value.storage.any((component) => !component.isFinite),
        ) ||
        across?.length2 == 0 ||
        normal?.length2 == 0) {
      throw ArgumentError('Invalid hair card sample.');
    }
  }

  final Vector3 _position;
  final Vector3? _across, _normal;
  final double width;

  /// Optional normalized position in the texture along the guide. Supply it
  /// at every sample when using a bake with its own parameterization.
  final double? v;
}

/// A sampled root-to-tip centerline and its rectangular region of an atlas.
///
/// Supply centerline samples from an authored curve. Texture coordinates in
/// UV0 cover the atlas rectangle. UV1 covers the card with normalized U and V.
final class HairCardGuide {
  HairCardGuide({
    required Iterable<HairCardSample> samples,
    this.atlas = (u0: 0.0, v0: 0.0, u1: 1.0, v1: 1.0),
  }) : samples = List.unmodifiable(samples) {
    if (this.samples.length < 2 ||
        !this.samples.any((sample) => sample.width > 0) ||
        [
          atlas.u0,
          atlas.v0,
          atlas.u1,
          atlas.v1,
        ].any((value) => !value.isFinite || value < 0 || value > 1) ||
        atlas.u0 >= atlas.u1 ||
        atlas.v0 >= atlas.v1) {
      throw ArgumentError('Invalid hair card guide or atlas rectangle.');
    }
    final authoredV = this.samples.first.v != null;
    var previousV = -1.0;
    for (final sample in this.samples) {
      final v = sample.v;
      if ((v != null) != authoredV || (v != null && v <= previousV)) {
        throw ArgumentError('Use increasing V coordinates on the whole guide.');
      }
      if (v != null) previousV = v;
    }
  }

  final List<HairCardSample> samples;
  final ({double u0, double v0, double u1, double v1}) atlas;
}

/// Builds a batch of tapered mesh ribbons from sampled guides.
///
/// Distance along the curve determines V when no V coordinates are authored.
/// The returned [MeshData] can be built off the render isolate and uploaded
/// with `MeshGeometry.fromMeshData`. The across-card tangent and the shading
/// normal form the UV basis used by anisotropic materials.
MeshData buildHairCardMeshData(Iterable<HairCardGuide> guides) {
  final positions = <double>[];
  final normals = <double>[];
  final tangents = <double>[];
  final uv = <double>[];
  final localUv = <double>[];
  final indices = <int>[];

  for (final guide in guides) {
    final samples = guide.samples;
    final distances = Float64List(samples.length);
    for (var i = 1; i < samples.length; i++) {
      final step = (samples[i]._position - samples[i - 1]._position).length;
      if (step < 1e-8) {
        throw ArgumentError('Consecutive hair card samples must be distinct.');
      }
      distances[i] = distances[i - 1] + step;
    }

    Vector3? previousAcross;
    for (var i = 0; i < samples.length; i++) {
      final sample = samples[i];
      final start = i == 0 ? 0 : i - 1;
      final end = i == samples.length - 1 ? i : i + 1;
      final along = samples[end]._position - samples[start]._position;
      if (along.length2 < 1e-16) {
        along.setFrom(sample._position - samples[start]._position);
      }
      along.normalize();
      final fallback = along.cross(
        along.z.abs() < .9 ? Vector3(0, 0, 1) : Vector3(0, 1, 0),
      );
      final across = (sample._across ?? previousAcross ?? fallback).clone();
      across.sub(along.scaled(across.dot(along)));
      if (across.length2 < 1e-16) across.setFrom(fallback);
      across.normalize();
      previousAcross = across;
      final normal = (sample._normal ?? across.cross(along)).normalized();
      final tangent = across - normal.scaled(normal.dot(across));
      if (tangent.length2 < 1e-16) tangent.setFrom(along.cross(normal));
      tangent.normalize();
      final handedness = normal.cross(tangent).dot(along) < 0 ? -1.0 : 1.0;

      final v = sample.v ?? distances[i] / distances.last;
      final atlas = guide.atlas;
      final rowV = atlas.v0 + (atlas.v1 - atlas.v0) * v;
      final vertex = positions.length ~/ 3;
      final offset = across.scaled(sample.width * .5);
      positions
        ..addAll((sample._position - offset).storage)
        ..addAll((sample._position + offset).storage);
      for (var side = 0; side < 2; side++) {
        normals.addAll(normal.storage);
        tangents.addAll([...tangent.storage, handedness]);
      }
      uv.addAll([atlas.u0, rowV, atlas.u1, rowV]);
      localUv.addAll([0, v, 1, v]);
      if (i == 0) continue;
      if (samples[i - 1].width > 0) {
        _addCardTriangle(
          positions,
          normals,
          indices,
          vertex - 2,
          vertex - 1,
          vertex,
        );
      }
      if (sample.width > 0) {
        _addCardTriangle(
          positions,
          normals,
          indices,
          vertex - 1,
          vertex + 1,
          vertex,
        );
      }
    }
  }
  if (indices.isEmpty) {
    throw ArgumentError('At least one hair card is required.');
  }
  return MeshData(
    positions: Float32List.fromList(positions),
    vertexCount: positions.length ~/ 3,
    normals: Float32List.fromList(normals),
    tangents: Float32List.fromList(tangents),
    texCoords: Float32List.fromList(uv),
    texCoords1: Float32List.fromList(localUv),
    indices: Uint32List.fromList(indices),
  );
}

void _addCardTriangle(
  List<double> positions,
  List<double> normals,
  List<int> indices,
  int a,
  int b,
  int c,
) {
  Vector3 point(int i) => Vector3.array(positions, i * 3);
  final pa = point(a);
  final normal =
      Vector3.array(normals, a * 3) +
      Vector3.array(normals, b * 3) +
      Vector3.array(normals, c * 3);
  final forward = (point(b) - pa).cross(point(c) - pa).dot(normal) >= 0;
  indices.addAll(forward ? [a, b, c] : [a, c, b]);
}
