import 'shader_key.dart';

/// What turns a shader feature on.
enum ShaderFeatureGroup {
  /// The material being drawn.
  material,

  /// The frame's lighting and view state.
  scene,

  /// The pass the draw belongs to.
  pass,
}

/// The stage a shader feature changes.
enum ShaderFeatureStage { vertex, fragment }

/// How a variant with a feature serves a draw without it.
enum ShaderFeatureKind {
  /// Changes what the shader declares (a sampler's type, an input), so a draw
  /// is served only by a variant that matches it.
  layout,

  /// Adds code a draw can leave unused, so a variant carrying it also serves
  /// a draw that does not need it.
  optional,
}

/// One switch a shader variant is built with or without.
///
/// A renderer lists its features as an enum implementing this, so a feature's
/// [index] is its bit in a [ShaderKey].
abstract interface class ShaderFeature {
  /// The feature's bit, below [ShaderKey.capacity].
  int get index;

  String get name;

  ShaderFeatureGroup get group;

  ShaderFeatureStage get stage;

  ShaderFeatureKind get kind;

  /// The preprocessor define that controls the feature, or null when variants
  /// differ by source rather than by a define.
  String? get define;

  /// Whether [define] removes the feature rather than adding it.
  bool get defineWhenOff;

  /// Features a variant must also carry to carry this one.
  List<ShaderFeature> get implies;

  /// Features a variant cannot carry beside this one.
  List<ShaderFeature> get excludes;

  /// Samplers the feature declares.
  int get samplers;
}

/// A renderer's shader features, checked once and indexed by bit.
final class ShaderFeatureRegistry<F extends ShaderFeature> {
  /// Throws an [ArgumentError] when [features] cannot form a key: more than
  /// [ShaderKey.capacity], an index that is not its position, a repeated
  /// name, or a feature that implies or excludes one outside the list or
  /// itself.
  ShaderFeatureRegistry(List<F> features)
    : features = List.unmodifiable(features) {
    if (features.length > ShaderKey.capacity) {
      // TODO(shader-key-lanes): add lanes to ShaderKey when a renderer needs
      // more features than this.
      throw ArgumentError(
        '${features.length} shader features do not fit the '
        '${ShaderKey.capacity} a key holds.',
      );
    }
    final names = <String>{};
    for (var i = 0; i < features.length; i++) {
      final feature = features[i];
      if (feature.index != i) {
        throw ArgumentError(
          'Shader feature ${feature.name} has index ${feature.index} at '
          'position $i.',
        );
      }
      if (!names.add(feature.name)) {
        throw ArgumentError('Shader feature ${feature.name} is listed twice.');
      }
    }
    var layout = ShaderKey.empty;
    for (final feature in features) {
      for (final other in [...feature.implies, ...feature.excludes]) {
        if (identical(other, feature) || !_owns(other)) {
          throw ArgumentError(
            'Shader feature ${feature.name} names ${other.name}, which is '
            'not another feature of this registry.',
          );
        }
      }
      if (feature.kind == ShaderFeatureKind.layout) {
        layout = layout.withFeature(feature);
      }
    }
    layoutMask = layout;
  }

  final List<F> features;

  /// The features of kind [ShaderFeatureKind.layout].
  late final ShaderKey layoutMask;

  bool _owns(ShaderFeature feature) =>
      feature.index >= 0 &&
      feature.index < features.length &&
      identical(features[feature.index], feature);

  /// The features [key] holds, in index order.
  List<F> featuresOf(ShaderKey key) => [
    for (final feature in features)
      if (key.has(feature)) feature,
  ];

  /// [key] as feature names, for messages and reports.
  String describe(ShaderKey key) {
    final names = [for (final feature in featuresOf(key)) feature.name];
    return names.isEmpty ? 'none' : names.join('+');
  }

  /// Why no variant can carry exactly [key], or null when one can.
  String? invalidReason(ShaderKey key) {
    for (final feature in featuresOf(key)) {
      for (final needed in feature.implies) {
        if (!key.has(needed)) {
          return '${feature.name} needs ${needed.name}';
        }
      }
      for (final barred in feature.excludes) {
        if (key.has(barred)) {
          return '${feature.name} excludes ${barred.name}';
        }
      }
    }
    return null;
  }

  /// The samplers the features in [key] declare.
  int samplersOf(ShaderKey key) {
    var count = 0;
    for (final feature in featuresOf(key)) {
      count += feature.samplers;
    }
    return count;
  }

  /// The defines a source is compiled with to carry exactly [key], out of
  /// the features in [relevant].
  List<String> definesFor(ShaderKey key, {required ShaderKey relevant}) => [
    for (final feature in featuresOf(relevant))
      if (feature.define case final define?)
        if (key.has(feature) != feature.defineWhenOff) define,
  ];
}
