/// Sculpting and painting a [TerrainData], the shared brush engine.
///
/// Pure edits over the samples. A brush call applies one dab; a stroke is
/// many dabs whose persistence and undo are the caller's job. Dirty rects
/// accumulate on the store as with any other edit.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/terrain/terrain_control.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';

/// What a sculpt stroke does to the ground under it.
/// {@category Terrain}
enum TerrainBrushKind {
  /// Pushes the ground up, or down when the strength is negative.
  raise,

  /// Pulls samples toward the average of their neighbours.
  smooth,

  /// Pulls samples toward one height, for a plateau or a road.
  flatten,
}

/// The shape of a brush's edge, from full strength to nothing.
///
/// The profile shapes the silhouette a stroke leaves, and artists pick it
/// deliberately, rounded hills, crisp embankments, plateaus, spikes.
/// {@category Terrain}
enum TerrainFalloffProfile {
  /// A smoothstep ease, the general-purpose rounded hill.
  smooth,

  /// A straight ramp, for crisp cone-sided forms.
  linear,

  /// Full strength held long then dropping sharply, plateau-like.
  sphere,

  /// Dropping sharply then easing out, for spikes and needles.
  tip,
}

/// A brush, where it reaches and how hard, plus the mask filters gating
/// where it takes effect.
/// {@category Terrain}
class TerrainBrush {
  /// Creates a brush.
  const TerrainBrush({
    this.kind = TerrainBrushKind.raise,
    this.radius = 8.0,
    this.strength = 1.0,
    this.falloff = 0.5,
    this.profile = TerrainFalloffProfile.smooth,
    this.targetHeight = 0.0,
    this.minSlopeDegrees,
    this.maxSlopeDegrees,
    this.minAltitude,
    this.maxAltitude,
  });

  /// What a sculpt dab does. Paint calls ignore it.
  final TerrainBrushKind kind;

  /// How far the brush reaches, in world units, falloff included.
  final double radius;

  /// How much a dab moves the ground per second of stroke. Negative digs.
  final double strength;

  /// Where full strength ends, as a fraction of the radius. 0 fades from
  /// the center outward, 1 is a hard-edged disc.
  final double falloff;

  /// The shape of the fade between full strength and the rim.
  final TerrainFalloffProfile profile;

  /// The height [TerrainBrushKind.flatten] pulls toward.
  final double targetHeight;

  /// Only affect ground at least this steep, in degrees, when set.
  final double? minSlopeDegrees;

  /// Only affect ground at most this steep, in degrees, when set.
  final double? maxSlopeDegrees;

  /// Only affect ground at least this high, when set.
  final double? minAltitude;

  /// Only affect ground at most this high, when set.
  final double? maxAltitude;

  /// The brush's weight at [distance] from its centre, 0 to 1.
  double weightAt(double distance) {
    if (distance >= radius) return 0.0;
    final inner = radius * falloff.clamp(0.0, 1.0);
    if (distance <= inner) return 1.0;
    final span = radius - inner;
    if (span <= 0) return 1.0;
    final t = ((distance - inner) / span).clamp(0.0, 1.0);
    switch (profile) {
      case TerrainFalloffProfile.smooth:
        final s = 1.0 - t;
        return s * s * (3.0 - 2.0 * s);
      case TerrainFalloffProfile.linear:
        return 1.0 - t;
      case TerrainFalloffProfile.sphere:
        return math.sqrt(math.max(0.0, 1.0 - t * t));
      case TerrainFalloffProfile.tip:
        final s = 1.0 - t;
        return 1.0 - math.sqrt(math.max(0.0, 1.0 - s * s));
    }
  }

