import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// Whether GPU commands execute while passes are encoded (the WebGL2 backend)
// rather than after submission. Decides the default transients strategy.
import 'package:scene_3d/src/render/transients_execution_native.dart'
    if (dart.library.js_interop) 'package:scene_3d/src/render/transients_execution_web.dart';

/// Tracks GPU completion of command buffers submitted by the renderer.
///
/// Submissions are recorded with monotonically increasing ids and marked
/// done from the command buffer completion callback. [completedThrough]
/// reports the highest id such that all submissions up to and including it
/// have completed, regardless of the order in which individual command
/// buffers finish.
class GpuSubmissionTracker {
  int _lastId = 0;
  final SplayTreeSet<int> _pending = SplayTreeSet<int>();
  final List<void Function()> _beforeUpload = [];
  final List<void Function(int id)> _beforeSubmit = [];
  final List<void Function(gpu.CommandBuffer? submitting)> _beforeFlush = [];

  /// Registers [listener] to run just before every submission records (even
  /// nested flushes) so staged CPU bytes upload before any batch hits the GPU.
  void addBeforeUploadListener(void Function() listener) {
    _beforeUpload.add(listener);
  }

  /// Registers [hook] to flush an open batched command buffer before any
  /// standalone [submit] runs, keeping GPU execution and transient block
  /// stamps ordered. [hook] gets the command buffer being submitted, or null
  /// when the submission has none.
  void addBeforeFlushHook(void Function(gpu.CommandBuffer? submitting) hook) {
    _beforeFlush.add(hook);
  }

  void removeBeforeFlushHook(
    void Function(gpu.CommandBuffer? submitting) hook,
  ) {
    _beforeFlush.remove(hook);
  }

  /// The id of the most recent submission.
  int get latestSubmission => _lastId;

  /// The highest id such that all submissions up to and including it have
  /// completed.
  int get completedThrough => _pending.isEmpty ? _lastId : _pending.first - 1;

  /// Registers [listener] to run just before every submission, with the id
  /// the submission will get. Transient arenas use this to upload and seal
  /// their staged blocks so the submitted work reads complete data.
  void addBeforeSubmitListener(void Function(int id) listener) {
    _beforeSubmit.add(listener);
  }

  // Ids of the last submission of recent frames, oldest first. A frame that
  // submitted nothing (one the scene paced by re-presenting) adds no entry.
  final List<int> _frameEnds = [];
  // The display frame each of [_frameEnds] rendered for.
  final List<Object?> _frameKeys = [];
  static const int _frameHistory = 8;
  Object? _displayFrame;

  /// Starts a render for the display frame [key]. Renders sharing a non-null
  /// key (several scenes painting in one vsync) end as one frame, and
  /// [priorFramesInFlight] leaves that frame out, so each of them makes the
  /// same pacing decision.
  void beginFrame(Object? key) {
    _displayFrame = key;
  }

  /// Marks the end of a frame's submissions, so [framesInFlight] can count
  /// whole frames the GPU has not finished.
  void endFrame() {
    _endedFrames++;
    if (_frameEnds.isNotEmpty && _frameEnds.last == _lastId) return;
    if (_pending.isEmpty && _frameEnds.isEmpty) return;
    if (_displayFrame != null &&
        _frameKeys.isNotEmpty &&
        _frameKeys.last == _displayFrame) {
      _frameEnds.last = _lastId;
      return;
    }
    _frameEnds.add(_lastId);
    _frameKeys.add(_displayFrame);
    if (_frameEnds.length > _frameHistory) {
      _frameEnds.removeAt(0);
      _frameKeys.removeAt(0);
    }
  }

  /// How many frames have ended, for work a geometry spreads over frames.
  int get endedFrames => _endedFrames;
  int _endedFrames = 0;

  /// Ended frames whose last submission has not completed.
  int get framesInFlight => _countInFlight(null);

  /// [framesInFlight] without the current display frame's own renders.
  int get priorFramesInFlight => _countInFlight(_displayFrame);

  int _countInFlight(Object? skip) {
    final done = completedThrough;
    var count = 0;
    for (var i = 0; i < _frameEnds.length; i++) {
      if (skip != null && _frameKeys[i] == skip) continue;
      if (_frameEnds[i] > done) count++;
    }
    return count;
  }

