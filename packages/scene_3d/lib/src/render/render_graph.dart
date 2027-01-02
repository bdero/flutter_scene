import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_3d/src/chunked_shader_library.dart';
import 'package:scene_3d/src/shaders.dart' show baseShaderChunkReady;
import 'package:scene_3d/src/external_bytes.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/draw_recorder.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_profile.dart';
import 'package:scene_3d/src/texture/texture_registry.dart'
    show gpuTextureBytes;
import 'package:scene_3d/src/render/render_stats.dart';

/// A typed scratch store passed between [RenderPass]es within a single
/// frame.
///
/// Passes publish handles here (a depth target, the HDR scene color, a
/// shadow atlas, ...) and downstream passes look them up by key, so a
/// pass doesn't need a hard reference to the one that produced its input.
/// Cleared at the start of every frame.
class Blackboard {
  final Map<Object, Object?> _entries = {};

  /// Returns the entry stored under [key], or `null` if absent.
  T? get<T>(Object key) => _entries[key] as T?;

  /// Returns the entry stored under [key], throwing if it is absent or
  /// not a [T].
  T require<T>(Object key) {
    final value = _entries[key];
    if (value is! T) {
      throw StateError(
        'Blackboard has no "$key" entry of type $T '
        '(got ${value.runtimeType}).',
      );
    }
    return value;
  }

  /// Stores [value] under [key], replacing any previous entry.
  void set(Object key, Object? value) => _entries[key] = value;

  void _clear() => _entries.clear();
}

/// Observes one [RenderGraph.execute] run: pass boundaries with CPU times,
/// every blackboard read/write, and every transient-texture acquisition.
///
/// Attached only for capture frames (the render graph inspector); steady
/// state frames pay nothing. Reads and writes made while a pass executes
/// belong to that pass; acquisitions made while the graph is being built
/// (before execute) arrive with no current pass.
abstract interface class RenderGraphObserver {
  void onPassBegin(RenderGraphPass pass, int indexInGraph);
  void onPassEnd(RenderGraphPass pass, int elapsedMicros);
  void onBlackboardRead(Object key, Object? value);
  void onBlackboardWrite(Object key, Object? value);
  void onTextureAcquired(
    TransientTextureDescriptor descriptor,
    gpu.Texture texture,
  );
}

/// A [Blackboard] view that reports every access to an observer while
/// delegating storage to the wrapped board.
class _RecordingBlackboard extends Blackboard {
  _RecordingBlackboard(this._inner, this._observer);

  final Blackboard _inner;
  final RenderGraphObserver _observer;

  @override
  T? get<T>(Object key) {
    final value = _inner.get<T>(key);
    _observer.onBlackboardRead(key, value);
    return value;
  }

  @override
  T require<T>(Object key) {
    final value = _inner.require<T>(key);
    _observer.onBlackboardRead(key, value);
    return value;
  }

  @override
  void set(Object key, Object? value) {
    _inner.set(key, value);
    _observer.onBlackboardWrite(key, value);
  }
}

/// A [TransientWriter] view that reports every emplacement to a draw
/// recorder, so a capture can attribute uniform bytes to the draw that
/// follows them.
class _RecordingTransientWriter implements TransientWriter {
  _RecordingTransientWriter(this._inner, this._recorder);

  final TransientWriter _inner;
  final DrawRecorder _recorder;

  @override
  gpu.BufferView emplace(ByteData bytes) {
    _recorder.onUniformEmplaced(bytes);
    return _inner.emplace(bytes);
  }
}

/// A [TransientTexturePool] view that reports acquisitions to an observer
/// while delegating to the wrapped pool (which owns all texture state).
/// {@category Rendering}
class ObservedTexturePool extends TransientTexturePool {
  ObservedTexturePool(this._inner, this._observer)
    : super(framesInFlight: _inner.framesInFlight);

  final TransientTexturePool _inner;
  final RenderGraphObserver _observer;

  @override
  void beginFrame() => _inner.beginFrame();

  @override
  gpu.Texture acquire(TransientTextureDescriptor descriptor) {
    final texture = _inner.acquire(descriptor);
    _observer.onTextureAcquired(descriptor, texture);
    return texture;
  }

  // Capture frames keep distinct physical targets per descriptor so pass
  // boundary snapshots never alias over an earlier pass's image.
  @override
  gpu.Texture acquireScoped(TransientTextureDescriptor descriptor) =>
      acquire(descriptor);

