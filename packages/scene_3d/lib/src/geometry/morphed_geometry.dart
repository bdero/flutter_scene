/// Geometry subclasses carrying glTF morph targets (blend shapes).
///
/// Two blend paths share one semantic, `base + sum(weight_i * delta_i)`
/// with morphing always applied before skinning:
///
///  * GPU (the default): the deltas upload once into an RGBA32F texture
///    (row band per target, see [MorphTexturePacking]) and the morphed
///    vertex shader sums the highest-magnitude [kMaxGpuMorphTargets]
///    weights per draw.
///  * CPU (the fallback): when the packed deltas exceed the guaranteed
///    texture dimensions ([kMorphTextureMaxDimension]), a weight change
///    re-blends position and normal into a fresh vertex upload.
///
/// The policy is deterministic: GPU whenever [computeMorphTexturePacking]
/// fits, CPU otherwise; [usesGpuMorphing] reports the choice.
library;

import 'dart:collection' show HashMap;
import 'dart:math' show max, min, sqrt;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/geometry/morph_targets.dart';
import 'package:scene_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/importer/constants.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:vector_math/vector_math.dart' as vm;
import 'package:scene_3d/src/render/uniform_slots.dart';

final Map<gpu.Shader, bool> _morphStages = HashMap.identity();

/// Whether the vertex stage [shader] applies a GPU-morphed geometry's
/// targets, which it does when it declares the morph stage's block. The
/// engine's morphed stages and their variants do; a `.fmat` vertex variant
/// does not.
@internal
bool vertexStageAppliesMorphTargets(gpu.Shader shader) =>
    _morphStages[shader] ??=
        shader.cachedUniformSlot('MorphInfo').sizeInBytes != null;

/// Unskinned geometry with morph targets.
///
/// Construct it, then upload the base vertices with
/// [Geometry.uploadVertexData] (72 bytes per vertex, the standard unskinned
/// layout). The owning [Node]'s morph weights are applied per draw through
/// [Geometry.setMorphWeights].
/// {@category Geometry}
class MorphedUnskinnedGeometry extends UnskinnedGeometry with _MorphBlending {
  /// Creates unskinned geometry morphed by [morphTargets].
  MorphedUnskinnedGeometry(MorphTargetData morphTargets) {
    _initMorphState(morphTargets);
    if (usesGpuMorphing) setVertexShaderName('MorphedUnskinnedVertex');
  }

  @override
  int get _strideInFloats => kUnskinnedPerVertexSize ~/ 4;

  @override
  bool get _skinsAfterMorph => false;

  /// On the GPU path the depth-style passes must run the full morphed
  /// vertex shader (a position-only fetch would draw the unmorphed base);
  /// the CPU path keeps the position-only fast path since its buffer
  /// already holds the blended positions.
  @override
  ({gpu.Shader shader, VertexLayoutDescriptor layout})? get depthOnlyVertex =>
      usesGpuMorphing ? null : super.depthOnlyVertex;

  @override
  VertexLayoutDescriptor? get velocityPositionLayout =>
      super.depthOnlyVertex?.layout ?? super.velocityPositionLayout;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    super.bind(
      pass,
      transientsBuffer,
      modelTransform,
      cameraTransform,
      cameraPosition,
      shaderOverride: shaderOverride,
      depthBias: depthBias,
    );
    _bindMorphStage(pass, transientsBuffer, shaderOverride);
  }
}

/// Skinned geometry with morph targets, blended before the skin matrix is
/// applied on both paths.
///
/// A skinned morphed draw spends two vertex-stage samplers (the joints
/// texture plus the morph texture). With the 15-sampler lit fragment stage
/// that totals 17 combined units, one over the GLES 3.0 minimum of 16, so a
/// driver at the bare minimum cannot bind a lit skinned morphed draw (real
/// GLES3 hardware reports 32 or more).
/// TODO(morph-sampler-budget): pack the joint matrices and morph deltas
/// into one vertex-stage texture to fit the GLES minimum.
/// {@category Geometry}
class MorphedSkinnedGeometry extends SkinnedGeometry with _MorphBlending {
  /// Creates skinned geometry morphed by [morphTargets].
  MorphedSkinnedGeometry(MorphTargetData morphTargets) {
    _initMorphState(morphTargets);
    if (usesGpuMorphing) setVertexShaderName('MorphedSkinnedVertex');
  }

