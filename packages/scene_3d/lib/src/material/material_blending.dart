import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/blend_state.dart';

/// How a material's color combines with what is already drawn behind it.
///
/// Shaders output premultiplied color, so in every mode a pixel's alpha
/// scales how much it contributes, and a fully transparent pixel leaves what
/// is behind it alone. Every mode but [normal] draws in the translucent
/// pass, even on a material that is otherwise opaque. [additive],
/// [multiply], [screen] and [subtract] draw back to front without writing
/// depth and leave the alpha of what is behind unchanged, while
/// [orderIndependent] and [depthPrepass] cover like [normal] and differ in
/// how surfaces that overlap are resolved.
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

  /// Covers what is behind by its alpha, as [normal] does, while surfaces in
  /// this mode combine with each other the same way in whatever order they
  /// draw. Panes that cross, interlock, or sit inside one another blend
  /// without the seams and popping that sorting whole objects leaves.
  ///
  /// The surfaces at a pixel show their alpha-weighted average color, at the
  /// coverage they reach together, so one surface alone matches [normal]
  /// exactly and several lose the cue of which is in front. They draw twice,
  /// and lie over every sorted translucent surface as one layer. A material
  /// that reads the scene color behind it, a [blendState], and a view with
  /// no depth buffer draw as [normal]. In 2D this is [normal].
  // TODO(oit-depth-weights): weigh each surface by its depth, and fold the
  // two draws into one, once a material's output can be scaled for the layer.
  orderIndependent,

  /// Covers what is behind by its alpha, as [normal] does, after first
  /// writing the mesh's own depth, so only its nearest layer blends. A mesh
  /// that overlaps itself (hair, foliage, a character fading out) then never
  /// shows its own far side through its near one, whatever order its
  /// triangles are in.
  ///
  /// The depth draw honors the material's alpha cutoff where it has one
  /// (`AlphaMode.blend` with `alphaCutoff` on the built-in materials), so the
  /// clear parts of a texture leave no depth behind. What is drawn after the
  /// mesh and lies behind it is hidden by that depth. In 2D this is [normal].
  depthPrepass,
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
      MaterialBlending.orderIndependent => null,
      MaterialBlending.depthPrepass => null,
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
      MaterialBlending.normal ||
      MaterialBlending.orderIndependent ||
      MaterialBlending.depthPrepass => _blend(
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