  @override
  void releaseScoped(gpu.Texture texture) {}

  @override
  void clear() => _inner.clear();

  @override
  int get residentBytes => _inner.residentBytes;

  @override
  int get heldTextureCount => _inner.heldTextureCount;
}

/// Half of [dimension], floored, at least 1, so half-resolution targets
/// agree on odd viewports and share pool slots.
int halfResolutionDimension(int dimension) => math.max(1, dimension ~/ 2);

/// [halfResolutionDimension] of each axis of [dimensions].
Size2D halfResolutionSize(Size2D dimensions) => Size2D(
  halfResolutionDimension(dimensions.width.floor()).toDouble(),
  halfResolutionDimension(dimensions.height.floor()).toDouble(),
);

/// [dimension] times [scale], floored, at least [minSize].
///
/// [minSize] defaults to 1. A multi-level glow or bloom pyramid can pass 2 so
/// an intermediate level on a very small viewport never collapses to 1 px.
int scaledResolutionDimension(int dimension, double scale, {int minSize = 1}) {
  assert(minSize >= 1, 'minSize must be at least 1');
  return math.max(minSize, (dimension * scale).floor());
}

/// Full mip-chain count for a [width] x [height] texture (`1` for 1x1).
int maxMipLevelCount(int width, int height) {
  var w = math.max(1, width);
  var h = math.max(1, height);
  var levels = 1;
  while (w > 1 || h > 1) {
    w = math.max(1, w >> 1);
    h = math.max(1, h >> 1);
    levels++;
  }
  return levels;
}

/// Requested pixel format for a transient or history render target in a
/// [CustomRenderPass].
///
/// Compact float formats ([r16Float], [r16g16Float], [r11g11b10Float]) select
/// native compact storage when the active backend exposes it, and fall back
/// transparently to [rgba16Float] otherwise so shaders work identically on
/// every platform.
/// {@category Rendering}
enum RenderTargetFormat {
  /// 16-bit floating-point RGBA (HDR color, full-precision intermediaries).
  rgba16Float,

  /// 8-bit normalized RGBA (display-referred masks and overlays).
  rgba8,

  /// 32-bit single-channel float (linear depth, distance fields).
  r32Float,

  /// 16-bit single-channel float (occlusion, masks, scalar fields).
  r16Float,

  /// 16-bit two-channel float (motion vectors, variance moments).
  r16g16Float,

  /// Packed unsigned 11/11/10-bit HDR RGB (no alpha channel).
  r11g11b10Float,
}

final Map<RenderTargetFormat, gpu.PixelFormat> _resolvedRenderTargetFormats =
    {};

gpu.PixelFormat? _probePixelFormatByNames(List<String> names) {
  for (final candidate in gpu.PixelFormat.values) {
    // A sample-only format of the same name cannot be a render target.
    if (candidate.isSampleOnly) continue;
    if (names.contains(candidate.name)) return candidate;
  }
  return null;
}

/// Resolves [format] to a concrete [gpu.PixelFormat] supported by the active
/// backend, falling back to `r16g16b16a16Float` when a compact float format
/// is unavailable.
gpu.PixelFormat resolveRenderTargetFormat(RenderTargetFormat format) =>
    _resolvedRenderTargetFormats.putIfAbsent(format, () {
      switch (format) {
        case RenderTargetFormat.rgba16Float:
          return gpu.PixelFormat.r16g16b16a16Float;
        case RenderTargetFormat.rgba8:
          return gpu.PixelFormat.r8g8b8a8UNormInt;
        case RenderTargetFormat.r32Float:
          return gpu.PixelFormat.r32Float;
        case RenderTargetFormat.r16Float:
          // TODO(flutter-gpu-compact-formats): bind directly once
          // package:flutter_gpu exposes r16Float, r16g16Float, and
          // r11g11b10Float on every backend.
          return _probePixelFormatByNames(const ['r16Float']) ??
              gpu.PixelFormat.r16g16b16a16Float;
        case RenderTargetFormat.r16g16Float:
          return _probePixelFormatByNames(const ['r16g16Float']) ??
              gpu.PixelFormat.r16g16b16a16Float;
        case RenderTargetFormat.r11g11b10Float:
          return _probePixelFormatByNames(const [
                'r11g11b10Float',
                'rg11b10Float',
              ]) ??
              gpu.PixelFormat.r16g16b16a16Float;
      }
    });

