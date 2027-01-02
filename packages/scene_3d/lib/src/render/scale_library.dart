/// The engine's large-scene library: the batcher of still meshes and the
/// occlusion culling of a view's passes. Loaded through [SceneScale], which
/// is the only thing that imports it, and only as a deferred library.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/light.dart' show ShadowCastingMode;
import 'package:scene_3d/src/render/clip_state.dart';
import 'package:scene_3d/src/render/occluder_polygons.dart';
import 'package:scene_3d/src/render/occlusion_buffer.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/scene_scale.dart';
import 'package:scene_3d/src/render/static_batch.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Sets [SceneScale]'s hooks to this library's functions.
void installSceneScale() {
  SceneScale.updateBatches = _updateBatches;
  SceneScale.dissolveBatch = _dissolveBatch;
  SceneScale.beginOcclusion = _beginOcclusion;
}

/// What this library keeps for one render scene.
final class SceneScaleState {
  SceneScaleState(RenderScene scene) : batcher = StaticBatcher(scene);

  /// The scene's batcher.
  final StaticBatcher batcher;

  /// The view's occluders.
  final OcclusionBuffer buffer = OcclusionBuffer();

  // Frames left to sit out after occluders hid next to nothing, and how many
  // to sit out the next time, so a view with a floor and open sky stops
  // paying for the question.
  int idleFrames = 0;
  int backoff = 1;
}

/// The state kept for [scene], made on first use.
SceneScaleState sceneScaleStateOf(RenderScene scene) =>
    (scene.scaleState ??= SceneScaleState(scene)) as SceneScaleState;

void _updateBatches(RenderScene scene, bool paused) =>
    sceneScaleStateOf(scene).batcher.update(paused: paused);

void _dissolveBatch(RenderScene scene, StaticBatch batch) =>
    sceneScaleStateOf(scene).batcher.dissolve(batch);

final Float32List _occluderCorners = Float32List(12);
// Occluder polygons drawn for one view, which bounds the CPU cost.
const int _maxOccluderPolygons = 256;
// An occluder must be at least this wide for its distance to be drawn, a
// radius a quarter of how far off it is.
const double _minOccluderSize = 0.25;
// Occluders covering less of the image than this are not worth asking.
const double _minOcclusionCoverage = 0.05;

double _radiusOf(RenderItem item) {
  final bounds = item.worldBounds!;
  return bounds.max.distanceTo(bounds.min) * 0.5;
}