  @override
  int get _strideInFloats => kSkinnedPerVertexSize ~/ 4;

  @override
  bool get _skinsAfterMorph => true;

  vm.Aabb3? _baseBindPoseBounds;
  bool _baseBindPoseScanned = false;
  vm.Aabb3? _morphedBindPoseBounds;

  @override
  void onVerticesChanged() {
    super.onVerticesChanged();
    if (!_uploadingBlend) {
      _baseBindPoseBounds = null;
      _baseBindPoseScanned = false;
      _morphedBindPoseBounds = null;
    }
  }

  @override
  void _onMorphCoverageChanged() {
    _morphedBindPoseBounds = null;
  }

  @internal
  @override
  vm.Aabb3? get bindPoseBounds {
    final cached = _morphedBindPoseBounds;
    if (cached != null) return cached;
    if (!_baseBindPoseScanned) {
      _baseBindPoseScanned = true;
      final baseFloats = _baseVertexFloats;
      if (baseFloats != null && _baseVertexCount > 0) {
        _baseBindPoseBounds = Geometry.scanInterleavedPositionBounds(
          ByteData.sublistView(baseFloats),
          _baseVertexCount,
        );
      }
    }
    final base = _baseBindPoseBounds ?? super.bindPoseBounds;
    if (base == null) return null;
    return _morphedBindPoseBounds = _expandAxisAlignedMorphBounds(base);
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    super.bind(
      pass,
      transientsBuffer,
      modelTransform,
      cameraTransform,
      cameraPosition,
      shaderOverride: shaderOverride,
      depthBias: depthBias,
    );
    _bindMorphStage(pass, transientsBuffer, shaderOverride);
  }
}

