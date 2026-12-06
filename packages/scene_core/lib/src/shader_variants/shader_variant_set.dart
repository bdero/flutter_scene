import 'shader_feature.dart';
import 'shader_key.dart';

/// One built shader and the features it was built with.
final class ShaderVariant {
  ShaderVariant(this.name, this.features);

  /// The variant's entry name in its shader bundle, or a label when the
  /// shader was handed over directly.
  final String name;

  final ShaderKey features;

  /// The variant's position in its [ShaderVariantSet].
  int get index => _index;
  int _index = -1;

  @override
  String toString() => 'ShaderVariant($name)';
}

/// The variants one shader source was built into, and the choice among them
/// for a draw.
///
/// A draw states the features it needs as a [ShaderKey]. Features no variant
/// in the set carries do not apply to this source and are ignored. Among the
/// rest, the variant matching the draw's layout features wins, then the one
/// carrying every optional feature the draw needs, then the one carrying the
/// fewest it does not. When no variant has the layout or every needed
/// feature, the nearest one is drawn with, so what gets bound must follow
/// the chosen variant's [ShaderVariant.features] and never the draw's key.
final class ShaderVariantSet {
  /// Throws an [ArgumentError] when [variants] is empty, two variants carry
  /// the same features, or a variant's features break a rule of [registry].
  ShaderVariantSet(this.registry, List<ShaderVariant> variants)
    : variants = List.unmodifiable(variants) {
    if (variants.isEmpty) {
      throw ArgumentError('A shader variant set needs a variant.');
    }
    final seen = <ShaderKey, ShaderVariant>{};
    var relevant = ShaderKey.empty;
    for (var i = 0; i < variants.length; i++) {
      final variant = variants[i];
      final reason = registry.invalidReason(variant.features);
      if (reason != null) {
        throw ArgumentError('Shader variant ${variant.name}: $reason.');
      }
      final twin = seen[variant.features];
      if (twin != null) {
        throw ArgumentError(
          'Shader variants ${twin.name} and ${variant.name} carry the same '
          'features (${registry.describe(variant.features)}).',
        );
      }
      seen[variant.features] = variant;
      if (variant._index != -1) {
        throw ArgumentError(
          'Shader variant ${variant.name} already belongs to a set.',
        );
      }
      variant._index = i;
      relevant |= variant.features;
    }
    this.relevant = relevant;
    final layout = relevant & registry.layoutMask;
    _layout0 = layout.lane0;
    _layout1 = layout.lane1;
  }

  final ShaderFeatureRegistry registry;

  final List<ShaderVariant> variants;

  /// Every feature some variant carries.
  late final ShaderKey relevant;

  late final int _layout0;
  late final int _layout1;

  final Map<int, ShaderVariant> _byLane0 = {};
  final Map<int, Map<int, ShaderVariant>> _byLanes = {};

  /// The variant carrying exactly [features], or null.
  ShaderVariant? exactly(ShaderKey features) {
    for (final variant in variants) {
      if (variant.features == features) return variant;
    }
    return null;
  }

  /// This set without the variants [keep] rejects, or this set when it keeps
  /// them all. Null when it keeps none.
  ShaderVariantSet? where(bool Function(ShaderVariant variant) keep) {
    final kept = [
      for (final variant in variants)
        if (keep(variant)) ShaderVariant(variant.name, variant.features),
    ];
    if (kept.length == variants.length) return this;
    return kept.isEmpty ? null : ShaderVariantSet(registry, kept);
  }

  /// The variant to draw with for a draw needing [need].
  ShaderVariant resolve(ShaderKey need) => resolveLanes(need.lane0, need.lane1);

  /// [resolve] for a key held as its two lanes, which allocates nothing once
  /// a key has been seen.
  ShaderVariant resolveLanes(int lane0, int lane1) {
    lane0 &= relevant.lane0;
    lane1 &= relevant.lane1;
    if (relevant.lane1 == 0) {
      return _byLane0[lane0] ??= _choose(lane0, 0);
    }
    return (_byLanes[lane1] ??= {})[lane0] ??= _choose(lane0, lane1);
  }

  ShaderVariant _choose(int need0, int need1) {
    final needLayout0 = need0 & _layout0;
    final needLayout1 = need1 & _layout1;
    final needOptional0 = need0 ^ needLayout0;
    final needOptional1 = need1 ^ needLayout1;
    late ShaderVariant best;
    var bestMismatch = -1;
    var bestMissing = 0;
    var bestExtra = 0;
    for (final variant in variants) {
      final have0 = variant.features.lane0;
      final have1 = variant.features.lane1;
      final mismatch =
          _count((have0 & _layout0) ^ needLayout0) +
          _count((have1 & _layout1) ^ needLayout1);
      final optional0 = have0 ^ (have0 & _layout0);
      final optional1 = have1 ^ (have1 & _layout1);
      final missing =
          _count(needOptional0 ^ (needOptional0 & optional0)) +
          _count(needOptional1 ^ (needOptional1 & optional1));
      final extra =
          _count(optional0 ^ (optional0 & needOptional0)) +
          _count(optional1 ^ (optional1 & needOptional1));
      final better =
          bestMismatch < 0 ||
          mismatch < bestMismatch ||
          (mismatch == bestMismatch &&
              (missing < bestMissing ||
                  (missing == bestMissing && extra < bestExtra)));
      if (better) {
        best = variant;
        bestMismatch = mismatch;
        bestMissing = missing;
        bestExtra = extra;
      }
    }
    return best;
  }

  static int _count(int lane) {
    var count = 0;
    while (lane != 0) {
      lane &= lane - 1;
      count++;
    }
    return count;
  }
}