  int _flushingDepth = 0;
  bool _deferredBeforeSubmit = false;

  /// Submits [commandBuffer] and records it for completion tracking, calling
  /// [onCompleted] once the GPU finishes it.
  void submit(gpu.CommandBuffer commandBuffer, {void Function()? onCompleted}) {
    final int id = _recordAfterFlushHooks(commandBuffer);
    try {
      commandBuffer.submit(
        completionCallback: (_) {
          complete(id);
          onCompleted?.call();
        },
      );
    } catch (_) {
      // A submission that never reaches the GPU never completes, and a
      // pending id would hold framesInFlight up for good.
      complete(id);
      rethrow;
    }
  }

  /// Runs the before-flush hooks as [submit] does, then records a submission
  /// without a command buffer.
  @visibleForTesting
  int recordAfterFlushHooks() => _recordAfterFlushHooks(null);

  int _recordAfterFlushHooks(gpu.CommandBuffer? submitting) {
    if (_beforeFlush.isNotEmpty && _flushingDepth == 0) {
      _flushingDepth++;
      try {
        for (final hook in List.of(_beforeFlush)) {
          hook(submitting);
        }
      } catch (_) {
        // If a nested flush recorded a submission before throwing, seal its
        // transient blocks against that id before unwinding.
        if (_deferredBeforeSubmit) {
          _deferredBeforeSubmit = false;
          _notifyBeforeSubmit(_lastId);
        }
        rethrow;
      } finally {
        _flushingDepth--;
      }
    }
    return record();
  }

  /// Records a submission without a command buffer. Prefer [submit].
  @visibleForTesting
  int record() {
    final int id = _lastId + 1;
    // Always upload staged transient bytes before this submission hits the
    // GPU, including when flushing a shared batch from inside a pre-flush
    // hook; defer only sealing/stamping to the outer submission (N+1) so
    // blocks already staged for the outer helper stay pinned until both
    // submissions complete.
    _uploadStaged();
    if (_flushingDepth > 0) {
      _deferredBeforeSubmit = true;
    } else {
      _deferredBeforeSubmit = false;
      _notifyBeforeSubmit(id);
    }
    _lastId = id;
    _pending.add(id);
    return id;
  }

  // A backend may submit a pass before the logical command buffer ends.
  // Upload now, but keep every block pinned until the next submission.
  void _uploadStaged() {
    for (final listener in _beforeUpload) {
      listener();
    }
  }

  void _notifyBeforeSubmit(int id) {
    for (final listener in _beforeSubmit) {
      listener(id);
    }
  }

  final List<void Function()> _onCompleted = [];

  /// Registers [listener] to run after any submission completes.
  void addCompletionListener(void Function() listener) {
    _onCompleted.add(listener);
  }

  void removeCompletionListener(void Function() listener) {
    _onCompleted.remove(listener);
  }

  /// Marks a recorded submission as completed.
  @visibleForTesting
  void complete(int id) {
    _pending.remove(id);
    for (final listener in List.of(_onCompleted)) {
      listener();
    }
  }
}

/// The tracker for every command buffer the renderer submits.
final GpuSubmissionTracker rendererSubmissions = _rendererTracker();

// TODO(flutter-gpu-pass-ending): drop the split hook once the engine floor is
// Flutter 3.53.
GpuSubmissionTracker _rendererTracker() {
  final tracker = GpuSubmissionTracker();
  gpu.beforeCommandBufferSplit = tracker._uploadStaged;
  return tracker;
}

/// A marker for an upload that submits on its own (a texture overwrite),
/// for [uploadHasLanded]. The renderer's next submission completes only
/// after everything queued before it, so its completion shows the upload
/// landed.
///
/// TODO(vulkan-vertex-barrier): vertex shaders read a static texture only
/// once its upload lands, since Impeller's Vulkan backend never makes an
/// upload visible to the vertex stage (flutter/flutter#193371, fixed by
/// flutter/flutter#197569). Drop the gate once the minimum Flutter has it.
int markUpload() => rendererSubmissions.latestSubmission + 1;

/// Whether the upload [marker] names has landed. When not, a scene repaints
/// once it does (see [takeUploadLanding]).
bool uploadHasLanded(int marker) {
  if (rendererSubmissions.completedThrough >= marker) return true;
  if (marker > _awaitedUpload) _awaitedUpload = marker;
  return false;
}

