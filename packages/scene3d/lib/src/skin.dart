import 'dart:math';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/geometry/joint_palette.dart';
import 'package:scene3d/src/node.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

int _getNextPowerOfTwoSize(int x) {
  if (x == 0) {
    return 1;
  }

  --x;

  x |= x >> 1;
  x |= x >> 2;
  x |= x >> 4;
  x |= x >> 8;
  x |= x >> 16;

  return x + 1;
}

/// The edge length of the square joints texture holding [jointCount] matrices.
///
/// One matrix spans four consecutive texels, and the vertex shader reads all
/// four from the same row, so the edge must be a multiple of four; the next
/// power of two at or above 4 satisfies both that and GPU sizing.
int _jointsTextureEdge(int jointCount) {
  // 1 matrix = 16 floats, 1 texel = 4 floats, so 4 texels per joint.
  final int requiredTexels = jointCount * 4;
  return max(4, _getNextPowerOfTwoSize(sqrt(requiredTexels).ceil()));
}

/// A skeletal binding used by skinned meshes for animation.
///
/// A `Skin` pairs an ordered list of [joints] (scene-graph [Node]s acting as
/// bones) with the [inverseBindMatrices] that transform a mesh from model
/// space into each joint's rest-pose local space. The vertex shader
/// combines these with the joints' current transforms to deform the mesh.
///
/// `Skin` instances are usually populated by an importer rather than
/// constructed directly. They are attached to the mesh-bearing [Node] via
/// [Node.skin].
/// {@category Geometry}
base class Skin {
  /// The bone nodes referenced by this skin, in shader-binding order.
  ///
  /// Entries may be `null` when [Node.clone] is unable to relocate a joint
  /// in the cloned subtree; the renderer treats null joints as identity
  /// transforms.
  final List<Node?> joints = [];

  /// The inverse bind matrix for each joint, transforming a vertex from
  /// model space into the joint's rest-pose local space.
  ///
  /// Parallel to [joints]: `inverseBindMatrices[i]` corresponds to
  /// `joints[i]`.
  final List<Matrix4> inverseBindMatrices = [];

  /// Ring of joints textures reused across frames by [getJointsTexture].
  ///
  /// Each frame writes the next slot so the GPU is never handed a texture
  /// it may still be sampling from a recent frame. The ring is allocated
  /// lazily and dropped if the joint count (and therefore the texture
  /// size) ever changes.
  static const int _jointsTextureRingSize = 3;
  final List<gpu.Texture?> _jointsTextureRing = List<gpu.Texture?>.filled(
    _jointsTextureRingSize,
    null,
  );
  int _jointsTextureRingCursor = 0;
  int _jointsTextureDimension = 0;

  // Whether the current slot holds matrices that are not uploaded yet, and
  // the reused staging floats they sit in.
  bool _uploadPending = false;
  Float32List? _jointMatrixFloats;

  // Host-visible joints textures used by sub-frame samples. Each sample in a
  // frame needs its own texture object because command encoding defers GPU
  // sampling until the frame submits. Slots are reused once they are three
  // frames old, matching the normal ring's in-flight spacing.
  final List<_SubframeJointsSlot> _subframeJointsTextures = [];

  // The matrices of the last drawn frame and of the one before it, for the
  // velocity pass's palettes; see [commitJointMatrices].
  Float32List? _drawnFloats;
  Float32List? _previousFloats;
  bool _committed = false;

  // Bumped whenever the current or previous matrices change, so a packed
  // palette is reused across a frame's passes and repacked after.
  int _matricesVersion = 0;
  final Map<Object, _PackedPalette> _palettes = {};
  final Map<Object, _PackedPalette> _previousPalettes = {};

  // Makes sure the matrix staging buffer and joints texture dimension match
  // the skin's joint count, dropping caches if the size changed.
  void _ensureJointTextureStorage(int dimensionSize) {
    // Drop the ring if the texture size changed (joint count is fixed
    // after construction, so this normally never triggers).
    if (dimensionSize != _jointsTextureDimension) {
      _jointsTextureRing.fillRange(0, _jointsTextureRing.length, null);
      _jointsTextureDimension = dimensionSize;
      _jointMatrixFloats = null;
      _drawnFloats = null;
      _previousFloats = null;
      _palettes.clear();
      _previousPalettes.clear();
      _subframeJointsTextures.clear();
      _uploadPending = false;
    }

    // 64 bytes per matrix. 4 bytes per pixel.
    final floatCount = dimensionSize * dimensionSize * 4;
    var jointMatrixFloats = _jointMatrixFloats;
    if (jointMatrixFloats == null) {
      jointMatrixFloats = _jointMatrixFloats = Float32List(floatCount);
      // Identity in every slot; a null joint keeps it.
      for (int i = 0; i < floatCount; i += 16) {
        jointMatrixFloats[i] = 1.0;
        jointMatrixFloats[i + 5] = 1.0;
        jointMatrixFloats[i + 10] = 1.0;
        jointMatrixFloats[i + 15] = 1.0;
      }
    }
  }

  // Writes every joint's global transform times its inverse bind matrix into
  // the current staging buffer.
  void _writeJointMatrices(Float32List jointMatrixFloats) {
    for (int jointIndex = 0; jointIndex < joints.length; jointIndex++) {
      final Node? joint = joints[jointIndex];
      // A null joint (Node.clone couldn't relocate it) keeps the
      // pre-initialized identity slot.
      if (joint == null) continue;

      // glTF skinning: the joint matrix is the joint's full global
      // transform times its inverse bind matrix. globalTransform walks
      // every ancestor, so transforms on non-joint nodes between the
      // joints and the scene root (e.g. a skeleton root carrying the
      // model's Z-up-to-Y-up correction) are included. The inverse bind
      // matrix takes a vertex from model space into the joint's rest-pose
      // space; the global transform then places it by the joint's current
      // pose.
      //
      // The shader applies this matrix directly, so the mesh node's own
      // transform must not be applied again -- SkinnedGeometry.bind
      // passes an identity model transform.
      _multiplyInto(
        jointMatrixFloats,
        jointIndex * 16,
        joint.globalTransform.storage,
        inverseBindMatrices[jointIndex].storage,
      );
    }
  }

  /// Computes the joint matrices for the current frame into the next ring
  /// slot and returns that slot's square `RGBA32F` GPU texture. The upload
  /// waits for [flushJointsUpload], so a frame that draws nothing (one that
  /// re-presents its previous image) never pays for it.
  ///
  /// Each joint occupies four texels (one matrix). The texture's edge
  /// length is rounded up to the next power of two, with a floor of four so
  /// a matrix never straddles a row; unused slots are initialized to identity.
  ///
  /// The companion [getTextureWidth] returns the same edge length so the
  /// vertex shader can index into the texture.
  gpu.Texture getJointsTexture() {
    final int dimensionSize = _jointsTextureEdge(joints.length);
    _ensureJointTextureStorage(dimensionSize);

    // Advance to the next ring slot, allocating it on first use. A slot whose
    // upload never ran is reused, so the previous slot stays the last one the
    // GPU was given.
    if (!_uploadPending) {
      _jointsTextureRingCursor =
          (_jointsTextureRingCursor + 1) % _jointsTextureRingSize;
    }
    final gpu.Texture texture = _jointsTextureRing[_jointsTextureRingCursor] ??=
        gpu.gpuContext.createTexture(
          gpu.StorageMode.hostVisible,
          dimensionSize,
          dimensionSize,
          format: gpu.PixelFormat.r32g32b32a32Float,
        );
    _writeJointMatrices(_jointMatrixFloats!);
    _uploadPending = true;
    _committed = false;
    _matricesVersion++;
    return texture;
  }

  /// Computes the joint matrices for a sub-frame sample and uploads them to a
  /// texture owned by that sample, returning the texture.
  ///
  /// [frame] is the engine's frame serial, [session] identifies one
  /// `drawLitSceneSubframes` call, and [sample] identifies the sample within
  /// that call. Each sample gets a distinct texture so earlier samples in the
  /// same frame keep their own pose once the frame submits. The normal joints
  /// ring and the velocity history are left untouched; the caller restores
  /// [captureSubframeState] when sampling finishes.
  @internal
  gpu.Texture getSubframeJointsTexture({
    required int frame,
    required int session,
    required int sample,
  }) {
    final int dimensionSize = _jointsTextureEdge(joints.length);
    _ensureJointTextureStorage(dimensionSize);
    // Several nodes sharing one skin in the same sample reuse the pose
    // already computed for that sample.
    for (final slot in _subframeJointsTextures) {
      if (slot.frame == frame &&
          slot.session == session &&
          slot.sample == sample) {
        return slot.texture;
      }
    }
    _writeJointMatrices(_jointMatrixFloats!);
    _SubframeJointsSlot? reused;
    for (final slot in _subframeJointsTextures) {
      if (slot.frame < 0 || slot.frame <= frame - _jointsTextureRingSize) {
        reused = slot;
        break;
      }
    }
    if (reused == null) {
      final texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        dimensionSize,
        dimensionSize,
        format: gpu.PixelFormat.r32g32b32a32Float,
      );
      reused = _SubframeJointsSlot(texture);
      _subframeJointsTextures.add(reused);
    }
    reused
      ..frame = frame
      ..session = session
      ..sample = sample;
    reused.texture.overwrite(_jointMatrixFloats!.buffer.asByteData());
    _matricesVersion++;
    return reused.texture;
  }

  /// Captures the main frame's joint matrices and palette version before
  /// sub-frame samples overwrite them, so [restoreSubframeState] can put the
  /// main view back.
  @internal
  SkinSubframeState captureSubframeState() => SkinSubframeState._(
    _jointMatrixFloats == null
        ? null
        : Float32List.fromList(_jointMatrixFloats!),
    _matricesVersion,
  );

  /// Restores the matrices captured by [captureSubframeState].
  @internal
  void restoreSubframeState(SkinSubframeState state) {
    _jointMatrixFloats = state._matrices;
    _matricesVersion = state._version;
  }

  /// Records that the frame whose matrices [getJointsTexture] last computed
  /// draws, so the next frame's velocity reads them as its previous pose, and
  /// uploads the joints texture when [uploadTexture]. Without it the texture
  /// uploads only when a draw binds it ([flushJointsUpload]). Called once per
  /// drawn frame.
  @internal
  void commitJointMatrices({required bool uploadTexture}) {
    final current = _jointMatrixFloats;
    if (current == null) return;
    if (!_committed) {
      _committed = true;
      final drawn = _drawnFloats;
      if (drawn == null) {
        _drawnFloats = Float32List.fromList(current);
        _previousFloats = Float32List.fromList(current);
      } else {
        _previousFloats!.setAll(0, drawn);
        drawn.setAll(0, current);
      }
      _matricesVersion++;
    }
    if (uploadTexture) flushJointsUpload();
  }

  /// This frame's matrices (or, with [previous], the last drawn frame's)
  /// packed as a palette of [capacity] joints for a shader that reads joints
  /// from uniform blocks: palette slot `s` holds joint `joints[s]`, or joint
  /// `s` when [joints] is null. Packed once per frame and reused by every
  /// pass, so the list must not be kept past the frame.
  @internal
  Float32List jointPalette(
    Int32List? joints,
    int capacity, {
    bool previous = false,
  }) {
    final current = currentJointMatrices;
    final source = previous ? (_previousFloats ?? current) : current;
    final cache = previous ? _previousPalettes : _palettes;
    final Object key = joints ?? capacity;
    final packed = cache[key] ??= _PackedPalette(Float32List(capacity * 12));
    if (packed.version != _matricesVersion) {
      packed.version = _matricesVersion;
      packJointPalette(source, joints, this.joints.length, packed.floats);
    }
    return packed.floats;
  }

  /// Uploads the matrices the last [getJointsTexture] computed, if they are
  /// not uploaded yet. On Vulkan an upload is a synchronous submit that waits
  /// for the GPU backlog, so the scene runs it only for frames that draw.
  void flushJointsUpload() {
    if (!_uploadPending) return;
    _uploadPending = false;
    _jointsTextureRing[_jointsTextureRingCursor]!.overwrite(
      _jointMatrixFloats!.buffer.asByteData(),
    );
  }

  /// The joint matrices the last [getJointsTexture] computed, 16 floats each
  /// in joint order, padded to the texture's size.
  @internal
  Float32List get currentJointMatrices =>
      _jointMatrixFloats ??
      (throw StateError('getJointsTexture has not computed the matrices.'));

  /// The edge length, in texels, of the joints texture produced by
  /// [getJointsTexture].
  int getTextureWidth() => _jointsTextureEdge(joints.length);

  /// The previous frame's joints texture from the ring, or the current texture
  /// on the first frame.
  gpu.Texture getPreviousJointsTexture() {
    final prevSlot =
        (_jointsTextureRingCursor - 1 + _jointsTextureRingSize) %
        _jointsTextureRingSize;
    return _jointsTextureRing[prevSlot] ??
        _jointsTextureRing[_jointsTextureRingCursor]!;
  }
}

