import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/src/geometry/geometry.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/importer/constants.dart';
import 'package:flutter_scene/src/render/engine_compute_shaders.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';
import 'package:flutter_scene/src/skin.dart';

/// Whether skinned meshes may be skinned by a compute pass. Off draws every
/// skinned mesh through the vertex shader, which renders the same.
@visibleForTesting
bool computeSkinningEnabled = true;

/// Skins in compute even when no feature needs the result, so a test can
/// exercise and time the compute path.
@visibleForTesting
bool debugForceComputeSkinning = false;

/// Skins a scene's skinned render items once per frame with a compute pass,
/// when a feature needs the posed vertices on the GPU. The traced irradiance
/// feed does, to trace skinned meshes; the shadow, prepass, and color passes
/// then draw the result instead of each skinning in its vertex shader.
///
/// On its own it is slower than vertex skinning (a Mali-G57 loses 4 to 11
/// percent of frame time at 5 to 10 characters, and an Apple M3 Max breaks
/// even), so a frame without such a feature skins in the vertex shader.
///
/// Runs only on a device with compute (Metal and Vulkan on Flutter 3.53 or
/// newer, and WebGPU), once the engine's compute shaders load. Until then,
/// and for whatever it cannot skin, the vertex shader skins as before.
///
/// TODO(compute-skinning): skin morphed skinned meshes and levels of detail,
/// skip items no pass draws this frame, and drop the joints texture upload
/// when nothing reads it (the velocity pass still skins in its vertex shader).
/// TODO(compute-skinning-perf): find why a dispatch costs about 0.45 ms of
/// GPU per 6k-vertex mesh on a Mali-G57, far over its instruction count,
/// before skinning in compute for its own sake.
class ComputeSkinning {
  ComputeSkinning._();

  /// The renderer's instance.
  static final ComputeSkinning instance = ComputeSkinning._();

  static const int _workgroupSize = 64;

  _Shaders? _shaders;
  bool _failed = false;
  int _dispatch = 0;

  final Expando<_SkinBuffers> _skinBuffers = Expando('computeSkinJoints');
  final Expando<_ItemOutputs> _itemOutputs = Expando('computeSkinOutputs');
  final Expando<bool> _skinnedLastFrame = Expando('computeSkinnedLastFrame');

  // The skinning parameters, reused every dispatch since emplace copies them.
  final Uint32List _info = Uint32List(4);