/// Shared morph state and the two blend paths over the interleaved vertex
/// layouts.
///
/// On the CPU path a geometry shared by nodes holding different weights
/// re-blends on every draw.
/// TODO(morph-cpu-share): cache per-weight-set uploads for shared geometry.
mixin _MorphBlending on Geometry {
  late final MorphTargetData _morphData;
  MorphTexturePacking? _packing;

  // Base interleaved vertex floats and the index upload, kept so a CPU
  // blend can re-upload without the caller's buffers.
  Float32List? _baseVertexFloats;
  int _baseVertexCount = 0;
  TypedData? _baseIndices;
  gpu.IndexType _baseIndexType = gpu.IndexType.int16;

  // CPU path: the last-blended weights and the reused blend output.
  Float32List? _appliedWeights;
  Float32List? _blendScratch;
  bool _uploadingBlend = false;

  // GPU path: the per-draw weights, the once-uploaded delta texture, and
  // the reused MorphInfo uniform floats.
  Float32List? _gpuWeights;
  gpu.Texture? _morphTexture;
  int _morphTextureUpload = 0;
  final Float32List _morphInfoScratch = Float32List(
    4 + kMaxGpuMorphTargets * 4,
  );
  bool _warnedCustomVertexVariant = false;

  /// Floats per vertex of this geometry's interleaved layout. Position sits
  /// at offset 0 and normal at offset 3 in both layouts.
  int get _strideInFloats;

  /// Whether a skin rotates the blended deltas, so bounds can only grow by
  /// their length rather than per axis.
  bool get _skinsAfterMorph;

  // Bounds state. Each target's delta extents are scanned once; the bounds
  // cover every weight in [_coveredLow, _coveredHigh], which only grows.
  late final Float32List _deltaMin;
  late final Float32List _deltaMax;
  late final Float32List _deltaMaxLength;
  late final Float32List _coveredLow;
  late final Float32List _coveredHigh;
  vm.Aabb3? _baseBounds;
  int _expandedBoundsVersion = -1;

  @override
  MorphTargetData get morphTargets => _morphData;

  // The unblended base, since a CPU blend overwrites the uploaded vertices.
  @internal
  @override
  ({Uint8List vertexBytes, Uint8List? indexBytes, bool indices32Bit})?
  get retainedInterleavedData {
    final base = _baseVertexFloats;
    if (base == null) return super.retainedInterleavedData;
    final indices = _baseIndices;
    return (
      vertexBytes: Uint8List.sublistView(base),
      indexBytes: indices == null ? null : Uint8List.sublistView(indices),
      indices32Bit: _baseIndexType == gpu.IndexType.int32,
    );
  }

  /// Whether this geometry blends on the GPU (the deltas fit the guaranteed
  /// texture dimensions) or falls back to CPU blending.
  @override
  bool get usesGpuMorphing => _packing != null;

  // Called by the subclass constructors.
  void _initMorphState(MorphTargetData data) {
    _morphData = data;
    _packing = computeMorphTexturePacking(data);
    _scanDeltaExtents();
  }

  @override
  void uploadVertexData(
    TypedData vertices,
    int vertexCount,
    TypedData? indices, {
    gpu.IndexType indexType = gpu.IndexType.int16,
  }) {
    if (!_uploadingBlend) {
      if (vertexCount != _morphData.vertexCount) {
        throw ArgumentError(
          'Morphed geometry uploaded $vertexCount vertices, but its morph '
          'targets cover ${_morphData.vertexCount}',
        );
      }
      _baseVertexFloats = Float32List.fromList(
        Float32List.sublistView(vertices),
      );
      _baseVertexCount = vertexCount;
      _baseIndices = indices;
      _baseIndexType = indexType;
      _appliedWeights = null;
    }
    super.uploadVertexData(
      vertices,
      vertexCount,
      indices,
      indexType: indexType,
    );
    if (!_uploadingBlend) {
      _updateMorphBounds();
      // Uploaded with the vertices rather than at the first draw, so it has
      // usually landed by the time a draw reads it.
      final packing = _packing;
      if (packing != null) _morphTexture ??= _buildMorphTexture(packing);
    }
  }

  @override
  void coverMorphWeights(Float32List weights) {
    final count = weights.length < _morphData.targetCount
        ? weights.length
        : _morphData.targetCount;
    var grew = false;
    for (var t = 0; t < count; t++) {
      final w = weights[t];
      if (w < _coveredLow[t]) {
        _coveredLow[t] = w;
        grew = true;
      } else if (w > _coveredHigh[t]) {
        _coveredHigh[t] = w;
        grew = true;
      }
    }
    // Bounds replaced since the last expansion need expanding too.
    if (grew || localBoundsVersion != _expandedBoundsVersion) {
      _updateMorphBounds();
    }
  }

  @override
  void setMorphWeights(Float32List? weights) {
    if (weights == null) return;
    coverMorphWeights(weights);
    if (usesGpuMorphing) {
      // Retained by reference: the render item hands the node's live list
      // right before each draw's bind, which reads it synchronously.
      _gpuWeights = weights;
      return;
    }
    final base = _baseVertexFloats;
    if (base == null) return; // Nothing uploaded yet.
    if (_weightsMatch(weights)) return;
    _appliedWeights = Float32List.fromList(weights);
    final blended = _blendScratch ??= Float32List(base.length);
    _blendInterleaved(base, blended, weights);
    _uploadingBlend = true;
    try {
      uploadVertexData(
        blended,
        _baseVertexCount,
        _baseIndices,
        indexType: _baseIndexType,
      );
    } finally {
      _uploadingBlend = false;
    }
  }

  // Binds the morph texture and the active (index, weight) pairs for one
  // draw, on the vertex stage that draws it. No-op on the CPU path (the
  // vertex buffer already holds the blend). A `.fmat` vertex variant has no
  // morph stage, so those draws render the unmorphed base.
  // TODO(morph-custom-materials): generate morphed vertex variants for
  // `.fmat` materials with a `vertex { }` block.
  void _bindMorphStage(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    gpu.Shader? shaderOverride,
  ) {
    final packing = _packing;
    if (packing == null) return;
    final shader = shaderOverride ?? vertexShader;
    if (!identical(shader, vertexShader) &&
        !vertexStageAppliesMorphTargets(shader)) {
      if (!_warnedCustomVertexVariant) {
        _warnedCustomVertexVariant = true;
        debugPrint(
          'A custom material vertex stage was bound to morphed geometry; '
          'its draws render without morphing.',
        );
      }
      return;
    }
    _bindMorphTexture(pass, shader, packing);
    _bindMorphInfo(
      pass,
      transientsBuffer,
      shader.cachedUniformSlot('MorphInfo'),
      packing,
      _gpuWeights ?? _morphData.defaultWeights,
    );
  }

  @override
  void bindMorphVelocity(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    gpu.Shader shader,
    Float32List weights,
    Float32List previousWeights,
  ) {
    final packing = _packing!;
    _bindMorphTexture(pass, shader, packing);
    for (final (block, weights) in [
      ('MorphInfo', weights),
      ('PreviousMorphInfo', previousWeights),
    ]) {
      _bindMorphInfo(
        pass,
        transientsBuffer,
        shader.cachedUniformSlot(block),
        packing,
        weights,
      );
    }
  }

  void _bindMorphTexture(
    gpu.RenderPass pass,
    gpu.Shader shader,
    MorphTexturePacking packing,
  ) {
    final texture = _morphTexture ??= _buildMorphTexture(packing);
    pass.bindTexture(
      shader.cachedUniformSlot('morph_texture'),
      texture,
      sampler: gpu.SamplerOptions(
        minFilter: gpu.MinMagFilter.nearest,
        magFilter: gpu.MinMagFilter.nearest,
        mipFilter: gpu.MipFilter.nearest,
        widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
        heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
      ),
    );
  }

  void _bindMorphInfo(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    gpu.UniformSlot slot,
    MorphTexturePacking packing,
    Float32List weights,
  ) {
    final active = MorphTargetData.selectActiveTargets(weights);
    final scratch = _morphInfoScratch;
    scratch.fillRange(0, scratch.length, 0);
    // Until the deltas land the draw reads none of them, showing the base
    // pose for the frames the upload is in flight.
    scratch[0] = uploadHasLanded(_morphTextureUpload)
        ? active.length.toDouble()
        : 0;
    scratch[1] = packing.width.toDouble();
    scratch[2] = packing.rowsPerAttribute.toDouble();
    scratch[3] = packing.includesNormals ? 1 : 0;
    for (var i = 0; i < active.length; i++) {
      scratch[4 + i * 4] = packing.bandStart(active[i].index).toDouble();
      scratch[4 + i * 4 + 1] = active[i].weight;
    }
    pass.bindUniform(slot, transientsBuffer.emplace(scratchBytesOf(scratch)));
  }

  // Uploads the packed delta texels once. The texture is static content, so
  // no ring is needed.
  gpu.Texture _buildMorphTexture(MorphTexturePacking packing) {
    final texels = buildMorphTexturePayload(_morphData, packing);
    final texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      packing.width,
      packing.height,
      format: gpu.PixelFormat.r32g32b32a32Float,
    );
    texture.overwrite(ByteData.sublistView(texels));
    _morphTextureUpload = markUpload();
    return texture;
  }

  bool _weightsMatch(Float32List weights) {
    final applied = _appliedWeights;
    if (applied == null) {
      // The base upload is the all-zero blend.
      for (final w in weights) {
        if (w != 0.0) return false;
      }
      return true;
    }
    if (applied.length != weights.length) return false;
    for (var i = 0; i < weights.length; i++) {
      if (applied[i] != weights[i]) return false;
    }
    return true;
  }

  // Additive position/normal blend over the interleaved floats, then a
  // normal renormalization with a near-zero guard (a collapsed sum keeps
  // the base normal).
  void _blendInterleaved(
    Float32List base,
    Float32List out,
    Float32List weights,
  ) {
    out.setAll(0, base);
    final data = _morphData;
    final stride = _strideInFloats;
    final vertexCount = data.vertexCount;
    final positionDeltas = data.positionDeltas;
    final normalDeltas = data.normalDeltas;
    final count = weights.length < data.targetCount
        ? weights.length
        : data.targetCount;
    for (var t = 0; t < count; t++) {
      final w = weights[t];
      if (w == 0.0) continue;
      final offset = t * vertexCount * 3;
      for (var v = 0; v < vertexCount; v++) {
        final o = v * stride;
        final d = offset + v * 3;
        out[o] += w * positionDeltas[d];
        out[o + 1] += w * positionDeltas[d + 1];
        out[o + 2] += w * positionDeltas[d + 2];
        if (normalDeltas != null) {
          out[o + 3] += w * normalDeltas[d];
          out[o + 4] += w * normalDeltas[d + 1];
          out[o + 5] += w * normalDeltas[d + 2];
        }
      }
    }
    if (normalDeltas != null) {
      for (var v = 0; v < vertexCount; v++) {
        final o = v * stride + 3;
        final x = out[o], y = out[o + 1], z = out[o + 2];
        final lengthSquared = x * x + y * y + z * z;
        if (lengthSquared > 1e-12) {
          final inverseLength = 1.0 / sqrt(lengthSquared);
          out[o] = x * inverseLength;
          out[o + 1] = y * inverseLength;
          out[o + 2] = z * inverseLength;
        } else {
          out[o] = base[o];
          out[o + 1] = base[o + 1];
          out[o + 2] = base[o + 2];
        }
      }
    }
  }

  // Scans each target's per-axis delta range and longest delta.
  void _scanDeltaExtents() {
    final data = _morphData;
    final targets = data.targetCount;
    _deltaMin = Float32List(targets * 3);
    _deltaMax = Float32List(targets * 3);
    _deltaMaxLength = Float32List(targets);
    final deltas = data.positionDeltas;
    for (var t = 0; t < targets; t++) {
      final offset = t * data.vertexCount * 3;
      var longestSquared = 0.0;
      for (var v = 0; v < data.vertexCount; v++) {
        final d = offset + v * 3;
        var lengthSquared = 0.0;
        for (var axis = 0; axis < 3; axis++) {
          final delta = deltas[d + axis];
          if (delta < _deltaMin[t * 3 + axis]) _deltaMin[t * 3 + axis] = delta;
          if (delta > _deltaMax[t * 3 + axis]) _deltaMax[t * 3 + axis] = delta;
          lengthSquared += delta * delta;
        }
        if (lengthSquared > longestSquared) longestSquared = lengthSquared;
      }
      _deltaMaxLength[t] = sqrt(longestSquared);
    }
    // Weights in [0, 1] are the common authored range, so they are covered
    // up front along with the defaults.
    _coveredLow = Float32List(targets);
    _coveredHigh = Float32List(targets)..fillRange(0, targets, 1.0);
    coverMorphWeights(data.defaultWeights);
  }

  void _onMorphCoverageChanged() {}

  vm.Aabb3 _expandAxisAlignedMorphBounds(vm.Aabb3 base) {
    final lo = vm.Vector3.zero();
    final hi = vm.Vector3.zero();
    for (var t = 0; t < _morphData.targetCount; t++) {
      final low = _coveredLow[t];
      final high = _coveredHigh[t];
      for (var axis = 0; axis < 3; axis++) {
        final dMin = _deltaMin[t * 3 + axis];
        final dMax = _deltaMax[t * 3 + axis];
        // The extremes of weight times delta sit at the interval corners.
        final a = low * dMin, b = low * dMax, c = high * dMin, d = high * dMax;
        lo[axis] += min(min(a, b), min(c, d));
        hi[axis] += max(max(a, b), max(c, d));
      }
    }
    return vm.Aabb3.minMax(base.min + lo, base.max + hi);
  }

  // Grows the base bounds to cover every weight in the covered ranges.
  // Unskinned deltas add per axis. A skin rotates the blended delta, so
  // skinned bounds grow on every axis by the longest blend, which holds for
  // rigid joints.
  // TODO(morph-bounds-scale): scale the skinned margin by the largest joint
  // scale, which the baked pose union does not report.
  void _updateMorphBounds() {
    _onMorphCoverageChanged();
    // Adopt bounds set or scanned since the last expansion as the new base.
    if (localBoundsVersion != _expandedBoundsVersion) {
      _baseBounds = localBounds == null ? null : vm.Aabb3.copy(localBounds!);
    }
    final base = _baseBounds;
    if (base == null) {
      bumpLocalBoundsVersion();
      _expandedBoundsVersion = localBoundsVersion;
      return;
    }
    final vm.Aabb3 expanded;
    if (_skinsAfterMorph) {
      var margin = 0.0;
      for (var t = 0; t < _morphData.targetCount; t++) {
        final low = _coveredLow[t];
        final high = _coveredHigh[t];
        final w = low.abs() > high.abs() ? low.abs() : high.abs();
        margin += w * _deltaMaxLength[t];
      }
      final grow = vm.Vector3.all(margin);
      expanded = vm.Aabb3.minMax(base.min - grow, base.max + grow);
    } else {
      expanded = _expandAxisAlignedMorphBounds(base);
    }
    final center = (expanded.min + expanded.max) * 0.5;
    setLocalBounds(
      expanded,
      vm.Sphere.centerRadius(center, (expanded.max - center).length),
    );
    _expandedBoundsVersion = localBoundsVersion;
  }
}