final class _PackedPalette {
  _PackedPalette(this.floats);

  final Float32List floats;
  int version = -1;
}

final class _SubframeJointsSlot {
  _SubframeJointsSlot(this.texture);

  final gpu.Texture texture;
  int frame = -1;
  int session = -1;
  int sample = -1;
}

/// Snapshot of a [Skin]'s staging matrices and palette version captured
/// before sub-frame sampling, restored once the samples are encoded.
@internal
class SkinSubframeState {
  SkinSubframeState._(this._matrices, this._version);

  final Float32List? _matrices;
  final int _version;
}

/// Writes the column-major product [a] * [b] to [out] at [offset].
void _multiplyInto(Float32List out, int offset, Float32List a, Float32List b) {
  final a0 = a[0], a1 = a[1], a2 = a[2], a3 = a[3];
  final a4 = a[4], a5 = a[5], a6 = a[6], a7 = a[7];
  final a8 = a[8], a9 = a[9], a10 = a[10], a11 = a[11];
  final a12 = a[12], a13 = a[13], a14 = a[14], a15 = a[15];
  for (var column = 0; column < 16; column += 4) {
    final x = b[column];
    final y = b[column + 1];
    final z = b[column + 2];
    final w = b[column + 3];
    final at = offset + column;
    out[at] = a0 * x + a4 * y + a8 * z + a12 * w;
    out[at + 1] = a1 * x + a5 * y + a9 * z + a13 * w;
    out[at + 2] = a2 * x + a6 * y + a10 * z + a14 * w;
    out[at + 3] = a3 * x + a7 * y + a11 * z + a15 * w;
  }
}