/// Description of a transient GPU texture requested from a
/// [TransientTexturePool].
///
/// Two descriptors that compare equal share a pool slot, so a pass that
/// needs two live textures with otherwise-identical parameters in the
/// same frame must distinguish them with [debugName], and a color target
/// that can be rendered with more than one depth setup must distinguish
/// them with [attachmentKey].
class TransientTextureDescriptor {
  const TransientTextureDescriptor({
    required this.width,
    required this.height,
    required this.format,
    this.sampleCount = 1,
    this.mipLevelCount = 1,
    this.storageMode = gpu.StorageMode.devicePrivate,
    this.enableShaderReadUsage = true,
    this.debugName,
    this.attachmentKey,
  });

  /// A color render target at the given size/format with no MSAA.
  const TransientTextureDescriptor.color({
    required int width,
    required int height,
    required gpu.PixelFormat format,
    int mipLevelCount = 1,
    String? debugName,
    String? attachmentKey,
  }) : this(
         width: width,
         height: height,
         format: format,
         mipLevelCount: mipLevelCount,
         storageMode: gpu.StorageMode.devicePrivate,
         enableShaderReadUsage: true,
         debugName: debugName,
         attachmentKey: attachmentKey,
       );

  /// A depth/stencil attachment at the given size. Lives in transient
  /// (tile) memory and is not shader-readable by default.
  const TransientTextureDescriptor.depth({
    required int width,
    required int height,
    required gpu.PixelFormat format,
    bool shaderReadable = false,
    int sampleCount = 1,
    String? debugName,
  }) : this(
         width: width,
         height: height,
         format: format,
         sampleCount: sampleCount,
         storageMode: shaderReadable
             ? gpu.StorageMode.devicePrivate
             : gpu.StorageMode.deviceTransient,
         enableShaderReadUsage: shaderReadable,
         debugName: debugName,
       );

  final int width;
  final int height;
  final gpu.PixelFormat format;
  final int sampleCount;
  final int mipLevelCount;
  final gpu.StorageMode storageMode;
  final bool enableShaderReadUsage;

  /// Optional disambiguator so two otherwise-identical descriptors map to
  /// separate pool slots. Does not affect the allocated texture.
  final String? debugName;

  /// Names the depth/stencil setup a color target is rendered with, so a
  /// target that can be drawn with different depth attachments (or as an
  /// MSAA resolve target with none) gets a separate pool slot per setup.
  ///
  /// The GLES backend caches one framebuffer per color texture and attaches
  /// depth only when that framebuffer is first created, so reusing a texture
  /// with a different depth attachment silently renders with the old one
  /// (or with no depth test at all). Keeping each setup on its own texture
  /// sidesteps that on every backend at the cost of one extra ring per
  /// setup a view actually switches through. Must be stable across frames
  /// for a given configuration; a per-frame value defeats pooling.
  /// Does not affect the allocated texture.
  // TODO(gles-fbo-cache): drop once the pubspec Flutter floor carries the
  // engine fix that re-attaches depth/stencil when the cached FBO's
  // attachments differ from the requested ones.
  final String? attachmentKey;

  @override
  bool operator ==(Object other) =>
      other is TransientTextureDescriptor &&
      other.width == width &&
      other.height == height &&
      other.format == format &&
      other.sampleCount == sampleCount &&
      other.mipLevelCount == mipLevelCount &&
      other.storageMode == storageMode &&
      other.enableShaderReadUsage == enableShaderReadUsage &&
      other.debugName == debugName &&
      other.attachmentKey == attachmentKey;

  @override
  int get hashCode => Object.hash(
    width,
    height,
    format,
    sampleCount,
    mipLevelCount,
    storageMode,
    enableShaderReadUsage,
    debugName,
    attachmentKey,
  );
}

/// [descriptor] without its debug name, so textures of the same physical
/// shape share a key.
TransientTextureDescriptor _physicalKey(
  TransientTextureDescriptor descriptor,
) => TransientTextureDescriptor(
  width: descriptor.width,
  height: descriptor.height,
  format: descriptor.format,
  sampleCount: descriptor.sampleCount,
  mipLevelCount: descriptor.mipLevelCount,
  storageMode: descriptor.storageMode,
  enableShaderReadUsage: descriptor.enableShaderReadUsage,
  attachmentKey: descriptor.attachmentKey,
);