int _awaitedUpload = 0;
Completer<void>? _uploadLanding;

/// Completes once every upload a draw waited on this frame has landed, or
/// null when none waited. A scene repaints on it, so a draw that skipped its
/// upload does not stay hidden in a scene that otherwise holds still.
Future<void>? takeUploadLanding() {
  if (rendererSubmissions.completedThrough >= _awaitedUpload) return null;
  final pending = _uploadLanding;
  if (pending != null) return pending.future;
  final landing = _uploadLanding = Completer<void>();
  void check() {
    if (rendererSubmissions.completedThrough < _awaitedUpload) return;
    rendererSubmissions.removeCompletionListener(check);
    _uploadLanding = null;
    landing.complete();
  }

  rendererSubmissions.addCompletionListener(check);
  return landing.future;
}

/// How many `beginFrame` calls a pooled transient buffer may sit unused
/// before it is released. Pools reuse their most recently used buffer first,
/// so a steady workload keeps cycling the same buffers and never allocates,
/// while buffers left over from a spike go idle and age out.
///
/// Sizing the idle pool to recent usage instead churned: how many buffers
/// are idle at a given moment depends on when the GPU completes in-flight
/// frames, and `beginFrame` runs once per rendered view (not per frame) and
/// on paced frames that render nothing, so every such rule dropped buffers
/// the next frame needed.
const int kTransientIdleFrames = 240;

/// Destination for per-frame transient GPU data (uniform blocks, instance
/// vertex data). Emplaced data is valid for the current frame only.
///
/// {@category Rendering}
abstract interface class TransientWriter {
  /// Appends [bytes] and returns a view referencing them, aligned per the
  /// writer's purpose. The view must only be used by work submitted this
  /// frame.
  gpu.BufferView emplace(ByteData bytes);
}

final Expando<ByteData> _scratchBytes = Expando('scratch bytes');

/// A byte view of the long-lived [scratch], made once and reused, for
/// emplacing the same scratch list every draw without a view per call.
///
/// Only pass a list that outlives the call. Each new list leaves an entry.
ByteData scratchBytesOf(TypedData scratch) =>
    _scratchBytes[scratch] ??= ByteData.sublistView(scratch);

/// A [TransientWriter] with the renderer's per-frame lifecycle. Implemented
/// by [TransientArena] (deferred-execution backends) and
/// [ImmediatePoolTransients] (the immediate-execution WebGL2 backend); the
/// engine's shared instances pick per platform via [createFrameTransients].
abstract interface class FrameTransients implements TransientWriter {
  /// Recycles completed buffers and resets frame stats. Called once per
  /// frame from the render setup.
  void beginFrame();

  /// [emplace] for [data] kept in its own element type. The web backends
  /// upload by element type, so this skips the byte-wise copy a `ByteData`
  /// view of a `Float32List` costs under dart2wasm.
  gpu.BufferView emplaceTyped(TypedData data);
}

/// Per-emplacement pooled transients for the immediate-execution WebGL2
/// backend.
///
/// GL commands run while passes are encoded, so emplaced bytes must be
/// device-resident before the caller binds the returned view, and a buffer
/// written while earlier draws reference it forces the browser to ghost
/// (copy) it, which dominated per-draw cost before per-emplacement buffers
/// were introduced. Every emplacement therefore gets its own small device
/// buffer (sized to the next power-of-two class), written exactly once via
/// `overwrite` before the view is returned and never touched again while in
/// flight. Buffers recycle through a completion-gated pool per size class
/// and are released after [kTransientIdleFrames] unused frames, the same
/// policies as [TransientArena].
///
/// With [vertexData], buffers are geometry buffers, which the web backends
/// create as typed vertex buffers whose uploads skip the staging mirror.
/// The pool is then only for vertex-rate data, such as instance transforms.
class ImmediatePoolTransients implements FrameTransients {
  ImmediatePoolTransients(this._tracker, {this.vertexData = false}) {
    _tracker.addBeforeSubmitListener(_onBeforeSubmit);
  }

  final bool vertexData;

  /// The smallest pooled buffer size; tiny uniform blocks share this class.
  static const int kMinBufferLengthInBytes = 512;

  final GpuSubmissionTracker _tracker;

  /// Buffers handed out since the last submission; stamped by it.
  final List<_TransientBlock> _used = [];