  /// The filter mask for a sample at [height] whose surface gradient is
  /// ([dx], [dz]), 0 or 1.
  double filterAt(double height, double dx, double dz) {
    if (minAltitude != null && height < minAltitude!) return 0.0;
    if (maxAltitude != null && height > maxAltitude!) return 0.0;
    if (minSlopeDegrees != null || maxSlopeDegrees != null) {
      final slope = math.atan(math.sqrt(dx * dx + dz * dz)) * 180.0 / math.pi;
      if (minSlopeDegrees != null && slope < minSlopeDegrees!) return 0.0;
      if (maxSlopeDegrees != null && slope > maxSlopeDegrees!) return 0.0;
    }
    return 1.0;
  }

  bool get _hasFilters =>
      minSlopeDegrees != null ||
      maxSlopeDegrees != null ||
      minAltitude != null ||
      maxAltitude != null;
}

/// The rectangle of global samples a dab at ([x], [z]) covers, or null when
/// the brush covers no sample.
TerrainRect? _dabRect(
  TerrainData data,
  TerrainBrush brush,
  double x,
  double z,
) {
  if (brush.radius <= 0) return null;
  final spacing = data.sampleSpacing;
  return TerrainRect(
    ((x - brush.radius) / spacing).floor(),
    ((z - brush.radius) / spacing).floor(),
    ((x + brush.radius) / spacing).ceil(),
    ((z + brush.radius) / spacing).ceil(),
  );
}

/// Applies one sculpt dab of [brush] to [data], centred on local ([x], [z]),
/// for [deltaSeconds] of stroke. Returns whether any sample moved.
///
/// Smoothing reads a snapshot of the ground, so the result does not depend
/// on which corner the loop started from; the filters read the same
/// snapshot, so a dab cannot chase its own edit out of a filter band.
/// {@category Terrain}
bool sculptTerrain(
  TerrainData data, {
  required TerrainBrush brush,
  required double x,
  required double z,
  double deltaSeconds = 1.0,
}) {
  if (deltaSeconds <= 0) return false;
  final rect = _dabRect(data, brush, x, z);
  if (rect == null) return false;

  final spacing = data.sampleSpacing;
  final needsSnapshot =
      brush.kind == TerrainBrushKind.smooth || brush._hasFilters;
  // One ring beyond the dab, for neighbour averages and gradients.
  final snapRect = rect.inflate(1);
  final Float32List? snapshot = needsSnapshot
      ? data.getHeightsRect(
          snapRect.minX,
          snapRect.minZ,
          snapRect.width,
          snapRect.height,
        )
      : null;
  double snap(int gx, int gz) =>
      snapshot![(gz - snapRect.minZ) * snapRect.width + (gx - snapRect.minX)];

  var touched = false;
  for (var gz = rect.minZ; gz <= rect.maxZ; gz++) {
    final sampleZ = gz * spacing;
    for (var gx = rect.minX; gx <= rect.maxX; gx++) {
      final sampleX = gx * spacing;
      final dx = sampleX - x;
      final dz = sampleZ - z;
      var weight = brush.weightAt(math.sqrt(dx * dx + dz * dz));
      if (weight <= 0) continue;

      final current = data.heightAtSample(gx, gz);
      if (current == null) continue;

      if (needsSnapshot && brush._hasFilters) {
        weight *= brush.filterAt(
          current,
          (snap(gx + 1, gz) - snap(gx - 1, gz)) / (2.0 * spacing),
          (snap(gx, gz + 1) - snap(gx, gz - 1)) / (2.0 * spacing),
        );
        if (weight <= 0) continue;
      }

      final amount = weight * brush.strength * deltaSeconds;
      final double next;
      switch (brush.kind) {
        case TerrainBrushKind.raise:
          next = current + amount;
        case TerrainBrushKind.flatten:
          next =
              current + (brush.targetHeight - current) * amount.clamp(0.0, 1.0);
        case TerrainBrushKind.smooth:
          var total = 0.0;
          for (var nz = gz - 1; nz <= gz + 1; nz++) {
            for (var nx = gx - 1; nx <= gx + 1; nx++) {
              total += snap(nx, nz);
            }
          }
          next = current + (total / 9.0 - current) * amount.clamp(0.0, 1.0);
      }
      if (next != current) {
        data.setHeightSample(gx, gz, next);
        touched = true;
      }
    }
  }
  return touched;
}