class _AliasedSlot {
  _AliasedSlot(int framesInFlight)
    : ring = List<gpu.Texture?>.filled(framesInFlight, null);

  final List<gpu.Texture?> ring;
  bool inUse = false;
  int lastUsedEpoch = 0;
}

/// Recycles GPU textures used as transient render-graph attachments
/// across frames.
///
/// [acquire] keeps a ring of [framesInFlight] textures per
/// [TransientTextureDescriptor] so a texture written this frame is not
/// overwritten while an earlier frame still references it; passes that need
/// two simultaneously-live textures of the same shape via [acquire] must give
/// them distinct [TransientTextureDescriptor.debugName]s. Passes with
/// explicit non-overlapping lifetimes can opt into intra-frame physical slot
/// aliasing via [acquireScoped] and [releaseScoped].
class TransientTexturePool {
  TransientTexturePool({this.framesInFlight = 2});

  final int framesInFlight;
  final Map<TransientTextureDescriptor, List<gpu.Texture?>> _rings = {};
  final Map<TransientTextureDescriptor, List<_AliasedSlot>> _aliasedPools = {};
  final Map<gpu.Texture, _AliasedSlot> _activeScopedSlots = Map.identity();
  int _frame = 0;
  int _epoch = 0;

  /// Textures every [TransientTexturePool] has created. For tests that check
  /// steady-state rendering allocates nothing.
  @visibleForTesting
  static int texturesCreated = 0;

  /// Advances to the next frame's ring slot. Call once per frame before
  /// any [acquire] calls.
  void beginFrame() {
    _activeScopedSlots.clear();
    for (final slots in _aliasedPools.values) {
      for (final slot in slots) {
        slot.inUse = false;
      }
    }
    _frame = (_frame + 1) % framesInFlight;
    _epoch++;
  }

  gpu.Texture _allocate(TransientTextureDescriptor descriptor) {
    texturesCreated++;
    final texture = gpu.gpuContext.createTexture(
      descriptor.storageMode,
      descriptor.width,
      descriptor.height,
      sampleCount: descriptor.sampleCount,
      mipLevelCount: descriptor.mipLevelCount,
      format: descriptor.format,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: descriptor.enableShaderReadUsage,
    );
    statesExternalBytes(texture, gpuTextureBytes(texture));
    return texture;
  }

  /// Returns a texture matching [descriptor] from the pool for the
  /// current frame, allocating it on first use.
  gpu.Texture acquire(TransientTextureDescriptor descriptor) {
    final ring = _rings.putIfAbsent(
      descriptor,
      () => List<gpu.Texture?>.filled(framesInFlight, null),
    );
    return ring[_frame] ??= _allocate(descriptor);
  }

  /// Acquires an intra-frame aliasable texture matching [descriptor]'s
  /// physical properties (ignoring [TransientTextureDescriptor.debugName],
  /// while preserving format, size, sample count, storage mode, shader-read
  /// usage, and [TransientTextureDescriptor.attachmentKey]).
  ///
  /// Call [releaseScoped] once the frame's last reader has submitted its
  /// command buffer so later passes in the same frame can reuse the physical
  /// slot. Because aliased targets may retain prior pass pixels, writers must
  /// clear with [gpu.LoadAction.clear] or overwrite every pixel. Cross-frame
  /// [framesInFlight] isolation is preserved per slot.
  @internal
  gpu.Texture acquireScoped(TransientTextureDescriptor descriptor) {
    final key = _physicalKey(descriptor);
    final slots = _aliasedPools.putIfAbsent(key, () => <_AliasedSlot>[]);
    _AliasedSlot? chosen;
    for (var i = 0; i < slots.length; i++) {
      if (!slots[i].inUse) {
        chosen = slots[i];
        break;
      }
    }
    if (chosen == null) {
      chosen = _AliasedSlot(framesInFlight);
      slots.add(chosen);
    }
    chosen.inUse = true;
    chosen.lastUsedEpoch = _epoch;
    final texture = chosen.ring[_frame] ??= _allocate(descriptor);
    _activeScopedSlots[texture] = chosen;
    return texture;
  }