  /// Stamped buffers in submission order, awaiting completion.
  final ListQueue<_TransientBlock> _pending = ListQueue();

  /// Completed buffers, newest last within each size class.
  final Map<int, List<_TransientBlock>> _available = {};

  int _frame = 0;
  int _completed = 0;

  /// Total live buffers. For tests.
  @visibleForTesting
  int get bufferCount =>
      _used.length +
      _pending.length +
      _available.values.fold(0, (total, blocks) => total + blocks.length);

  /// Device buffers every [ImmediatePoolTransients] has created. For tests
  /// that check steady-state rendering allocates nothing.
  @visibleForTesting
  static int buffersCreated = 0;

  static int _sizeClassFor(int length) {
    var size = kMinBufferLengthInBytes;
    while (size < length) {
      size <<= 1;
    }
    return size;
  }

  @override
  gpu.BufferView emplace(ByteData bytes) => emplaceTyped(bytes);

  @override
  gpu.BufferView emplaceTyped(TypedData data) {
    final length = data.lengthInBytes;
    final sizeClass = _sizeClassFor(length);
    _promoteCompleted();

    // Most recently used first, so surplus buffers age out.
    final available = _available[sizeClass];
    final block = available != null && available.isNotEmpty
        ? available.removeLast()
        : _TransientBlock(_createBuffer(sizeClass), sizeClass, false);
    block.lastUsed = _frame;
    _used.add(block);

    // Device-resident before the view is returned: the immediate backend
    // consumes it as soon as the caller binds and draws.
    final uploaded = vertexData
        ? gpu.writeGeometryData(block.device, data, destinationOffsetInBytes: 0)
        : block.device.overwrite(
            data is ByteData ? data : ByteData.sublistView(data),
          );
    if (!uploaded) {
      debugPrint(
        'ImmediatePoolTransients: failed to upload $length bytes to a '
        '$sizeClass-byte transient buffer.',
      );
    }
    return gpu.BufferView(
      block.device,
      offsetInBytes: 0,
      lengthInBytes: length,
    );
  }

  gpu.DeviceBuffer _createBuffer(int length) {
    buffersCreated++;
    if (vertexData) return gpu.createGeometryBuffers(length, 0).vertex;
    return gpu.gpuContext.createDeviceBuffer(
      gpu.StorageMode.hostVisible,
      length,
    );
  }

  void _onBeforeSubmit(int id) {
    _promoteCompleted();
    for (final block in _used) {
      block.stamp = id;
      if (id <= _completed) {
        (_available[block.length] ??= []).add(block);
      } else {
        _pending.addLast(block);
      }
    }
    _used.clear();
  }

  void _promoteCompleted() {
    final completed = _tracker.completedThrough;
    if (completed == _completed) return;
    _completed = completed;
    while (_pending.isNotEmpty && _pending.first.stamp <= completed) {
      final block = _pending.removeFirst();
      (_available[block.length] ??= []).add(block);
    }
  }

  @override
  void beginFrame() {
    _onBeforeSubmit(_tracker.latestSubmission);
    _frame++;
    for (final blocks in _available.values) {
      blocks.removeWhere((block) => block.retireIfIdle(_completed, _frame));
    }
  }
}

/// Creates the platform-default [FrameTransients]: a staged, block-based
/// [TransientArena] where GPU work executes after submission, and a
/// per-emplacement [ImmediatePoolTransients] where GL commands execute at
/// encode time and a bound buffer can never be written again. [vertexData]
/// marks a pool that only ever holds vertex-rate data.
FrameTransients createFrameTransients(
  GpuSubmissionTracker tracker, {
  int? alignment,
  bool vertexData = false,
}) => immediateGpuExecution
    ? ImmediatePoolTransients(tracker, vertexData: vertexData)
    : TransientArena(tracker, alignment: alignment);

