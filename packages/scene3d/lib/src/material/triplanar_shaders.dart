import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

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

final Float32List _triplanarInfoScratch = Float32List(28);
final ByteData _triplanarInfoBytes = ByteData.sublistView(
  _triplanarInfoScratch,
);

/// Packs and binds the `TriplanarInfo` block (see
/// `shaders/material_slots.glsl`) on [shader], when it declares one.
///
/// The mapping is in world space.
// TODO(triplanar-object-space): map in the drawn node's space, so the
// texture follows a mesh that moves. The block already takes the matrices.
// What is missing is the draw's transform at every bind (the lit draw, the
// coverage pre-draw, the depth prepass and shadow maps), and keeping draws
// that need it out of merged batches, which share one bind.
@internal
void bindTriplanarInfo(
  gpu.RenderPass pass,
  gpu.Shader shader,
  TransientWriter transientsBuffer, {
  required double scale,
  required double sharpness,
}) {
  final slot = shader.cachedUniformSlot('TriplanarInfo');
  if (slot.sizeInBytes == null) return;
  _triplanarInfoScratch
    ..fillRange(0, 24, 0.0)
    // The identity, as the rows of the position and the normal matrices.
    ..[0] = 1.0
    ..[5] = 1.0
    ..[10] = 1.0
    ..[12] = 1.0
    ..[17] = 1.0
    ..[22] = 1.0
    ..[24] = scale
    ..[25] = sharpness
    ..[26] = 0.0
    ..[27] = 0.0;
  pass.bindUniform(slot, transientsBuffer.emplace(_triplanarInfoBytes));
}
