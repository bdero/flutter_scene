import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../generated_assets/material_features.dart';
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

/// The whole repeat nearest [near] along one axis, at [scale] repeats a
/// unit, which a world space mapping measures from.
@visibleForTesting
double triplanarOrigin(double near, double scale) =>
    scale > 0.0 ? (near * scale).roundToDouble() / scale : 0.0;

final Float32List _triplanarInfoScratch = Float32List(28);
final ByteData _triplanarInfoBytes = ByteData.sublistView(
  _triplanarInfoScratch,
);

/// Packs and binds the `TriplanarInfo` block (see
/// `shaders/material_slots.glsl`) on [shader], when it declares one.
///
/// The mapping is in world space, measured from the whole repeat nearest
/// [near] (the pass's camera), so the coordinates stay small however far the
/// camera is from the world's origin. Moving the origin by whole repeats
/// leaves every texel where it was.
// TODO(triplanar-object-space): map in the mesh's own space, so the texture
// follows a mesh that moves, an instance, and a skinned mesh's rest pose.
// The fragment stage needs the rest-pose position and normal for that, from
// vertex variants that write them into the UV and tangent varyings a
// triplanar surface leaves unused (no new varying), and the bent normal then
// returns to world space through the two positions' screen derivatives. A
// matrix bound per draw is not enough: merged batches share one bind, and a
// skinned mesh would swim.
@internal
void bindTriplanarInfo(
  gpu.RenderPass pass,
  gpu.Shader shader,
  TransientWriter transientsBuffer, {
  required double scale,
  required double sharpness,
  Vector3? near,
}) {
  final slot = shader.cachedUniformSlot('TriplanarInfo');
  if (slot.sizeInBytes == null) return;
  double origin(double value) => triplanarOrigin(value, scale);
  _triplanarInfoScratch
    ..fillRange(0, 24, 0.0)
    // The identity, as the rows of the position and the normal matrices,
    // with the origin taken off the position.
    ..[0] = 1.0
    ..[3] = near == null ? 0.0 : -origin(near.x)
    ..[5] = 1.0
    ..[7] = near == null ? 0.0 : -origin(near.y)
    ..[10] = 1.0
    ..[11] = near == null ? 0.0 : -origin(near.z)
    ..[12] = 1.0
    ..[17] = 1.0
    ..[22] = 1.0
    ..[24] = scale
    ..[25] = sharpness
    ..[26] = 0.0
    ..[27] = 0.0;
  pass.bindUniform(slot, transientsBuffer.emplace(_triplanarInfoBytes));
}