  /// Marks a texture obtained from [acquireScoped] free for intra-frame reuse
  /// by subsequent compatible passes. No-op for non-scoped textures.
  @internal
  void releaseScoped(gpu.Texture texture) {
    final slot = _activeScopedSlots.remove(texture);
    if (slot != null) {
      slot.inUse = false;
    }
  }

  /// Releases scoped-alias slots that have not been acquired for at least
  /// [maxIdleFrames] frames (defaults to [framesInFlight] so in-flight GPU
  /// submissions stay safe). Prevents unbounded retention when callers resize
  /// textures across frames.
  @internal
  void pruneUnusedScoped({int? maxIdleFrames}) {
    final limit = maxIdleFrames ?? framesInFlight;
    if (_aliasedPools.isEmpty) return;
    List<TransientTextureDescriptor>? emptyKeys;
    for (final entry in _aliasedPools.entries) {
      final slots = entry.value;
      for (var i = slots.length - 1; i >= 0; i--) {
        final slot = slots[i];
        if (!slot.inUse && _epoch - slot.lastUsedEpoch >= limit) {
          for (final texture in slot.ring) {
            if (texture != null) gpu.gpuHost.releaseTexture(texture);
          }
          slots.removeAt(i);
        }
      }
      if (slots.isEmpty) {
        (emptyKeys ??= []).add(entry.key);
      }
    }
    if (emptyKeys != null) {
      for (final key in emptyKeys) {
        _aliasedPools.remove(key);
      }
    }
  }

  /// Releases all cached textures. The next [acquire] for any descriptor
  /// reallocates. Call when the output size changes so stale-sized
  /// textures aren't kept alive, or to give the memory back under pressure.
  ///
  /// Every texture this pool handed out is invalid afterwards, so call it
  /// between frames. Work already submitted is unaffected.
  void clear() {
    for (final ring in _rings.values) {
      for (final texture in ring) {
        if (texture != null) gpu.gpuHost.releaseTexture(texture);
      }
    }
    _rings.clear();
    for (final slots in _aliasedPools.values) {
      for (final slot in slots) {
        for (final texture in slot.ring) {
          if (texture != null) gpu.gpuHost.releaseTexture(texture);
        }
      }
    }
    _aliasedPools.clear();
    _activeScopedSlots.clear();
  }

  /// Resident bytes of every texture the pool holds, summed across mip chains.
  int get residentBytes {
    var bytes = 0;
    for (final ring in _rings.values) {
      for (final texture in ring) {
        if (texture != null) bytes += gpuTextureBytes(texture);
      }
    }
    for (final slots in _aliasedPools.values) {
      for (final slot in slots) {
        for (final texture in slot.ring) {
          if (texture != null) bytes += gpuTextureBytes(texture);
        }
      }
    }
    return bytes;
  }

  /// The number of textures the pool holds across every descriptor's ring.
  @internal
  int get heldTextureCount {
    var count = _rings.values.fold(
      0,
      (sum, ring) => sum + ring.nonNulls.length,
    );
    for (final slots in _aliasedPools.values) {
      for (final slot in slots) {
        count += slot.ring.nonNulls.length;
      }
    }
    return count;
  }
}

/// Per-frame state handed to every [RenderGraphPass] when the graph
/// executes.
///
/// Carries the frame's transient-uniform allocator (shared by all
/// passes), the [TransientTexturePool], and the [Blackboard]. Steady-state
/// runs share one `gpu.CommandBuffer` across passes via
/// [beginCommandBuffer] and [finishCommandBuffer], submitting once at the end
/// of [RenderGraph.execute] so transient uploads and GPU queue submissions
/// coalesce. Capture runs (with an observer attached) submit per pass so
/// pass-boundary copies observe each pass's output.
class RenderGraphContext {
  RenderGraphContext({
    required this.transientsBuffer,
    required this.texturePool,
    required this.blackboard,
    bool batchCommandBuffers = false,
  }) : _batchCommandBuffers = batchCommandBuffers;

  final TransientWriter transientsBuffer;
  final TransientTexturePool texturePool;
  final Blackboard blackboard;
  final bool _batchCommandBuffers;
  gpu.CommandBuffer? _sharedCommandBuffer;
  bool _flushHookRegistered = false;

  void _flushIfOtherSubmitting(gpu.CommandBuffer? submitting) {
    final shared = _sharedCommandBuffer;
    if (shared == null || identical(shared, submitting)) return;
    flushCommandBuffer();
  }