  /// Skins [scene]'s skinned items for this frame when [needed], recording
  /// each result on its item ([RenderItem.preSkinnedVertices]), or clears
  /// them all when it is not needed or cannot run. Call after the joint
  /// matrices are computed and before any pass draws.
  void dispatch(RenderScene scene, {required bool needed}) {
    final shaders = needed || debugForceComputeSkinning
        ? _readyShaders()
        : null;
    if (shaders == null) {
      if (_skinnedLastFrame[scene] ?? false) _clear(scene);
      _skinnedLastFrame[scene] = false;
      return;
    }
    _skinnedLastFrame[scene] = true;
    _dispatch++;
    gpu.CommandBuffer? commandBuffer;
    gpu.GpuComputePass? pass;
    try {
      for (final item in scene.items) {
        final source = _skinnable(item);
        if (source == null) {
          item.preSkinnedVertices = null;
          item.preSkinnedSource = null;
          continue;
        }
        commandBuffer ??= gpu.gpuContext.createCommandBuffer();
        pass ??= gpu.createComputePass(commandBuffer)
          ..bindPipeline(shaders.pipeline);
        item.preSkinnedVertices = _encode(pass, shaders, item, source);
        item.preSkinnedSource = source;
      }
      if (pass == null) return;
      pass.end();
      rendererSubmissions.submit(commandBuffer!);
    } catch (error, stack) {
      // Discard any open encoder so backends tracking open command buffers
      // stay balanced, then fall back to vertex skinning.
      if (commandBuffer != null) {
        gpu.discardCommandBuffer(commandBuffer);
      }
      _failed = true;
      _shaders = null;
      _clear(scene);
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_scene',
          context: ErrorDescription(
            'while skinning meshes in a compute pass. Skinned meshes skin in '
            'their vertex shader instead',
          ),
        ),
      );
    }
  }

  // The geometry [item] draws, when this pass can skin it.
  static SkinnedGeometry? _skinnable(RenderItem item) {
    final geometry = item.geometry;
    // Exact type, since a subclass (morphed skinned geometry) skins more.
    if (item.skin == null ||
        item.jointsTexture == null ||
        item.morphWeights != null ||
        geometry.runtimeType != SkinnedGeometry) {
      return null;
    }
    geometry as SkinnedGeometry;
    if (geometry.interleavedVertexStream == null ||
        geometry.uploadedVertexCount == 0) {
      return null;
    }
    return geometry;
  }

  gpu.BufferView _encode(
    gpu.GpuComputePass pass,
    _Shaders shaders,
    RenderItem item,
    SkinnedGeometry geometry,
  ) {
    final skin = item.skin!;
    final joints = (_skinBuffers[skin] ??= _SkinBuffers()).upload(
      skin,
      _dispatch,
    );

    final vertexCount = geometry.uploadedVertexCount;
    final output = (_itemOutputs[item] ??= _ItemOutputs()).output(vertexCount);

    // A storage binding's offset must be aligned, and the geometry arena's
    // offsets are not, so the view starts at the aligned offset below the
    // vertices and the shader skips the difference.
    final stream = geometry.interleavedVertexStream!;
    final alignment = gpu.computeLimits.minStorageBufferOffsetAlignment;
    final start = stream.offsetInBytes - stream.offsetInBytes % alignment;
    final source = gpu.BufferView(
      stream.buffer,
      offsetInBytes: start,
      lengthInBytes: stream.offsetInBytes - start + stream.lengthInBytes,
    );

    _info
      ..[0] = vertexCount
      ..[1] = (stream.offsetInBytes - start) ~/ 4
      ..[2] = skin.joints.length;
    pass
      ..bindStorageBuffer(shaders.sourceVertices, source)
      ..bindStorageBuffer(shaders.jointMatrices, joints)
      ..bindStorageBuffer(shaders.skinnedVertices, output)
      ..bindUniform(
        shaders.skinInfo,
        uniformTransients.emplace(scratchBytesOf(_info)),
      )
      ..dispatch((vertexCount + _workgroupSize - 1) ~/ _workgroupSize);
    return output;
  }

  static void _clear(RenderScene scene) {
    for (final item in scene.items) {
      item.preSkinnedVertices = null;
      item.preSkinnedSource = null;
    }
  }

  // The shaders once the engine's compute library has loaded, starting the
  // load when this device can use them.
  _Shaders? _readyShaders() {
    if (!computeSkinningEnabled || _failed) return null;
    final shaders = _shaders;
    if (shaders != null) return shaders;
    final library = EngineComputeShaders.request();
    if (library == null) return null;
    try {
      final shader =
          library['SkinVertices'] ??
          (throw StateError('The compute bundle has no SkinVertices entry.'));
      return _shaders = _Shaders(
        pipeline: gpu.createComputePipeline(shader),
        sourceVertices: gpu.getStorageBufferSlot(shader, 'SourceVertices'),
        jointMatrices: gpu.getStorageBufferSlot(shader, 'JointMatrices'),
        skinnedVertices: gpu.getStorageBufferSlot(shader, 'SkinnedVertices'),
        skinInfo: shader.cachedUniformSlot('SkinInfo'),
      );
    } catch (error, stack) {
      _failed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_scene',
          context: ErrorDescription(
            'while preparing the compute skinning shader. Skinned meshes skin '
            'in their vertex shader instead',
          ),
        ),
      );
      return null;
    }
  }

  /// Forgets the loaded shaders and any failure, so a test can drive the load
  /// from a known state.
  @visibleForTesting
  void debugReset() {
    _shaders = null;
    _failed = false;
  }

  /// Whether the compute shaders have loaded, so dispatches skin.
  @visibleForTesting
  bool get debugReady => _shaders != null;

  /// Waits for the compute shaders to load, starting the load if needed.
  /// Completes at once on a device that skins in the vertex shader.
  @visibleForTesting
  Future<void> debugWaitUntilReady() async {
    await EngineComputeShaders.whenLoaded();
    _readyShaders();
  }
}

