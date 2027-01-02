import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// Blend equation operator combining source and destination color or alpha.
///
/// Use with [MaterialBlendState] and [Material.blendState].
/// {@category Materials}
enum MaterialBlendOperation {
  /// `src * srcFactor + dst * dstFactor`.
  add,

  /// `src * srcFactor - dst * dstFactor`.
  subtract,

  /// `dst * dstFactor - src * srcFactor`.
  reverseSubtract,

  /// Component-wise minimum of source and destination.
  ///
  /// Hardware-accelerated on WebGL2 and WebGPU. On native backends without
  /// hardware min/max blend ops, `.fmat` `blending: min` emulates per-pixel
  /// against the pre-batch scene snapshot (overlapping fragments inside one
  /// instanced or double-sided draw keep the last writer), while non-`.fmat`
  /// materials fall back to [add] with a warning.
  min,

  /// Component-wise maximum of source and destination.
  ///
  /// Hardware-accelerated on WebGL2 and WebGPU. On native backends without
  /// hardware min/max blend ops, `.fmat` `blending: max` emulates per-pixel
  /// against the pre-batch scene snapshot (overlapping fragments inside one
  /// instanced or double-sided draw keep the last writer), while non-`.fmat`
  /// materials fall back to [add] with a warning.
  max,
}

/// Blend weight factor multiplying source or destination color/alpha.
///
/// Use with [MaterialBlendState] and [Material.blendState].
/// {@category Materials}
enum MaterialBlendFactor {
  /// `0`.
  zero,

  /// `1`.
  one,

  /// Source RGB (or alpha for alpha channel).
  sourceColor,

  /// `1 - sourceColor`.
  oneMinusSourceColor,

  /// Source alpha.
  sourceAlpha,

  /// `1 - sourceAlpha`.
  oneMinusSourceAlpha,

  /// Destination RGB (or alpha for alpha channel).
  destinationColor,

  /// `1 - destinationColor`.
  oneMinusDestinationColor,

  /// Destination alpha.
  destinationAlpha,

  /// `1 - destinationAlpha`.
  oneMinusDestinationAlpha,

  /// `min(sourceAlpha, 1 - destinationAlpha)` for RGB, `1` for alpha.
  sourceAlphaSaturated;

  /// Converts to the internal GPU blend factor.
  @internal
  gpu.BlendFactor toGpuBlendFactor() => switch (this) {
    MaterialBlendFactor.zero => gpu.BlendFactor.zero,
    MaterialBlendFactor.one => gpu.BlendFactor.one,
    MaterialBlendFactor.sourceColor => gpu.BlendFactor.sourceColor,
    MaterialBlendFactor.oneMinusSourceColor =>
      gpu.BlendFactor.oneMinusSourceColor,
    MaterialBlendFactor.sourceAlpha => gpu.BlendFactor.sourceAlpha,
    MaterialBlendFactor.oneMinusSourceAlpha =>
      gpu.BlendFactor.oneMinusSourceAlpha,
    MaterialBlendFactor.destinationColor => gpu.BlendFactor.destinationColor,
    MaterialBlendFactor.oneMinusDestinationColor =>
      gpu.BlendFactor.oneMinusDestinationColor,
    MaterialBlendFactor.destinationAlpha => gpu.BlendFactor.destinationAlpha,
    MaterialBlendFactor.oneMinusDestinationAlpha =>
      gpu.BlendFactor.oneMinusDestinationAlpha,
    MaterialBlendFactor.sourceAlphaSaturated =>
      gpu.BlendFactor.sourceAlphaSaturated,
  };
}

/// Per-material color and alpha blend equation for translucent draws.
///
/// Assign to [Material.blendState] to override the default premultiplied
/// source-over blending on any translucent material, or choose one of the
/// named presets ([premultiplied], [straightAlpha], [additive], [multiply],
/// [screen], [subtract], [min], [max]).
/// {@category Materials}
class MaterialBlendState {
  /// Creates a custom blend state.
  const MaterialBlendState({
    this.colorOperation = MaterialBlendOperation.add,
    this.alphaOperation = MaterialBlendOperation.add,
    this.sourceColorFactor = MaterialBlendFactor.one,
    this.destinationColorFactor = MaterialBlendFactor.oneMinusSourceAlpha,
    this.sourceAlphaFactor = MaterialBlendFactor.one,
    this.destinationAlphaFactor = MaterialBlendFactor.oneMinusSourceAlpha,
  });