  void _registerFlushHook() {
    if (_flushHookRegistered) return;
    _flushHookRegistered = true;
    rendererSubmissions.addBeforeFlushHook(_flushIfOtherSubmitting);
  }

  void _unregisterFlushHook() {
    if (!_flushHookRegistered) return;
    _flushHookRegistered = false;
    rendererSubmissions.removeBeforeFlushHook(_flushIfOtherSubmitting);
  }

  final List<gpu.CommandBuffer> _openUnbatchedCommandBuffers = [];

  /// Returns a command buffer for the current pass. When batching is active,
  /// returns the shared frame command buffer; otherwise creates a fresh one.
  gpu.CommandBuffer beginCommandBuffer() {
    if (!_batchCommandBuffers) {
      final created = gpu.gpuContext.createCommandBuffer();
      _openUnbatchedCommandBuffers.add(created);
      return created;
    }
    final existing = _sharedCommandBuffer;
    if (existing != null) return existing;
    final created = gpu.gpuContext.createCommandBuffer();
    _sharedCommandBuffer = created;
    _registerFlushHook();
    return created;
  }

  /// Finishes a pass's work on [commandBuffer]. Submits immediately unless
  /// [commandBuffer] is the shared frame buffer (submitted by
  /// [flushCommandBuffer] at the end of [RenderGraph.execute]).
  void finishCommandBuffer(
    gpu.CommandBuffer commandBuffer, {
    void Function()? onCompleted,
  }) {
    if (identical(commandBuffer, _sharedCommandBuffer) && onCompleted == null) {
      return;
    }
    if (identical(commandBuffer, _sharedCommandBuffer)) {
      _sharedCommandBuffer = null;
      _unregisterFlushHook();
    } else {
      _openUnbatchedCommandBuffers.remove(commandBuffer);
    }
    rendererSubmissions.submit(commandBuffer, onCompleted: onCompleted);
  }

  /// Submits the shared frame command buffer early, if one is open.
  void flushCommandBuffer() {
    final shared = _sharedCommandBuffer;
    if (shared == null) return;
    _sharedCommandBuffer = null;
    _unregisterFlushHook();
    rendererSubmissions.submit(shared);
  }

  void _discardCommandBuffer() {
    final shared = _sharedCommandBuffer;
    _sharedCommandBuffer = null;
    _unregisterFlushHook();
    if (shared != null) {
      gpu.discardCommandBuffer(shared);
    }
    if (_openUnbatchedCommandBuffers.isNotEmpty) {
      for (final unbatched in _openUnbatchedCommandBuffers) {
        gpu.discardCommandBuffer(unbatched);
      }
      _openUnbatchedCommandBuffers.clear();
    }
  }
}

/// A single unit of rendering work in a [RenderGraph].
///
/// Implementations create and submit a `gpu.CommandBuffer` (typically
/// hosting one `gpu.RenderPass` against some render target), reading
/// their inputs from and publishing their outputs to
/// [RenderGraphContext.blackboard]. Passes run in the order they were
/// added to the graph; there is no automatic reordering or culling, so
/// the code building the graph decides which passes to add.
///
/// Named `RenderGraphPass` rather than `RenderPass` to avoid colliding
/// with `gpu.RenderPass` from `package:flutter_gpu`.
abstract class RenderGraphPass {
  /// A short human-readable name, used for debugging and logging.
  String get name;

  /// Records and submits this pass's work, using [context] for transient
  /// uniforms / attachments and to read/publish cross-pass handles.
  void execute(RenderGraphContext context);

  /// The chunks of the engine's base shader bundle this pass draws with
  /// (see `ShaderChunk`). A graph runs once every pass has its own, and a
  /// frame that is still waiting on one is not shown.
  List<String> get shaderChunks => const [];
}

/// A pass that draws nothing and names shader chunks a frame needs, for
/// shaders more than one pass draws with (the debug views, a denoiser).
class ShaderChunkGate extends RenderGraphPass {
  ShaderChunkGate(this.shaderChunks);

  @override
  final List<String> shaderChunks;

  @override
  String get name => 'ShaderChunkGate';

  @override
  void execute(RenderGraphContext context) {}
}