final class _Shaders {
  _Shaders({
    required this.pipeline,
    required this.sourceVertices,
    required this.jointMatrices,
    required this.skinnedVertices,
    required this.skinInfo,
  });

  final gpu.GpuComputePipeline pipeline;
  final gpu.GpuStorageBufferSlot sourceVertices;
  final gpu.GpuStorageBufferSlot jointMatrices;
  final gpu.GpuStorageBufferSlot skinnedVertices;
  final gpu.UniformSlot skinInfo;
}

/// Buffers rewritten every dispatch, each reused only once the GPU is done
/// with it. The frame's later passes read what a dispatch hands out, so a
/// buffer stays reserved through every submission up to the next [acquire],
/// rather than through a fixed ring that a deep GPU queue, or several scenes
/// sharing one dispatch count, could wrap while it is still read.
@visibleForTesting
final class CompletionGatedPool<T extends Object> {
  CompletionGatedPool([GpuSubmissionTracker? tracker])
    : _tracker = tracker ?? rendererSubmissions;

  final GpuSubmissionTracker _tracker;
  final List<T> _items = [];
  // The last submission that may read each item.
  final List<int> _stamps = [];
  int _handedOut = -1;

  /// An item no submitted work still reads, made by [create] when none is.
  T acquire(T Function() create) {
    final previous = _handedOut;
    if (previous >= 0) _stamps[previous] = _tracker.latestSubmission;
    final completed = _tracker.completedThrough;
    for (var i = 0; i < _items.length; i++) {
      if (i != previous && _stamps[i] <= completed) {
        _handedOut = i;
        return _items[i];
      }
    }
    _items.add(create());
    _stamps.add(0);
    _handedOut = _items.length - 1;
    return _items.last;
  }

  /// How many items the pool holds.
  int get length => _items.length;

  void clear() {
    _items.clear();
    _stamps.clear();
    _handedOut = -1;
  }
}

// A skin's joint matrices as a storage buffer, shared by every item the skin
// deforms.
final class _SkinBuffers {
  final _buffers = CompletionGatedPool<gpu.DeviceBuffer>();
  gpu.BufferView? _uploaded;
  int _uploadedDispatch = -1;
  int _jointCount = -1;

  gpu.BufferView upload(Skin skin, int dispatch) {
    final jointCount = skin.joints.length;
    // At least one matrix, since a storage binding cannot be empty.
    final bytes = (jointCount > 0 ? jointCount : 1) * 64;
    if (jointCount != _jointCount) {
      _buffers.clear();
      _jointCount = jointCount;
      _uploadedDispatch = -1;
    }
    final uploaded = _uploaded;
    if (uploaded != null && _uploadedDispatch == dispatch) return uploaded;
    _uploadedDispatch = dispatch;
    final buffer = _buffers.acquire(
      () =>
          gpu.gpuContext.createDeviceBuffer(gpu.StorageMode.hostVisible, bytes),
    );
    if (jointCount > 0) {
      final floats = skin.currentJointMatrices;
      buffer.overwrite(ByteData.sublistView(floats, 0, jointCount * 16));
    }
    return _uploaded = gpu.BufferView(
      buffer,
      offsetInBytes: 0,
      lengthInBytes: bytes,
    );
  }
}

// An item's skinned vertices.
final class _ItemOutputs {
  final _buffers = CompletionGatedPool<gpu.DeviceBuffer>();
  int _vertexCount = -1;

  gpu.BufferView output(int vertexCount) {
    if (vertexCount != _vertexCount) {
      _buffers.clear();
      _vertexCount = vertexCount;
    }
    final bytes = vertexCount * kSkinnedPerVertexSize;
    final buffer = _buffers.acquire(
      () => gpu.gpuContext.createDeviceBuffer(
        gpu.StorageMode.devicePrivate,
        bytes,
      ),
    );
    return gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: bytes);
  }
}
