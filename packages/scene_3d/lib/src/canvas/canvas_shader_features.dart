import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/shader_variants/shader_feature.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';

/// The switches the 2D renderer's shaders are built with or without.
///
/// What a run's records are and which output a pass writes (color, depth,
/// shadow, velocity) pick the shader source. These are the switches within a
/// source.
@internal
enum CanvasShaderFeature implements ShaderFeature {
  /// Writes linear, scene-referred color for a layer that takes part in the
  /// 3D world's exposure and post effects. Its own source, with no define.
  sceneReferred,

  /// Discards below a coverage cutoff and writes opaque color, for a layer
  /// standing in the 3D world.
  cutout(define: 'CANVAS_QUAD_CUTOUT');

  const CanvasShaderFeature({this.define});

  @override
  final String? define;

  @override
  String get name => EnumName(this).name;

  @override
  ShaderFeatureGroup get group => ShaderFeatureGroup.pass;

  @override
  ShaderFeatureStage get stage => ShaderFeatureStage.fragment;

  // Both change what reaches the target, so neither serves a draw without
  // it.
  @override
  ShaderFeatureKind get kind => ShaderFeatureKind.layout;

  @override
  bool get defineWhenOff => false;

  @override
  int get samplers => 0;

  @override
  List<ShaderFeature> get implies => const [];

  @override
  List<ShaderFeature> get excludes => const [];

  /// This feature's bit in a key's first lane.
  int get bit => 1 << index;
}

/// The 2D renderer's shader features.
@internal
final ShaderFeatureRegistry<CanvasShaderFeature> canvasShaderFeatures =
    ShaderFeatureRegistry(CanvasShaderFeature.values);

/// The color variants of the quad record shader.
@internal
List<ShaderVariant> canvasQuadColorVariants() => [
  ShaderVariant('CanvasQuadFragment', ShaderKey.empty),
  ShaderVariant(
    'CanvasQuadSceneFragment',
    ShaderKey.of(const [CanvasShaderFeature.sceneReferred]),
  ),
  ShaderVariant(
    'CanvasQuadCutoutFragment',
    ShaderKey.of(const [CanvasShaderFeature.cutout]),
  ),
  ShaderVariant(
    'CanvasQuadSceneCutoutFragment',
    ShaderKey.of(const [
      CanvasShaderFeature.sceneReferred,
      CanvasShaderFeature.cutout,
    ]),
  ),
];
