import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/material/blend_state.dart';

/// How a material's color combines with what is already drawn behind it.
///
/// Shaders output premultiplied color, so in every mode a pixel's alpha
/// scales how much it contributes, and a fully transparent pixel leaves what
/// is behind it alone. Every mode but [normal] draws in the translucent
/// pass, back to front, without writing depth, and leaves the alpha of what
/// is behind unchanged.
/// {@category Materials}
enum MaterialBlending {
  /// Covers what is behind by its alpha (source over). An opaque material
  /// draws in the opaque pass.
  normal,

  /// Adds its color, so it only brightens what is behind (fire, sparks,
  /// glows, light shafts).
  additive,

  /// Multiplies what is behind by its color, so it only darkens (stains,
  /// fake shadows, tinted glass).
  multiply,

  /// Brightens what is behind by the inverse of its color, more softly than
  /// [additive] and never past white. Meant for colors between 0 and 1; a
  /// brighter source darkens instead.
  screen,

  /// Subtracts its color from what is behind.
  subtract,
}

/// The blend state [blending] stands for, or null for
/// [MaterialBlending.normal].
@internal
MaterialBlendState? blendStateFor(MaterialBlending blending) =>
    switch (blending) {
      MaterialBlending.normal => null,
      MaterialBlending.additive => MaterialBlendState.additive,
      MaterialBlending.multiply => MaterialBlendState.multiply,
      MaterialBlending.screen => MaterialBlendState.screen,
      MaterialBlending.subtract => MaterialBlendState.subtract,
    };

/// The fixed-function blend that draws [blending] over premultiplied color.
@internal
gpu.ColorBlendEquation blendEquationFor(MaterialBlending blending) =>
    _equations[blending.index];

final List<gpu.ColorBlendEquation> _equations = [
  for (final blending in MaterialBlending.values) _equation(blending),
];

gpu.ColorBlendEquation _equation(MaterialBlending blending) =>
    switch (blending) {
      // Alpha composites like color, so coverage accumulates.
      MaterialBlending.normal => _blend(
        gpu.BlendOperation.add,
        gpu.BlendFactor.one,
        gpu.BlendFactor.oneMinusSourceAlpha,
        keepDestinationAlpha: false,
      ),
      MaterialBlending.additive => _blend(
        gpu.BlendOperation.add,
        gpu.BlendFactor.one,
        gpu.BlendFactor.one,
      ),
      // src * dst + dst * (1 - alpha): the color where opaque, nothing
      // where transparent.
      MaterialBlending.multiply => _blend(
        gpu.BlendOperation.add,
        gpu.BlendFactor.destinationColor,
        gpu.BlendFactor.oneMinusSourceAlpha,
      ),
      MaterialBlending.screen => _blend(
        gpu.BlendOperation.add,
        gpu.BlendFactor.one,
        gpu.BlendFactor.oneMinusSourceColor,
      ),
      MaterialBlending.subtract => _blend(
        gpu.BlendOperation.reverseSubtract,
        gpu.BlendFactor.one,
        gpu.BlendFactor.one,
      ),
    };

gpu.ColorBlendEquation _blend(
  gpu.BlendOperation operation,
  gpu.BlendFactor source,
  gpu.BlendFactor destination, {
  bool keepDestinationAlpha = true,
}) => gpu.ColorBlendEquation(
  colorBlendOperation: operation,
  sourceColorBlendFactor: source,
  destinationColorBlendFactor: destination,
  alphaBlendOperation: gpu.BlendOperation.add,
  sourceAlphaBlendFactor: keepDestinationAlpha
      ? gpu.BlendFactor.zero
      : gpu.BlendFactor.one,
  destinationAlphaBlendFactor: keepDestinationAlpha
      ? gpu.BlendFactor.one
      : gpu.BlendFactor.oneMinusSourceAlpha,
);