/// An ordered list of [RenderGraphPass]es executed once per frame.
///
/// This is the deliberately-minimal "render graph": passes are run in
/// insertion order, transient render targets come from a shared
/// [TransientTexturePool], and passes communicate through a per-frame
/// [Blackboard]. It does not insert GPU barriers (Flutter GPU handles
/// synchronization internally), alias transient memory, or cull unused
/// passes.
class RenderGraph {
  static final RenderProfileAccumulator _profile = RenderProfileAccumulator();

  final List<RenderGraphPass> _passes = [];
  final Blackboard _blackboard = Blackboard();

  /// Appends [pass] to the end of the execution order.
  void addPass(RenderGraphPass pass) => _passes.add(pass);

  /// Runs every pass in order, using [transientsBuffer] for transient
  /// uniforms and [texturePool] for transient attachments. Each pass
  /// creates and submits its own command buffer. Clears the blackboard
  /// first so state never leaks between frames.
  ///
  /// Every pass is stopwatched and its counter delta recorded into [stats]
  /// (when given), and emitted as a `dart:developer` timeline event when
  /// [RenderStats.timelineEvents] is on. With an [observer] attached (a
  /// capture frame), passes also run against a recording blackboard and
  /// boundaries are reported to it.
  void execute({
    required TransientWriter transientsBuffer,
    required TransientTexturePool texturePool,
    RenderGraphObserver? observer,
    RenderViewStats? stats,
  }) {
    // Nothing runs until every pass has its shaders, so no pass draws on the
    // output of one that could not. The scene holds its last frame meanwhile.
    var shadersReady = true;
    for (final pass in _passes) {
      for (final chunk in pass.shaderChunks) {
        if (!baseShaderChunkReady(chunk)) shadersReady = false;
      }
    }
    if (!shadersReady) {
      shaderChunkMissed = true;
      return;
    }
    _blackboard._clear();
    // An observer that also records draws gets the encoders' draw context
    // and every uniform emplacement for the frame.
    final recorder = observer is DrawRecorder ? observer as DrawRecorder : null;
    final context = RenderGraphContext(
      transientsBuffer: recorder == null
          ? transientsBuffer
          : _RecordingTransientWriter(transientsBuffer, recorder),
      texturePool: texturePool,
      blackboard: observer == null
          ? _blackboard
          : _RecordingBlackboard(_blackboard, observer),
      batchCommandBuffers: observer == null,
    );
    final timeline = RenderStats.timelineEvents;
    final stopwatch = Stopwatch();
    var completed = false;
    try {
      for (var i = 0; i < _passes.length; i++) {
        final pass = _passes[i];
        final passStats = stats == null
            ? null
            : RenderPassStats(name: pass.name, indexInGraph: i);
        if (passStats != null) {
          stats!.passes.add(passStats);
          _passStart.copyFrom(activeRenderCounters);
        }
        observer?.onPassBegin(pass, i);
        if (recorder != null) {
          recorder.clearContext();
          activeDrawRecorder = recorder;
        }
        if (timeline) developer.Timeline.startSync(pass.name);
        stopwatch
          ..reset()
          ..start();
        try {
          pass.execute(context);
        } finally {
          activeDrawRecorder = null;
        }
        stopwatch.stop();
        if (timeline) developer.Timeline.finishSync();
        final elapsed = stopwatch.elapsedMicroseconds;
        // Settle the counters before the observer runs, since a capture copies
        // textures at the pass boundary and those draws are not the pass's.
        if (passStats != null) {
          passStats.cpuMicros = elapsed;
          passStats.counters.setDelta(_passStart, activeRenderCounters);
        }
        observer?.onPassEnd(pass, elapsed);
        if (profileRendering) {
          _profile.add(pass.name, elapsed, trackMax: true);
        }
      }
      completed = true;
    } finally {
      if (completed) {
        context.flushCommandBuffer();
      } else {
        context._discardCommandBuffer();
      }
    }
    if (profileRendering) {
      final snapshot = _profile.endSample();
      if (snapshot == null) return;
      final entries = snapshot.totals.keys.toList()
        ..sort((a, b) => snapshot.totals[b]!.compareTo(snapshot.totals[a]!));
      final summary = entries
          .map(
            (name) =>
                '${name}_mean_us=${snapshot.mean(name)} '
                '${name}_max_us=${snapshot.max(name)}',
          )
          .join(' ');
      // ignore: avoid_print
      print('FLUTTER_SCENE_PROFILE $summary');
    }
  }

  static final RenderCounters _passStart = RenderCounters();
}