  /// Default premultiplied source-over blending (`src + dst * (1 - srcA)`).
  static const MaterialBlendState premultiplied = MaterialBlendState();

  /// Straight-alpha source-over blending (`src * srcA + dst * (1 - srcA)`).
  ///
  /// Engine materials output premultiplied color, so prefer [premultiplied]
  /// unless a custom shader explicitly outputs un-premultiplied RGB.
  static const MaterialBlendState straightAlpha = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.sourceAlpha,
    destinationColorFactor: MaterialBlendFactor.oneMinusSourceAlpha,
    sourceAlphaFactor: MaterialBlendFactor.one,
    destinationAlphaFactor: MaterialBlendFactor.oneMinusSourceAlpha,
  );

  /// Additive blending (`src + dst`, destination alpha preserved).
  static const MaterialBlendState additive = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.one,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Premultiplied multiply blending (`dst * (src + (1 - srcA))`).
  static const MaterialBlendState multiply = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.destinationColor,
    destinationColorFactor: MaterialBlendFactor.oneMinusSourceAlpha,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Screen blending (`src + dst * (1 - src)`, destination alpha preserved).
  /// Meant for colors between 0 and 1.
  static const MaterialBlendState screen = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.oneMinusSourceColor,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Subtractive darkening (`dst - src`, destination alpha preserved).
  static const MaterialBlendState subtract = MaterialBlendState(
    colorOperation: MaterialBlendOperation.reverseSubtract,
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.one,
    alphaOperation: MaterialBlendOperation.add,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Adds color and alpha alike, for the sums an order-independent layer
  /// accumulates.
  @internal
  static const MaterialBlendState accumulate = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.one,
    sourceAlphaFactor: MaterialBlendFactor.one,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Scales what is there by one minus the source alpha, in every channel.
  @internal
  static const MaterialBlendState reveal = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.zero,
    destinationColorFactor: MaterialBlendFactor.oneMinusSourceAlpha,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.oneMinusSourceAlpha,
  );

  /// Leaves what is there untouched, for a draw that writes depth alone.
  @internal
  static const MaterialBlendState keepDestination = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.zero,
    destinationColorFactor: MaterialBlendFactor.one,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Component-wise minimum (`min(src, dst)`, destination alpha preserved).
  static const MaterialBlendState min = MaterialBlendState(
    colorOperation: MaterialBlendOperation.min,
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.one,
    alphaOperation: MaterialBlendOperation.add,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Component-wise maximum (`max(src, dst)`, destination alpha preserved).
  static const MaterialBlendState max = MaterialBlendState(
    colorOperation: MaterialBlendOperation.max,
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.one,
    alphaOperation: MaterialBlendOperation.add,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  /// Blend operator for RGB channels.
  final MaterialBlendOperation colorOperation;

  /// Blend operator for the alpha channel.
  final MaterialBlendOperation alphaOperation;

  /// Source weight for RGB channels.
  final MaterialBlendFactor sourceColorFactor;

  /// Destination weight for RGB channels.
  final MaterialBlendFactor destinationColorFactor;

  /// Source weight for the alpha channel.
  final MaterialBlendFactor sourceAlphaFactor;

  /// Destination weight for the alpha channel.
  final MaterialBlendFactor destinationAlphaFactor;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MaterialBlendState &&
          colorOperation == other.colorOperation &&
          alphaOperation == other.alphaOperation &&
          sourceColorFactor == other.sourceColorFactor &&
          destinationColorFactor == other.destinationColorFactor &&
          sourceAlphaFactor == other.sourceAlphaFactor &&
          destinationAlphaFactor == other.destinationAlphaFactor;

  @override
  int get hashCode => Object.hash(
    colorOperation,
    alphaOperation,
    sourceColorFactor,
    destinationColorFactor,
    sourceAlphaFactor,
    destinationAlphaFactor,
  );
}
