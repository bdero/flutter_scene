import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/points/points_shaders.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';

/// The material for `SplatGeometry`: evaluates the Gaussian falloff over
/// each footprint and outputs linear HDR premultiplied alpha.
///
/// Splats are always translucent (drawn depth-sorted in the renderer's
/// translucent phase, skipping the shadow and depth passes) and unlit; the
/// captured colors already bake in the capture's lighting. All tuning knobs
/// (opacity, tint, footprint scale, SH degree) live on the geometry, which
/// owns the per-splat data.
/// {@category Materials}
class SplatMaterial extends Material {
  /// Creates a [SplatMaterial] wrapping the `SplatsFragment` shader from
  /// [baseShaderLibrary].
  SplatMaterial() {
    setFragmentShaderName('SplatsFragment');
  }

  // Splats always blend and never write depth or cast shadows.
  @override
  bool isOpaque() => false;

  /// The opacity a splat needs at a pixel to count as the surface there, in
  /// the object mask and in picking.
  double maskCoverage = 0.25;

  gpu.Shader? _maskShader;

  // The mask fragment is in the points bundle, which loads on first use.
  // Until it arrives a splat set masks its whole footprint quads.
  @override
  gpu.Shader? get objectMaskShader {
    final cached = _maskShader;
    if (cached != null) return cached;
    if (!pointsShadersReady()) return null;
    return _maskShader = loadedPointsShaderLibrary?['SplatsMaskFragment'];
  }

  @override
  bool get masksElements => true;

  @override
  void bindObjectMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    ElementIdBytes? elementIds,
  }) {
    final info = _maskInfoScratch
      ..[0] = maskCoverage
      ..[1] = switch (elementIds) {
        ElementIdBytes.high => 1.0,
        ElementIdBytes.low => 2.0,
        null => 0.0,
      };
    pass.bindUniform(
      shader.cachedUniformSlot('SplatMaskInfo'),
      transientsBuffer.emplace(scratchBytesOf(info)),
    );
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    // A screen-space footprint has no meaningful winding; cull nothing.
    pass.setCullMode(gpu.CullMode.none);
    // The fragment stage reads only varyings; there are no material
    // uniforms to bind.
  }
}

// Shared by every bind; emplace copies it out.
final Float32List _maskInfoScratch = Float32List(4);