/// A completion-aware bump allocator for per-frame transient GPU data.
///
/// Emplacements are staged CPU-side into fixed-size blocks and returned as
/// views of the block's device buffer. Just before each command buffer
/// submission (via [GpuSubmissionTracker.addBeforeSubmitListener]), every
/// open block uploads its used range in a single write and is sealed; the
/// next emplacement opens a fresh block. A sealed block's device buffer is
/// never written again until the GPU work referencing it completes and the
/// block is recycled, so in-flight frames can never observe a partial or
/// overwritten buffer, no backend ever needs to ghost (copy) a buffer on
/// write, and per-emplacement device writes collapse into one write per
/// block per submitting pass.
///
/// Blocks are pooled: reuse is gated on the tracker's completion watermark,
/// the pool grows with actual GPU queue depth, and blocks unused for
/// [kTransientIdleFrames] are released so memory shrinks back after load
/// spikes. Requests larger than [blockLengthInBytes] use pooled
/// power-of-two size classes so a changing visible-instance count does not
/// allocate a new CPU/GPU buffer every frame.
class TransientArena implements FrameTransients {
  TransientArena(
    this._tracker, {
    int? alignment,
    this.blockLengthInBytes = kDefaultBlockLengthInBytes,
  }) : _alignmentOverride = alignment {
    _tracker.addBeforeUploadListener(_uploadActive);
    _tracker.addBeforeSubmitListener(_onBeforeSubmit);
  }

  /// The default block size. Small enough that sealing a barely-used block
  /// per pass is cheap, large enough that heavy frames don't roll over
  /// constantly.
  static const int kDefaultBlockLengthInBytes = 256 * 1024;

  final GpuSubmissionTracker _tracker;
  final int blockLengthInBytes;

  /// Emplacement alignment. When null, the GPU context's minimum uniform
  /// alignment is used (resolved lazily; the context itself initializes on
  /// the raster thread after startup on some backends).
  final int? _alignmentOverride;
  int? _resolvedAlignment;
  int get _alignment =>
      _resolvedAlignment ??
      (_resolvedAlignment =
          _alignmentOverride ?? gpu.gpuContext.minimumUniformByteAlignment);

  /// Single CPU staging buffer shared by whichever block is open for writing.
  /// Sealed in-flight blocks hold only their GPU [DeviceBuffer], never a CPU
  /// staging mirror, so queued frames cannot accumulate megabytes of CPU heap.
  late final TransientStagingBuffer _staging = TransientStagingBuffer(
    blockLengthInBytes,
  );

  /// The single open block currently accumulating writes in [_staging], or
  /// null until the next emplacement opens one.
  _TransientBlock? _active;

  /// Blocks already uploaded since the last submission (rolled-over or
  /// oversize), waiting for [_onBeforeSubmit] to stamp them.
  final List<_TransientBlock> _pendingStamp = [];

  /// Sealed blocks whose GPU work has not necessarily completed. Reused once
  /// the tracker's watermark passes their stamp.
  final List<_TransientBlock> _sealed = [];

  int _frame = 0;

  /// Total pooled blocks (open + pending stamp + sealed). For tests.
  @visibleForTesting
  int get blockCount =>
      (_active != null ? 1 : 0) + _pendingStamp.length + _sealed.length;

  /// Device buffers every [TransientArena] has created. For tests that
  /// check steady-state rendering allocates nothing.
  @visibleForTesting
  static int buffersCreated = 0;

  /// Begins a new frame: applies the shrink policy and resets frame stats.
  /// Open blocks from the previous frame (possible when a frame emplaced
  /// data but submitted nothing) seal with the latest submission stamp, so
  /// they stay safe against any in-flight work.
  @override
  void beginFrame() {
    _onBeforeSubmit(_tracker.latestSubmission);
    _frame++;
    final completed = _tracker.completedThrough;
    _sealed.removeWhere((block) => block.retireIfIdle(completed, _frame));
  }

  /// Decides where an emplacement of [length] lands: at the aligned offset
  /// within the current block, or at 0 in a fresh block when the write's END
  /// would cross the block's capacity. The full write length participates in
  /// the bounds check; checking only the aligned start (the flutter_gpu
  /// HostBuffer bug) hands out views that overrun the buffer.
  @visibleForTesting
  static ({bool rollOver, int offset}) planEmplacement({
    required int cursor,
    required int alignment,
    required int length,
    required int blockLength,
  }) {
    final misalignment = cursor % alignment;
    final aligned = misalignment == 0
        ? cursor
        : cursor + alignment - misalignment;
    if (aligned + length > blockLength) {
      return (rollOver: true, offset: 0);
    }
    return (rollOver: false, offset: aligned);
  }

