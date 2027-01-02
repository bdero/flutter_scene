import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../generated_assets/material_features.dart';
import '../generated_assets/standard_entries.dart' show RestPoseVertex;
import '../geometry/geometry.dart';
import '../render/frame_transients.dart';
import '../render/uniform_slots.dart';
import 'on_demand_shader_bundle.dart';
import 'surface_layout.dart';

/// A triplanar-bundle entry every build contains, used to tell a bundle this
/// engine can read from one it cannot.
@visibleForTesting
const String triplanarBundleProbeName = 'StandardTriplanarFragment';

/// The bundle that holds the triplanar mapping entries.
@internal
final OnDemandShaderBundle triplanarShaderBundle = OnDemandShaderBundle(
  id: 'triplanar',
  feature: MaterialFeature.triplanar,
  entryPrefixes: [
    SurfaceLayout.triplanar.standardPrefix,
    SurfaceLayout.triplanar.suffix,
  ],
  probeEntry: triplanarBundleProbeName,
  shaders: 'triplanar mapping shaders',
  fallback: 'with their mesh UVs',
);

/// The vertex shader that passes [geometry]'s rest pose to a triplanar
/// surface mapped in the mesh's own space, or null when the bundle has not
/// loaded or the geometry builds its vertices in a shader of its own.
@internal
gpu.Shader? triplanarRestPoseVertexShader(Geometry geometry) {
  final morphed = geometry.usesGpuMorphing;
  final kind = switch (geometry.materialVertexVariant) {
    'unskinned' =>
      morphed ? RestPoseVertex.morphedUnskinned : RestPoseVertex.unskinned,
    'skinned' =>
      morphed ? RestPoseVertex.morphedSkinned : RestPoseVertex.skinned,
    _ => null,
  };
  if (kind == null) return null;
  return triplanarShaderBundle.library?[kind.entryName(
    SurfaceLayout.triplanar.suffix,
  )];
}

final ByteData _zeroKeepAlive = ByteData(16);

/// Binds what a [triplanarRestPoseVertexShader] reads besides the geometry's
/// own blocks, the zero it keeps its unread attributes alive with.
@internal
void bindTriplanarVertexStage(
  gpu.RenderPass pass,
  gpu.Shader vertexShader,
  TransientWriter transientsBuffer,
) {
  final slot = vertexShader.cachedUniformSlot('VertexKeepAlive');
  if (slot.sizeInBytes == null) return;
  pass.bindUniform(slot, transientsBuffer.emplace(_zeroKeepAlive));
}

/// The whole repeat nearest [near] along one axis, at [scale] repeats a
/// unit, which a world space mapping measures from.
@visibleForTesting
double triplanarOrigin(double near, double scale) =>
    scale > 0.0 ? (near * scale).roundToDouble() / scale : 0.0;

final Float32List _triplanarInfoScratch = Float32List(8);
final ByteData _triplanarInfoBytes = ByteData.sublistView(
  _triplanarInfoScratch,
);

/// Packs and binds the `TriplanarInfo` block (see
/// `shaders/material_slots.glsl`) on [shader], when it declares one.
///
/// A world space mapping is measured from the whole repeat nearest [near]
/// (the pass's camera), so the coordinates stay small however far the camera
/// is from the world's origin. Moving the origin by whole repeats leaves
/// every texel where it was. With [objectSpace] the mapping reads the rest
/// pose the draw's vertex stage passes (see [triplanarRestPoseVertexShader]),
/// and nothing here depends on the draw.
@internal
void bindTriplanarInfo(
  gpu.RenderPass pass,
  gpu.Shader shader,
  TransientWriter transientsBuffer, {
  required double scale,
  required double sharpness,
  required bool objectSpace,
  Vector3? near,
}) {
  final slot = shader.cachedUniformSlot('TriplanarInfo');
  if (slot.sizeInBytes == null) return;
  _triplanarInfoScratch
    ..[0] = near == null ? 0.0 : triplanarOrigin(near.x, scale)
    ..[1] = near == null ? 0.0 : triplanarOrigin(near.y, scale)
    ..[2] = near == null ? 0.0 : triplanarOrigin(near.z, scale)
    ..[3] = 0.0
    ..[4] = scale
    ..[5] = sharpness
    ..[6] = objectSpace ? 1.0 : 0.0
    ..[7] = 0.0;
  pass.bindUniform(slot, transientsBuffer.emplace(_triplanarInfoBytes));
}