/// Applies one paint dab of [layer] onto [data]'s control map, centred on
/// local ([x], [z]). Returns whether any texel changed.
///
/// Painting keeps the strongest-two invariant, each texel blends its base
/// and overlay layers. Painting a third layer displaces whichever of the
/// two is weaker, and painting past full strength promotes the layer to the
/// base slot. A painted texel leaves the autoshader.
/// {@category Terrain}
bool paintTerrainLayer(
  TerrainData data, {
  required TerrainBrush brush,
  required int layer,
  required double x,
  required double z,
  double deltaSeconds = 1.0,
}) {
  assert(layer >= 0 && layer <= 31);
  if (deltaSeconds <= 0) return false;
  return _paintControl(data, brush, x, z, (control, weight) {
    final amount = (weight * brush.strength.abs() * deltaSeconds * 255.0)
        .round();
    if (amount <= 0) return control;
    var next = controlWithAutoshader(control, false);
    final base = controlBase(next);
    final overlay = controlOverlay(next);
    final blend = controlBlend(next);
    if (base == layer) {
      next = controlWithBlend(next, blend - amount);
    } else if (overlay == layer) {
      final raised = blend + amount;
      if (raised >= 255) {
        // The overlay took over; promote it so blend keeps headroom.
        next = controlWithBase(next, layer);
        next = controlWithOverlay(next, base);
        next = controlWithBlend(next, 0);
      } else {
        next = controlWithBlend(next, raised);
      }
    } else if (blend <= 127) {
      // Base dominates; the overlay is the weaker slot, replace it.
      next = controlWithOverlay(next, layer);
      next = controlWithBlend(next, math.min(255, amount));
    } else {
      // Overlay dominates; replace the base and grow toward it by shrinking
      // the overlay's weight.
      next = controlWithBase(next, layer);
      next = controlWithBlend(next, blend - amount);
    }
    return next;
  });
}

/// Paints the hole bit over a dab. Returns whether any texel changed.
/// {@category Terrain}
bool paintTerrainHole(
  TerrainData data, {
  required TerrainBrush brush,
  required bool hole,
  required double x,
  required double z,
}) => _paintControl(
  data,
  brush,
  x,
  z,
  (control, weight) => weight >= 0.5 ? controlWithHole(control, hole) : control,
);

/// Paints the autoshader bit over a dab, handing texels back to (or taking
/// them from) the slope/height rules. Returns whether any texel changed.
/// {@category Terrain}
bool paintTerrainAutoshader(
  TerrainData data, {
  required TerrainBrush brush,
  required bool autoshader,
  required double x,
  required double z,
}) => _paintControl(
  data,
  brush,
  x,
  z,
  (control, weight) =>
      weight >= 0.5 ? controlWithAutoshader(control, autoshader) : control,
);

bool _paintControl(
  TerrainData data,
  TerrainBrush brush,
  double x,
  double z,
  int Function(int control, double weight) apply,
) {
  final rect = _dabRect(data, brush, x, z);
  if (rect == null) return false;
  final spacing = data.sampleSpacing;
  var touched = false;
  for (var gz = rect.minZ; gz <= rect.maxZ; gz++) {
    for (var gx = rect.minX; gx <= rect.maxX; gx++) {
      final dx = gx * spacing - x;
      final dz = gz * spacing - z;
      final weight = brush.weightAt(math.sqrt(dx * dx + dz * dz));
      if (weight <= 0) continue;
      final current = data.controlAtSample(gx, gz);
      if (current == null) continue;
      final next = apply(current, weight);
      if (next != current) {
        data.setControlSample(gx, gz, next);
        touched = true;
      }
    }
  }
  return touched;
}