  @override
  gpu.BufferView emplaceTyped(TypedData data) => emplace(_bytesOf(data));

  // A byte view of [data], memoized for the last list. Non-instanced draws
  // pack into one reused scratch list, so consecutive draws share the view.
  ByteData _bytesOf(TypedData data) {
    if (data is ByteData) return data;
    if (identical(data, _lastTyped)) return _lastTypedBytes!;
    _lastTyped = data;
    return _lastTypedBytes = ByteData.sublistView(data);
  }

  TypedData? _lastTyped;
  ByteData? _lastTypedBytes;

  @override
  gpu.BufferView emplace(ByteData bytes) {
    final length = bytes.lengthInBytes;
    if (length > blockLengthInBytes) {
      return _emplaceOversize(bytes);
    }

    // Same math as [planEmplacement], inlined so the per-draw path builds no
    // record.
    var block = _active;
    var offset = 0;
    if (block != null) {
      final alignment = _alignment;
      final cursor = _staging.cursor;
      final misalignment = cursor % alignment;
      offset = misalignment == 0 ? cursor : cursor + alignment - misalignment;
      if (offset + length > block.length) {
        _uploadActive();
        block = null;
      }
    }
    if (block == null) {
      block = _acquireBlock(blockLengthInBytes);
      _active = block;
      _staging.cursor = 0;
      offset = 0;
    }

    _staging.stage(offset, bytes);
    _staging.cursor = offset + length;
    return gpu.BufferView(
      block.device,
      offsetInBytes: offset,
      lengthInBytes: length,
    );
  }

  gpu.BufferView _emplaceOversize(ByteData bytes) {
    final length = bytes.lengthInBytes;
    final capacity = _oversizeSizeClass(length);
    final block = _acquireBlock(capacity, oversize: true);
    final ok = gpu.writeGeometryData(
      block.device,
      bytes,
      destinationOffsetInBytes: 0,
    );
    if (!ok) {
      debugPrint(
        'TransientArena: failed to upload $length bytes to a '
        '$capacity-byte oversize transient block.',
      );
    }
    block.device.flush(offsetInBytes: 0, lengthInBytes: length);
    _pendingStamp.add(block);
    return gpu.BufferView(
      block.device,
      offsetInBytes: 0,
      lengthInBytes: length,
    );
  }

  int _oversizeSizeClass(int length) {
    var capacity = blockLengthInBytes;
    while (capacity < length) {
      capacity <<= 1;
    }
    return capacity;
  }

  /// Reuses a completed pooled block, most recently used first so surplus
  /// blocks age out, or creates a new one.
  _TransientBlock _acquireBlock(int length, {bool oversize = false}) {
    final completed = _tracker.completedThrough;
    for (var i = _sealed.length - 1; i >= 0; i--) {
      final block = _sealed[i];
      if (block.stamp > completed) continue;
      if (block.oversize != oversize) continue;
      if (block.length != length) continue;
      _sealed.removeAt(i);
      block.lastUsed = _frame;
      return block;
    }
    buffersCreated++;
    // Unshadowed on WebGPU (staging already lives in [_staging]); plain
    // host-visible DeviceBuffer on native backends.
    final device = gpu.createGeometryBuffers(length, 0).vertex;
    return _TransientBlock(device, length, oversize)..lastUsed = _frame;
  }

  /// Uploads [_active] into its GPU buffer and queues it for stamping on the
  /// next submission.
  void _uploadActive() {
    final block = _active;
    if (block == null) return;
    _active = null;
    final used = _staging.cursor;
    _staging.cursor = 0;
    if (used > 0) {
      final alignedBytes = (used + 3) & ~3;
      final TypedData source = alignedBytes <= block.length
          ? Uint32List.sublistView(_staging.words, 0, alignedBytes >> 2)
          : ByteData.sublistView(_staging.staging, 0, used);
      final ok = gpu.writeGeometryData(
        block.device,
        source,
        destinationOffsetInBytes: 0,
      );
      if (!ok) {
        // A failed upload must not throw mid-encode (an aborted frame is
        // strictly worse than one pass reading zeroes); it also cannot
        // happen by construction (the staged range always fits the buffer).
        debugPrint(
          'TransientArena: failed to upload $used bytes to a '
          '${block.length}-byte transient block.',
        );
      }
      block.device.flush(offsetInBytes: 0, lengthInBytes: used);
    }
    _pendingStamp.add(block);
  }