// Draws the large opaque meshes in front of [eye] into the scene's occlusion
// buffer for a perspective view with [viewProjection] and [frustum], and
// sets the scene's occlusion test to it. Items outside [layerMask] are not
// drawn by the view, so they hide nothing.
void _beginOcclusion(
  RenderScene scene,
  Matrix4 viewProjection,
  Frustum frustum,
  Vector3 eye,
  int layerMask,
) {
  if (!SceneScale.occlusion) return;
  final state = sceneScaleStateOf(scene);
  // What the last frame's occluders were worth decides this frame's.
  if (scene.occlusionAsked > 0) {
    if (scene.occlusionHid * 20 < scene.occlusionAsked) {
      state.idleFrames = state.backoff;
      if (state.backoff < 64) state.backoff *= 2;
    } else {
      state.backoff = 1;
    }
    scene.occlusionAsked = 0;
    scene.occlusionHid = 0;
  }
  if (state.idleFrames > 0) {
    state.idleFrames--;
    return;
  }
  final m = viewProjection.storage;
  // An orthographic view has no depth in clip w to compare.
  if (m[3] == 0 && m[7] == 0 && m[11] == 0) return;
  final buffer = state.buffer..begin(viewProjection);
  final clip = FrameClip.current;
  var polygons = 0;
  void consider(RenderItem item) {
    if (polygons >= _maxOccluderPolygons) return;
    final batch = item.batchOf;
    if (batch != null) {
      // A batch keeps no readable copy, but the meshes it stands in for
      // do. They are looked at largest first, down to the first that is
      // too small from anywhere in the batch's bounds.
      final bounds = item.worldBounds!;
      final dx = eye.x < bounds.min.x
          ? bounds.min.x - eye.x
          : (eye.x > bounds.max.x ? eye.x - bounds.max.x : 0.0);
      final dy = eye.y < bounds.min.y
          ? bounds.min.y - eye.y
          : (eye.y > bounds.max.y ? eye.y - bounds.max.y : 0.0);
      final dz = eye.z < bounds.min.z
          ? bounds.min.z - eye.z
          : (eye.z > bounds.max.z ? eye.z - bounds.max.z : 0.0);
      final nearest = math.sqrt(dx * dx + dy * dy + dz * dz);
      final members = batch.largestFirst ??= List.of(batch.members)
        ..sort((a, b) => _radiusOf(b).compareTo(_radiusOf(a)));
      final radii = batch.radii ??= Float32List.fromList([
        for (final member in members) _radiusOf(member),
      ]);
      for (var i = 0; i < members.length; i++) {
        final radius = radii[i];
        if (radius < _minOccluderSize * nearest) break;
        final member = members[i];
        final box = member.worldBounds!;
        final cx = (box.min.x + box.max.x) * 0.5 - eye.x;
        final cy = (box.min.y + box.max.y) * 0.5 - eye.y;
        final cz = (box.min.z + box.max.z) * 0.5 - eye.z;
        final limit = radius / _minOccluderSize;
        if (cx * cx + cy * cy + cz * cz <= limit * limit) consider(member);
      }
      return;
    }
    final material = item.material;
    final geometry = item.geometry;
    if (!item.visible ||
        !item.primitiveVisible ||
        item.shadowCastingMode == ShadowCastingMode.shadowsOnly ||
        (item.layers & layerMask) == 0 ||
        item.lod != null ||
        item.instanceTransforms != null ||
        item.jointsTexture != null ||
        item.morphWeights != null ||
        item.drawSource?.drawSelector != null ||
        !material.drawsOpaque ||
        material.drawsNothing ||
        material.depthAlphaMasked ||
        material.coverageSurfaceShader != null ||
        material.overridesDepth ||
        material.displayReferred ||
        clip.clips(material) ||
        geometry.vertexSpace != VertexSpace.model ||
        material.vertexShaderForGeometry(geometry) != null) {
      return;
    }
    final source = OccluderPolygons.of(geometry);
    if (source == null) return;
    final cull = material.renderCullMode;
    final world = item.worldTransform.storage;
    final flipped = item.windingFlipped;
    final local = source.positions;
    final out = _occluderCorners;
    for (var p = 0; p < source.count; p++) {
      final o = p * 12;
      for (var c = 0; c < 4; c++) {
        final x = local[o + c * 3];
        final y = local[o + c * 3 + 1];
        final z = local[o + c * 3 + 2];
        out[c * 3] = world[0] * x + world[4] * y + world[8] * z + world[12];
        out[c * 3 + 1] = world[1] * x + world[5] * y + world[9] * z + world[13];
        out[c * 3 + 2] =
            world[2] * x + world[6] * y + world[10] * z + world[14];
      }
      if (cull != gpu.CullMode.none) {
        // A face the material culls from here is not drawn, so it hides
        // nothing. Counter-clockwise corners face along their normal.
        final ux = out[3] - out[0], uy = out[4] - out[1], uz = out[5] - out[2];
        final vx = out[6] - out[0], vy = out[7] - out[1], vz = out[8] - out[2];
        final nx = uy * vz - uz * vy;
        final ny = uz * vx - ux * vz;
        final nz = ux * vy - uy * vx;
        final toward =
            nx * (eye.x - out[0]) +
            ny * (eye.y - out[1]) +
            nz * (eye.z - out[2]);
        final front = flipped ? toward < 0 : toward > 0;
        if (front != (cull == gpu.CullMode.backFace)) continue;
      }
      final triangle =
          out[9] == out[6] && out[10] == out[7] && out[11] == out[8];
      buffer.addPolygon(out, 0, triangle ? 3 : 4);
      polygons++;
    }
  }

  scene.visitLarge(eye, _minOccluderSize, consider);
  if (buffer.coverage < _minOcclusionCoverage) return;
  buffer.serve(frustum);
  scene.occlusionHides = buffer.hides;
  scene.occlusionServes = buffer.serves;
}