  /// Uploads and seals every open block. Runs just before each submission,
  /// so the submitted work reads fully-written buffers; [id] is the
  /// submission being recorded, which is the last one that may reference
  /// these blocks.
  void _onBeforeSubmit(int id) {
    _uploadActive();
    for (final block in _pendingStamp) {
      block.stamp = id;
      _sealed.add(block);
    }
    _pendingStamp.clear();
  }
}

/// CPU staging for a [TransientArena] block, backed by 32-bit words.
///
/// Word storage keeps staging copies whole-word under dart2wasm, where 32-bit
/// access to a byte-backed list is much slower.
@visibleForTesting
class TransientStagingBuffer {
  TransientStagingBuffer(this.capacity)
    : assert(capacity >= 0),
      words = Uint32List((capacity + 3) >> 2) {
    final full = ByteData.sublistView(words);
    staging = (capacity & 3) == 0
        ? full
        : ByteData.sublistView(full, 0, capacity);
    if (!kIsWasm) {
      _bytes = words.buffer.asUint8List(0, capacity);
    }
  }

  /// Above this size on non-Wasm runtimes, `Uint8List.setRange` beats a Dart
  /// word loop; uniform blocks stay below it and avoid allocating a view.
  static const int _wordCopyLimit = 1024;

  final int capacity;
  final Uint32List words;
  late final ByteData staging;
  Uint8List? _bytes;

  /// Bytes staged so far while open; reset when sealed.
  int cursor = 0;

  /// Copies [bytes] into [words] at byte [offset].
  void stage(int offset, ByteData bytes) {
    final byteLength = bytes.lengthInBytes;
    if (!kIsWasm && byteLength > _wordCopyLimit) {
      _bytes!.setRange(
        offset,
        offset + byteLength,
        bytes.buffer.asUint8List(bytes.offsetInBytes, byteLength),
      );
      return;
    }
    if ((offset & 3) == 0) {
      final dstWord = offset >> 2;
      final wordCount = byteLength >> 2;
      for (var i = 0; i < wordCount; i++) {
        words[dstWord + i] = bytes.getUint32(i << 2, Endian.host);
      }
      for (var b = wordCount << 2; b < byteLength; b++) {
        staging.setUint8(offset + b, bytes.getUint8(b));
      }
      return;
    }
    final endOffset = offset + byteLength;
    var dstPos = offset;
    var srcPos = 0;
    while (dstPos < endOffset && (dstPos & 3) != 0) {
      staging.setUint8(dstPos, bytes.getUint8(srcPos));
      dstPos++;
      srcPos++;
    }
    final middleWords = (endOffset - dstPos) >> 2;
    final dstWord = dstPos >> 2;
    for (var i = 0; i < middleWords; i++) {
      words[dstWord + i] = bytes.getUint32(srcPos, Endian.host);
      srcPos += 4;
    }
    dstPos += middleWords << 2;
    while (dstPos < endOffset) {
      staging.setUint8(dstPos, bytes.getUint8(srcPos));
      dstPos++;
      srcPos++;
    }
  }
}

class _TransientBlock {
  _TransientBlock(this.device, this.length, this.oversize);

  final gpu.DeviceBuffer device;
  final int length;
  final bool oversize;

  /// Releases the device buffer when no submitted work still reads it and it
  /// has sat unused past [kTransientIdleFrames], returning whether it did.
  bool retireIfIdle(int completed, int frame) {
    if (stamp > completed || frame - lastUsed <= kTransientIdleFrames) {
      return false;
    }
    gpu.gpuHost.releaseBuffer(device);
    return true;
  }

  /// The last submission id that may reference this block's device buffer.
  int stamp = 0;

  /// The owner's frame count when this block was last handed out.
  int lastUsed = 0;
}

/// The renderer's per-frame uniform transients (alignment resolved from the
/// GPU context's minimum uniform alignment).
final FrameTransients uniformTransients = createFrameTransients(
  rendererSubmissions,
);

/// The renderer's per-frame instance-rate vertex transients. Vertex fetch
/// needs only element alignment; 16 bytes covers a vec4 column.
final FrameTransients instanceTransients = createFrameTransients(
  rendererSubmissions,
  alignment: 16,
  vertexData: true,
);
