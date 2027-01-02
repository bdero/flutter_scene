import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/chunked_shader_library.dart';
import 'package:scene3d/src/render/render_pass_compat.dart'
    show applyMaterialBlendState, bindVertexBufferCompat, drawCompat;
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/geometry/vertex_layout.dart';
import 'package:scene3d/src/light.dart';
import 'package:scene3d/src/fmat/material_registry.dart' show fmatSourcePathOf;
import 'package:scene3d/src/material/blend_state.dart';
import 'package:scene3d/src/material/material_blending.dart';
import 'package:scene3d/src/material/instance_attributes.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/material/engine_lighting.dart';
import 'package:scene3d/src/material/shader_interface.dart';
import 'package:scene3d/src/render/projection_params.dart';
import 'package:scene3d/src/render/custom_render_pass.dart';
import 'package:scene3d/src/render/depth_raster.dart';
import 'package:scene3d/src/render/debug_view.dart';
import 'package:scene3d/src/render/draw_recorder.dart';
import 'package:scene3d/src/mesh_draw.dart';
import 'package:scene3d/src/render/mesh_draw_selection.dart';
import 'package:scene3d/src/render/instance_packing.dart';
import 'package:scene3d/src/render/lod.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/render/render_profile.dart';
import 'package:scene3d/src/render/render_stats.dart';
import 'package:scene3d/src/render/viewport_camera.dart';
import 'package:scene3d/src/clipping.dart' show clipInUse;
import 'package:scene3d/src/render/clip_state.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/draw_sorter.dart';
import 'package:scene3d/src/render/instance_batching.dart';
import 'package:scene3d/src/shaders.dart';
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/node.dart' show Node;

/// A deferred opaque draw. Holds the [RenderItem] (instanced or not), its
/// resolved pipeline, a per-pipeline grouping key, and the camera
/// distance, all captured when [SceneEncoder.submit] is called.
base class _OpaqueRecord implements OpaqueBatchRecord {
  _OpaqueRecord(
    RenderItem item,
    Geometry geometry,
    Material material,
    this.fade,
    gpu.RenderPipeline pipeline,
    this.coveragePipeline,
    this.pipelineKey,
    this.windingFlipped,
  ) : _item = item,
      _geometry = geometry,
      _material = material,
      _pipeline = pipeline,
      geometryKey = identityHashCode(geometry),
      materialKey = identityHashCode(material);
  RenderItem? _item;
  RenderItem get item => _item!;
  @override
  bool get hasDrawSelector => hasMeshDrawSelector(item);
  // The geometry and material to draw, which differ from the item's own when
  // a level of detail was selected.
  Geometry? _geometry;
  @override
  Geometry get geometry => _geometry!;
  Material? _material;
  @override
  Material get material => _material!;
  // LOD cross-fade coverage for this draw (1 when not fading); see
  // [Material.lodFade].
  @override
  late double fade;
  gpu.RenderPipeline? _pipeline;
  @override
  gpu.RenderPipeline get pipeline => _pipeline!;
  // The coverage pre-draw's pipeline for a surface that cuts itself out, or
  // null when the draw covers its whole geometry.
  gpu.RenderPipeline? coveragePipeline;
  late int pipelineKey;
  late bool windingFlipped;

  void reset(
    RenderItem item,
    Geometry geometry,
    Material material,
    double fade,
    gpu.RenderPipeline pipeline,
    gpu.RenderPipeline? coveragePipeline,
    int pipelineKey,
    bool windingFlipped,
  ) {
    _item = item;
    _geometry = geometry;
    _material = material;
    this.fade = fade;
    _pipeline = pipeline;
    this.coveragePipeline = coveragePipeline;
    this.pipelineKey = pipelineKey;
    this.windingFlipped = windingFlipped;
    geometryKey = identityHashCode(geometry);
    materialKey = identityHashCode(material);
  }

  // Identity sort keys, cached at submit time rather than recomputed per
  // comparison. The opaque sort reads them O(n log n) times, and
  // identityHashCode is a runtime call that installs a hash in the object
  // header on first use, so computing them once per record keeps the
  // comparator to plain integer compares.
  late int geometryKey;
  late int materialKey;
  @override
  int get lightListOffset => item.lightListOffset;
  @override
  int get lightListCount => item.lightListCount;
  @override
  int get lightChannelMask => item.lightChannelMask;
  @override
  bool get receivesShadows => item.receivesShadows;
  @override
  Object? get jointsTexture => item.jointsTexture;
  @override
  Object? get morphWeights => item.morphWeights;

  void release() {
    _item = null;
    _geometry = null;
    _material = null;
    _pipeline = null;
  }
}

/// A deferred translucent draw. Instanced draws retain their item so their
/// transforms can be sorted while the instance buffer is packed.
base class _TranslucentRecord {
  _TranslucentRecord(
    RenderItem item,
    Matrix4 worldTransform,
    Geometry geometry,
    Material material,
    this.fade,
    gpu.RenderPipeline pipeline,
    this.depth,
    this.windingFlipped,
    this.lightListOffset,
    this.lightListCount,
    this.jointsTexture,
    this.jointsTextureWidth,
  ) : _item = item,
      _worldTransform = worldTransform,
      _geometry = geometry,
      _material = material,
      _pipeline = pipeline;
  RenderItem? _item;
  RenderItem get item => _item!;
  Matrix4? _worldTransform;
  Matrix4 get worldTransform => _worldTransform!;
  Geometry? _geometry;
  Geometry get geometry => _geometry!;
  Material? _material;
  Material get material => _material!;
  late double fade;
  gpu.RenderPipeline? _pipeline;
  gpu.RenderPipeline get pipeline => _pipeline!;
  late double depth;
  late bool windingFlipped;
  // The owning item's punctual-light slice, captured at submit time.
  late int lightListOffset;
  late int lightListCount;
  // The owning item's joints texture, applied to the geometry right before
  // this draw so skinned items sharing one geometry keep their own skeleton.
  late gpu.Texture? jointsTexture;
  late int jointsTextureWidth;
  Rect2D? screenBounds;
  Rect2D? sceneColorSampleBounds;
  // The pre-draw's pipeline when the user clip planes cut this draw.
  gpu.RenderPipeline? coveragePipeline;

  void reset(
    RenderItem item,
    Matrix4 worldTransform,
    Geometry geometry,
    Material material,
    double fade,
    gpu.RenderPipeline pipeline,
    double depth,
    bool windingFlipped,
    int lightListOffset,
    int lightListCount,
    gpu.Texture? jointsTexture,
    int jointsTextureWidth,
  ) {
    _item = item;
    _worldTransform = worldTransform;
    _geometry = geometry;
    _material = material;
    this.fade = fade;
    _pipeline = pipeline;
    this.depth = depth;
    this.windingFlipped = windingFlipped;
    this.lightListOffset = lightListOffset;
    this.lightListCount = lightListCount;
    this.jointsTexture = jointsTexture;
    this.jointsTextureWidth = jointsTextureWidth;
    coveragePipeline = null;
  }

  void release() {
    coveragePipeline = null;
    _item = null;
    _worldTransform = null;
    _geometry = null;
    _material = null;
    _pipeline = null;
    jointsTexture = null;
    screenBounds = null;
    sceneColorSampleBounds = null;
  }
}

const int _transmissionCoverageColumns = 32;
const int _transmissionCoverageRows = 32;

/// Maximum accumulated scene-color batches emitted in one frame, and the
/// default and upper bound of `Scene.sceneColorCaptureBatches`.
/// {@category Rendering}
const int maxSceneColorCaptureBatches = 8;

base class _ScreenCoverage {
  _ScreenCoverage(this.viewport);

  final Size2D viewport;
  final Uint32List _rows = Uint32List(_transmissionCoverageRows);

  bool overlaps(Rect2D bounds) {
    final cells = _cells(bounds);
    final mask = _columnMask(cells.left, cells.right);
    for (var row = cells.top; row <= cells.bottom; row++) {
      if ((_rows[row] & mask) != 0) return true;
    }
    return false;
  }

  void add(Rect2D bounds) {
    final cells = _cells(bounds);
    final left = cells.left > 0 ? cells.left - 1 : 0;
    final right = cells.right + 1 < _transmissionCoverageColumns
        ? cells.right + 1
        : _transmissionCoverageColumns - 1;
    final top = cells.top > 0 ? cells.top - 1 : 0;
    final bottom = cells.bottom + 1 < _transmissionCoverageRows
        ? cells.bottom + 1
        : _transmissionCoverageRows - 1;
    final mask = _columnMask(left, right);
    for (var row = top; row <= bottom; row++) {
      _rows[row] |= mask;
    }
  }

  ({int left, int top, int right, int bottom}) _cells(Rect2D bounds) {
    if (viewport.isEmpty || !bounds.isFinite || bounds.isEmpty) {
      return (
        left: 0,
        top: 0,
        right: _transmissionCoverageColumns - 1,
        bottom: _transmissionCoverageRows - 1,
      );
    }
    final left = (bounds.left / viewport.width * _transmissionCoverageColumns)
        .floor();
    final right =
        (bounds.right / viewport.width * _transmissionCoverageColumns).ceil() -
        1;
    final top = (bounds.top / viewport.height * _transmissionCoverageRows)
        .floor();
    final bottom =
        (bounds.bottom / viewport.height * _transmissionCoverageRows).ceil() -
        1;
    return (
      left: left.clamp(0, _transmissionCoverageColumns - 1),
      top: top.clamp(0, _transmissionCoverageRows - 1),
      right: right.clamp(0, _transmissionCoverageColumns - 1),
      bottom: bottom.clamp(0, _transmissionCoverageRows - 1),
    );
  }

  static int _columnMask(int left, int right) {
    final width = right - left + 1;
    if (width >= 32) return 0xffffffff;
    return ((1 << width) - 1) << left;
  }
}

/// Orders [a] and [b] by their nodes' place in the scene's pre-order walk,
/// then by creation, the tie-break after every other draw sort key.
@internal
int compareTreeOrder(RenderItem a, RenderItem b) {
  final nodeA = a.sourceNode;
  final nodeB = b.sourceNode;
  final byTree = (nodeA is Node ? nodeA.treeIndex : -1).compareTo(
    nodeB is Node ? nodeB.treeIndex : -1,
  );
  return byTree != 0 ? byTree : a.sequence.compareTo(b.sequence);
}

int _sceneColorBatchEnd<T>(
  List<T> records,
  int cursor,
  Size2D viewport, {
  required bool Function(T record) readsSceneColor,
  required Rect2D Function(T record) outputBounds,
  required Rect2D Function(T record) sampleBounds,
}) {
  final coverage = _ScreenCoverage(viewport);
  var end = cursor;
  while (end < records.length) {
    final record = records[end];
    if (end > cursor &&
        readsSceneColor(record) &&
        coverage.overlaps(sampleBounds(record))) {
      break;
    }
    coverage.add(outputBounds(record));
    end++;
  }
  return end;
}

/// Counts accumulated scene-color captures for sorted translucent draws.
@visibleForTesting
int sceneColorCaptureBatchCount(
  List<({Rect2D bounds, bool readsSceneColor})> records,
  Size2D viewport,
) {
  var cursor = 0;
  var batches = 0;
  while (cursor < records.length) {
    while (cursor < records.length && !records[cursor].readsSceneColor) {
      cursor++;
    }
    if (cursor == records.length) break;
    batches++;
    if (batches == maxSceneColorCaptureBatches) break;
    cursor = _sceneColorBatchEnd(
      records,
      cursor,
      viewport,
      readsSceneColor: (record) => record.readsSceneColor,
      outputBounds: (record) => record.bounds,
      sampleBounds: (record) => record.bounds,
    );
  }
  return batches;
}

/// The viewport size of the scene color pass currently being encoded.
///
/// Set by [SceneEncoder] at construction and read by geometry whose
/// projection math needs the pixel scale (splat footprints). Encoding is
/// single-threaded, so a frame-scoped module value is safe.
/// TODO(splats): thread the viewport through `Geometry.bind` instead once
/// another consumer appears.
Size2D currentSceneEncoderViewport = Size2D.zero;

/// Computes the view-axis depth used to order deferred scene draws.
@visibleForTesting
double sceneSortDepth(
  Matrix4 worldTransform,
  Aabb3? localBounds,
  Vector3 cameraPosition,
  Vector3 cameraForward,
) {
  // Kept allocation-free. This runs once per submitted draw per view, and
  // views multiply with the shadow, depth-prepass, and reflection passes.
  // `Aabb3.center` clones, `transformed3` clones, and `-` allocates again,
  // so the vector_math spelling costs three Vector3s per call.
  var cx = 0.0;
  var cy = 0.0;
  var cz = 0.0;
  if (localBounds != null) {
    final min = localBounds.min;
    final max = localBounds.max;
    cx = (min.x + max.x) * 0.5;
    cy = (min.y + max.y) * 0.5;
    cz = (min.z + max.z) * 0.5;
  }
  final m = worldTransform.storage;
  final worldX = m[0] * cx + m[4] * cy + m[8] * cz + m[12];
  final worldY = m[1] * cx + m[5] * cy + m[9] * cz + m[13];
  final worldZ = m[2] * cx + m[6] * cy + m[10] * cz + m[14];
  return (worldX - cameraPosition.x) * cameraForward.x +
      (worldY - cameraPosition.y) * cameraForward.y +
      (worldZ - cameraPosition.z) * cameraForward.z;
}

/// Render pipelines keyed by their (vertex shader, fragment shader, vertex
/// layout) triple.
///
/// A pipeline depends on its two shaders and its vertex layout (blend,
/// depth, and cull state are set on the render pass, not baked into the
/// pipeline). Shaders are loaded once and reused and layouts are interned to
/// a small stable id, so pipelines are cached for the process lifetime
/// instead of being rebuilt per draw call. The layout is part of the key
/// because one vertex shader can be drawn with more than one layout (for
/// example the same shader fed a single-buffer or a position-split layout);
/// keying on the shader pair alone would serve the wrong pipeline.
final Map<(gpu.Shader, gpu.Shader, int), gpu.RenderPipeline> _pipelineCache =
    {};

// [_pipelineCache] as nested identity maps, so a per-draw hit builds no
// record key. Kept in step with the cache on insert and eviction.
final Map<gpu.Shader, Map<gpu.Shader, Map<int, gpu.RenderPipeline>>>
_pipelineIndex = HashMap.identity();

gpu.RenderPipeline? _cachedPipeline(
  gpu.Shader vertexShader,
  gpu.Shader fragmentShader,
  int layoutId,
) => _pipelineIndex[vertexShader]?[fragmentShader]?[layoutId];

/// The already-built pipeline for this shader pair and layout, or null.
///
/// Lets a per-draw caller skip [tryResolvePipeline] and the debug closure it
/// takes when the pipeline exists.
@internal
gpu.RenderPipeline? cachedRenderPipeline(
  gpu.Shader vertexShader,
  gpu.Shader fragmentShader,
  VertexLayoutDescriptor? vertexLayout,
) {
  final pipeline = _cachedPipeline(
    vertexShader,
    fragmentShader,
    vertexLayoutId(vertexLayout),
  );
  return _holdingUnready && pipeline != null
      ? _holdIfUnready(pipeline)
      : pipeline;
}

/// Pipeline keys the backend refused to build, so a rejected pairing is not
/// retried every frame. Keyed exactly like [_pipelineCache] and evicted with
/// it, so one bad shader variant does not disable the variants that build, and
/// a hot-reloaded shader gets a fresh attempt instead of staying invisible
/// until restart.
final Set<(gpu.Shader, gpu.Shader, int)> _rejectedPipelines = {};

// A sliced warm-up's build budget: while set, new pipelines stop building
// once the slice has run this long, and the draws that need the rest are
// skipped and counted, so the warm-up yields and tries them next slice. The
// clock is wall time because a backend compiles a pipeline when a pass first
// binds it, not when it is created.
Duration? _buildBudget;
final Stopwatch _buildClock = Stopwatch();
int _deferredBuilds = 0;
// The distinct pipelines the slice put off building.
final Set<(gpu.Shader, gpu.Shader, int)> _deferredKeys = {};
bool _builtThisSlice = false;
// The last slice deferred before building anything (its other work used the
// budget), so this one builds at least one pipeline.
bool _starved = false;

/// Runs [body] with new pipeline builds stopped once it has run for [budget];
/// draws past it are skipped and counted in [deferredPipelineBuilds]. A slice
/// after one that built nothing builds at least one.
@internal
T withPipelineBuildBudget<T>(Duration budget, T Function() body) {
  _buildBudget = budget;
  _buildClock
    ..reset()
    ..start();
  _deferredBuilds = 0;
  _deferredKeys.clear();
  _builtThisSlice = false;
  try {
    return body();
  } finally {
    _buildBudget = null;
    _buildClock.stop();
    _starved = _deferredBuilds > 0 && !_builtThisSlice;
  }
}

/// Draws the last [withPipelineBuildBudget] skipped for lack of budget, or
/// because [withUnreadyPipelinesHeld] held their pipeline.
@internal
int get deferredPipelineBuilds => _deferredBuilds;

/// The distinct pipelines the last [withPipelineBuildBudget] put off
/// building for lack of budget.
@internal
int get deferredPipelineCount => _deferredKeys.length;

// While set, a guarded draw whose pipeline is still compiling is skipped
// rather than waiting on it, so a warm-up starts every compile before it
// waits on any and the backend can run them in parallel.
bool _holdingUnready = false;
final Set<gpu.RenderPipeline> _heldPipelines = {};

// TODO(warm-up-passes): The resolve, skybox, velocity, FXAA, SMAA, post
// effect, custom and irradiance passes, among others, bind resolvePipeline
// directly, so a warm-up still waits on their compiles, and WebGPU builds the
// pipelines of the passes held here inside their draws. Hold at the draw
// instead, with gpu.deferUnbuiltPipelines set for the whole held encode and
// drawCompat and drawIndexedCompat catching gpu.PipelinePending, which covers
// every pass on both web backends.
/// Runs [body] with draws skipped whose pipeline the backend is still
/// compiling (see `gpu.isPipelineReady`), counting them in
/// [deferredPipelineBuilds]. Returns the pipelines held, for
/// [awaitPipelinesReady].
///
/// Only guarded draws ([cachedRenderPipeline], [tryResolvePipeline], and
/// passes opting in via [resolvePipelineOrDefer]) are held; a pass that binds
/// [resolvePipeline] directly still waits. A backend that builds a pipeline at
/// its first draw holds the ones drawn through [drawOrRejectPipeline], which it
/// puts off while the build runs.
@internal
Set<gpu.RenderPipeline> withUnreadyPipelinesHeld(void Function() body) {
  _holdingUnready = true;
  _heldPipelines.clear();
  try {
    body();
  } finally {
    _holdingUnready = false;
  }
  return Set.of(_heldPipelines);
}

gpu.RenderPipeline? _holdIfUnready(gpu.RenderPipeline pipeline) {
  if (gpu.isPipelineReady(pipeline)) return pipeline;
  _heldPipelines.add(pipeline);
  _deferredBuilds++;
  return null;
}

/// Completes once every pipeline in [pipelines] is ready, polling without
/// blocking, or after [timeout] (the first draw then waits instead).
@internal
Future<void> awaitPipelinesReady(
  Iterable<gpu.RenderPipeline> pipelines, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final pending = pipelines.toList();
  final clock = Stopwatch()..start();
  while (pending.isNotEmpty && clock.elapsed < timeout) {
    // The last issued usually finishes last, so most polls are one query.
    while (pending.isNotEmpty && gpu.isPipelineReady(pending.last)) {
      pending.removeLast();
    }
    if (pending.isEmpty) return;
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
}

bool _deferBuild((gpu.Shader, gpu.Shader, int) key) {
  final budget = _buildBudget;
  if (budget == null || _pipelineCache.containsKey(key)) return false;
  if (_buildClock.elapsed < budget) return false;
  if (_starved && !_builtThisSlice) return false;
  _deferredBuilds++;
  _deferredKeys.add(key);
  return true;
}

/// Pipelines currently held in the process-wide cache.
int get pipelineCacheSize => _pipelineCache.length;

/// Returns the cached render pipeline for ([vertexShader], [fragmentShader],
/// [vertexLayout]), building and caching it on first use.
///
/// A `null` [vertexLayout] uses the shader bundle's reflection-derived
/// default layout (the skinned path); a described layout is lowered to the
/// flutter_gpu layout once, on the cache miss.
gpu.RenderPipeline resolvePipeline(
  gpu.Shader vertexShader,
  gpu.Shader fragmentShader, {
  VertexLayoutDescriptor? vertexLayout,
  String Function()? debugContext,
}) {
  final layoutId = vertexLayoutId(vertexLayout);
  final cached = _cachedPipeline(vertexShader, fragmentShader, layoutId);
  if (cached != null) return cached;
  final key = (vertexShader, fragmentShader, layoutId);
  activeRenderCounters.pipelineBuilds++;
  final stopwatch = kDebugMode || profileRendering
      ? (Stopwatch()..start())
      : null;
  if (_buildBudget != null) _builtThisSlice = true;
  final pipeline = gpu.gpuContext.createRenderPipeline(
    vertexShader,
    fragmentShader,
    vertexLayout: vertexLayout?.toGpuLayout(),
  );
  if (stopwatch != null) {
    stopwatch.stop();
    // A backend pipeline build is synchronous and lands mid-frame the first
    // time a shader pair draws, so a slow one is frame jank. Surface it so
    // the fix (pre-warming the draw during a load screen) has a target.
    if (stopwatch.elapsedMilliseconds >= 8) {
      debugPrint(
        'flutter_scene: pipeline build took '
        '${stopwatch.elapsedMilliseconds}ms mid-frame'
        '${debugContext != null ? ' for ${debugContext()}' : ''}. '
        'Draw this material once during a load screen to move the cost '
        'off the first visible frame.',
      );
    }
  }
  (_pipelineIndex[vertexShader] ??= HashMap.identity())[fragmentShader] ??= {};
  _pipelineIndex[vertexShader]![fragmentShader]![layoutId] = pipeline;
  return _pipelineCache[key] = pipeline;
}

/// [resolvePipeline], or null when a sliced warm-up has spent its build
/// budget or [withUnreadyPipelinesHeld] holds a pipeline whose compile is still
/// running (the caller skips the pass).
@internal
gpu.RenderPipeline? resolvePipelineOrDefer(
  gpu.Shader vertexShader,
  gpu.Shader fragmentShader, {
  VertexLayoutDescriptor? vertexLayout,
}) {
  final layoutId = vertexLayoutId(vertexLayout);
  final cached = _cachedPipeline(vertexShader, fragmentShader, layoutId);
  if (cached != null) {
    return _holdingUnready ? _holdIfUnready(cached) : cached;
  }
  if (_deferBuild((vertexShader, fragmentShader, layoutId))) {
    return null;
  }
  final pipeline = resolvePipeline(
    vertexShader,
    fragmentShader,
    vertexLayout: vertexLayout,
  );
  return _holdingUnready ? _holdIfUnready(pipeline) : pipeline;
}

/// Drops cached pipelines that use any of [shaders] (as vertex or fragment) so
/// the next draw rebuilds them.
///
/// Used after an in-place shader hot reload: `ShaderLibrary.reinitialize`
/// reloads a [gpu.Shader]'s code while keeping its Dart identity, so the
/// pipeline cache (keyed by the shader pair) would otherwise keep serving a
/// pipeline built from the old code. Hidden from the public surface; called by
/// the hot-reload coordinator.
void evictPipelinesForShaders(Set<gpu.Shader> shaders) {
  if (shaders.isEmpty) return;
  _pipelineCache.removeWhere(
    (key, _) => shaders.contains(key.$1) || shaders.contains(key.$2),
  );
  _rejectedPipelines.removeWhere(
    (key) => shaders.contains(key.$1) || shaders.contains(key.$2),
  );
  _pipelineIndex.clear();
  _pipelineCache.forEach((key, pipeline) {
    final byFragment = _pipelineIndex[key.$1] ??= HashMap.identity();
    (byFragment[key.$2] ??= {})[key.$3] = pipeline;
  });
}

/// [resolvePipeline], returning null instead of throwing when the backend
/// refuses to build the pipeline, and remembering the refusal so it is
/// attempted once rather than every frame.
///
/// Used by the scene encoder, where a pairing the backend cannot build (most
/// often a custom-attribute geometry drawn by a material whose vertex stage
/// does not declare those attributes) reaches the renderer from user data.
/// Throwing there escapes `paint` and blanks the frame, so the draw is skipped
/// and the reason reported once instead. Shader resolution and layout
/// validation stay outside this guard, so a missing shader or a malformed
/// layout still surfaces.
gpu.RenderPipeline? tryResolvePipeline(
  gpu.Shader vertexShader,
  gpu.Shader fragmentShader, {
  VertexLayoutDescriptor? vertexLayout,
  String Function()? debugContext,
}) {
  final layoutId = vertexLayoutId(vertexLayout);
  // A built pipeline is never rejected or budget-deferred, only held.
  final cached = _cachedPipeline(vertexShader, fragmentShader, layoutId);
  if (cached != null) {
    return _holdingUnready ? _holdIfUnready(cached) : cached;
  }
  final key = (vertexShader, fragmentShader, layoutId);
  if (_rejectedPipelines.contains(key)) return null;
  if (_deferBuild(key)) return null;
  // A ShaderMaterial pairing whose reflection is still loading cannot be
  // checked yet, so its draw waits rather than risking a refusal.
  if (stageInterfaceDeferred(vertexShader, fragmentShader)) return null;
  // A pairing whose stage interfaces do not line up would be refused by the
  // backend, which crashes at the draw on Flutter 3.47, so catch it first.
  final interfaceProblem = stageInterfaceProblem(vertexShader, fragmentShader);
  if (interfaceProblem != null) {
    _rejectedPipelines.add(key);
    debugPrint(interfaceProblem);
    return null;
  }
  try {
    final pipeline = resolvePipeline(
      vertexShader,
      fragmentShader,
      vertexLayout: vertexLayout,
      debugContext: debugContext,
    );
    return _holdingUnready ? _holdIfUnready(pipeline) : pipeline;
  } on Exception catch (error) {
    _rejectedPipelines.add(key);
    debugPrint(
      'flutter_scene: skipping a draw whose pipeline failed to build'
      '${debugContext != null ? ' (${debugContext()})' : ''}. $error',
    );
    return null;
  }
}

// A pipeline is rejected once its draws fail in this many frames with no
// successful draw between. A shader the driver cannot build fails every
// frame, while a one-off failure (a descriptor pool running dry on Vulkan)
// does not recur.
const int _kRejectAfterFailedFrames = 3;

// Failure streaks for pipelines whose last draw failed, as (last failing
// frame, failing frame count). Cleared by a successful draw, so it is empty,
// and free to check, in steady state.
final Map<gpu.RenderPipeline, (int, int)> _failingPipelines = {};

int _drawFailureFrame = 0;

// Pipelines whose failed draws were already reported, so a failure that
// keeps recurring between successful draws is logged once.
final Expando<bool> _reportedDrawFailures = Expando();

/// Starts a new frame for the failed-draw streaks [drawOrRejectPipeline]
/// keeps, so a pipeline drawn in several passes of one frame counts once.
void beginDrawFailureFrame() {
  if (_failingPipelines.isNotEmpty) _drawFailureFrame++;
}

/// Draws [geometry] on [pass], skipping the draw instead of throwing when the
/// backend refuses it.
///
/// GLES compiles and links the program at the first draw, so a shader the
/// driver rejects fails here rather than in [tryResolvePipeline], and keeps
/// failing every frame after. Once [pipeline], the one bound for the draw,
/// fails in several frames with no successful draw between, it is
/// rejected like a failed build, so later frames skip its draws and the rest
/// of the scene still renders. A failure that does not persist only skips
/// the draw.
void drawOrRejectPipeline(
  gpu.RenderPass pass,
  Geometry geometry,
  gpu.RenderPipeline? pipeline, {
  int instanceCount = 1,
  Material? material,
}) {
  // While a warm-up holds unready pipelines, the backend may put this draw
  // off to build its pipeline without stalling the frame.
  final deferrable = _holdingUnready && pipeline != null;
  if (deferrable) gpu.deferUnbuiltPipelines = true;
  try {
    geometry.draw(pass, instanceCount: instanceCount);
  } on gpu.PipelinePending {
    if (pipeline == null) rethrow;
    _heldPipelines.add(pipeline);
    _deferredBuilds++;
    return;
  } on Exception catch (error) {
    if (pipeline == null) rethrow;
    _recordFailedDraw(pipeline, geometry, material, error);
    return;
  } finally {
    if (deferrable) gpu.deferUnbuiltPipelines = false;
  }
  if (_failingPipelines.isNotEmpty && pipeline != null) {
    _failingPipelines.remove(pipeline);
  }
}

void _recordFailedDraw(
  gpu.RenderPipeline pipeline,
  Geometry geometry,
  Material? material,
  Exception error,
) {
  final streak = _failingPipelines[pipeline];
  if (streak != null && streak.$1 == _drawFailureFrame) return;
  final failedFrames = (streak?.$2 ?? 0) + 1;
  final subject =
      '${material != null ? '${fmatSourcePathOf(material) ?? material.runtimeType} on ' : ''}'
      '${geometry.runtimeType}';
  if (failedFrames < _kRejectAfterFailedFrames) {
    _failingPipelines[pipeline] = (_drawFailureFrame, failedFrames);
    if (_reportedDrawFailures[pipeline] ?? false) return;
    _reportedDrawFailures[pipeline] = true;
    debugPrint(
      'flutter_scene: skipped a draw the backend refused ($subject). $error',
    );
    return;
  }
  _failingPipelines.remove(pipeline);
  for (final entry in _pipelineCache.entries) {
    if (!identical(entry.value, pipeline)) continue;
    _pipelineCache.remove(entry.key);
    _pipelineIndex[entry.key.$1]?[entry.key.$2]?.remove(entry.key.$3);
    _rejectedPipelines.add(entry.key);
    break;
  }
  debugPrint(
    'flutter_scene: skipping draws whose pipeline the backend refused in '
    '$failedFrames frames ($subject). $error',
  );
}

/// Records draw calls for one frame's color pass into a single
/// `gpu.RenderPass`.
///
/// A render-graph pass (see `ScenePass`) creates a `gpu.RenderPass`,
/// constructs an encoder against it, calls [submit] for every
/// [RenderItem] the scene's spatial structure reports visible, then calls
/// [flush] to sort and emit the deferred draws.
///
/// The encoder splits draws into two phases within the one render pass:
///
/// 1. **Opaque**, with depth writes enabled and color blending disabled,
///    sorted by pipeline, material, and geometry (to reduce state changes
///    and batch identical draws), with front-to-back depth only breaking
///    ties among draws that share all three.
/// 2. **Translucent**, depth-sorted back to front from the camera, drawn
///    with premultiplied source-over blending.
///
/// Applications typically do not construct `SceneEncoder` directly;
/// custom [Geometry] or [Material] subclasses interact with it through
/// their `bind` callbacks, which receive the `gpu.RenderPass` and
/// `TransientWriter` directly.
base class SceneEncoder {
  static final RenderProfileAccumulator _profile = RenderProfileAccumulator();
  int _instancePackMicros = 0;
  int _instanceBindMicros = 0;
  int _instanceBytes = 0;
  int _opaqueSortMicros = 0;
  int _opaqueEncodeMicros = 0;

  /// Creates an encoder that records into [renderPass], allocating
  /// transient uniforms from [transientsBuffer].
  ///
  /// `dimensions` is the viewport size used to derive the camera's view
  /// transform; [lighting] is the scene's IBL environment and analytic
  /// lights, passed to each material's `bind`. The render pass is
  /// configured for the opaque phase (depth writes on, blending off).
  SceneEncoder(
    gpu.RenderPass renderPass,
    TransientWriter transientsBuffer,
    this._camera,
    this._dimensions,
    this._lighting,
    this._layerMask,
    this._cullingPlanes,
    this._cullInstances, {
    Matrix4? cameraTransform,
    Matrix4? displayReferredCameraTransform,
    DebugViewFrame? debugView,
    bool primaryView = true,
    Frustum? cullingFrustum,
    bool orderIndependentLayer = false,
  }) : _renderPass = renderPass,
       _transientsBuffer = transientsBuffer,
       _debugView = debugView,
       _primaryView = primaryView,
       _orderIndependentLayer = orderIndependentLayer {
    currentSceneEncoderViewport = _dimensions;
    // Read once. A camera's getters may allocate, and both feed every draw.
    _cameraPosition = _camera.position;
    _cameraForward = _camera.forward;
    _raster = depthRasterOf(_camera);
    _pixelSlope = pixelDepthSlopeOf(_camera, _dimensions);
    _pixelScale = pixelWorldScaleOf(_camera, _dimensions);
    _cameraTransform =
        cameraTransform ?? rasterViewTransformOf(_camera, _dimensions);
    _displayReferredCameraTransform = displayReferredCameraTransform;
    frustum = cullingFrustum ?? cullingFrustumOf(_camera, _dimensions);
    // A degenerate projection has no screen-size metric, so LOD nodes draw
    // their highest-detail level.
    final projection = ProjectionParams.of(_camera.projection, _dimensions);
    _lodProjection = projection.scaleY > 0.0 ? projection : null;

    // Begin the opaque phase.
    _renderPass.setDepthWriteEnable(true);
    _renderPass.setColorBlendEnable(false);
    _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
  }

  final Camera _camera;
  late final Vector3 _cameraPosition;
  late final Vector3 _cameraForward;

  // How this view rasterizes depth (reversed or not, fitted near), shared
  // with every other pass that draws into its depth buffers.
  late final DepthRaster _raster;

  // The view's pixelDepthSlope, for slope-scaled depth offsets.
  late final double _pixelSlope;

  // The view's pixelWorldScale, for the depth gap debug view.
  late final double _pixelScale;

  // Whether this encodes a screen view's camera, for [MeshDrawSelector]s.
  final bool _primaryView;
  final Size2D _dimensions;
  final Lighting _lighting;
  final int _layerMask;
  // The frame's surface debug view state, or null when none is active.
  final DebugViewFrame? _debugView;
  // The DebugViewInfo block for one draw, and the shared block that turns
  // the view off, emplaced once per encoder on first use.
  final Float32List _debugViewScratch = Float32List(DebugViewFrame.floatCount);
  gpu.BufferView? _debugViewInactive;
  // Which material and shader the inactive block is bound for, so a run of
  // draws with one material binds it once. The shader can change within the
  // run, since a node that receives no shadows draws a no-shadow variant.
  Material? _debugViewBoundMaterial;
  gpu.Shader? _debugViewBoundShader;
  static final gpu.Shader _debugFallbackShader =
      baseShaderLibrary['DebugSurfaceFragment']!;
  static final gpu.Shader _coverageShader =
      baseShaderLibrary['CoverageFragment']!;

  // Whether an opaque draw of [material] at cross-fade coverage [fade] cuts
  // itself out, and so takes the coverage pre-draw.
  static bool _cutsOut(Material material, double fade) =>
      material.depthAlphaMasked ||
      material.coverageSurfaceShader != null ||
      (fade != 1.0 && material.lodCrossFades);

  // Whether the user clip planes cut a draw of [geometry] with [material].
  // The cut runs in the coverage pre-draw's fragment, which reads the world
  // position the standard vertex stages write.
  static bool _clipped(
    Geometry geometry,
    Material material,
    gpu.Shader? materialVertex,
  ) =>
      clipInUse &&
      FrameClip.current.clips(material) &&
      materialTakesClip(material) &&
      (materialVertex != null || geometry.emitsStandardVaryings);

  final ClipBinding _clipBinding = ClipBinding();

  // MaskInfo for a cross-fade without an alpha mask: a cutoff no alpha falls
  // below, over the white placeholder.
  static final ByteData _noMaskInfo = ByteData.sublistView(
    Float32List(12)
      ..[0] = -1.0
      ..[1] = 1.0
      ..[6] = 1.0
      ..[7] = 1.0
      ..[8] = 1.0,
  );
  static final Float32List _coverageInfoScratch = Float32List(4);
  static final ByteData _coverageInfoBytes = ByteData.sublistView(
    _coverageInfoScratch,
  );
  static final gpu.SamplerOptions _coverageMaskSampler = gpu.SamplerOptions();

  // Stencil for the coverage pre-draw (mark what it keeps), its color draw
  // (shade only marked pixels and clear them), and every other draw. A color
  // fragment failing the equal depth test keeps the mark, which belongs to
  // the run's nearest surface there and is cleared when that surface shades.
  static final gpu.StencilConfig _markCoverage = gpu.StencilConfig(
    depthStencilPassOperation: gpu.StencilOperation.setToReferenceValue,
  );
  static final gpu.StencilConfig _testCoverage = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.equal,
    depthStencilPassOperation: gpu.StencilOperation.zero,
  );
  static final gpu.StencilConfig _noStencil = gpu.StencilConfig();

  // Whether the opaque flush is encoding a run's coverage pre-draw.
  bool _coveragePass = false;
  final List<Plane> _cullingPlanes;
  final bool _cullInstances;
  // Not final because opaque and translucent draws can use separate passes.
  gpu.RenderPass _renderPass;
  final TransientWriter _transientsBuffer;
  // The view-projection draws rasterize with (see DepthRaster); culling uses
  // [frustum], built from the standard mapping.
  late final Matrix4 _cameraTransform;

  // The transform the display-referred layer draws with, when it differs from
  // the scene's. Under TAA the scene is jittered and resolved temporally, but
  // this layer composites after that resolve, so drawing it jittered would
  // shake it by the jitter every frame.
  late final Matrix4? _displayReferredCameraTransform;

  // Swapped in for the display-referred flush; null everywhere else. Only the
  // draw transform changes, not culling or screen bounds, which stay on the
  // scene's own frustum.
  Matrix4? _drawTransformOverride;

  Matrix4 get _drawCameraTransform =>
      _drawTransformOverride ?? _cameraTransform;
  // The projection terms for screen-size LOD, or null for a degenerate
  // projection (which disables it).
  late final ProjectionParams? _lodProjection;
  final List<_OpaqueRecord> _opaqueRecords = [];
  final List<_TranslucentRecord> _translucentRecords = [];
  final List<_TranslucentRecord> _displayReferredRecords = [];

  // Whether the pass keeps a layer for `MaterialBlending.orderIndependent`
  // surfaces, and the draws recorded for it. Without one they sort and blend
  // like any other translucent surface.
  final bool _orderIndependentLayer;
  final List<_TranslucentRecord> _orderIndependentRecords = [];
  static final List<_OpaqueRecord> _opaqueRecordPool = [];
  static final DrawSorter _drawSorter = DrawSorter();
  static final List<_OpaqueRecord> _sortedOpaque = [];
  static final List<_TranslucentRecord> _translucentRecordPool = [];
  // Refilled per batch group and consumed synchronously by
  // packInstanceDataBatches, which only reads it. The pool reuses both the
  // list and the batch objects in it, so a scene with many batched groups
  // allocates neither per group per frame.
  final InstanceDataBatchPool _batchPool = InstanceDataBatchPool();
  static const int _recordPoolLimit = 8192;

  /// View frustum derived from the camera's view-projection matrix at
  /// the start of this frame. Used by [submit] for per-item culling.
  late final Frustum frustum;

  /// The view-projection this encoder draws with.
  @internal
  Matrix4 get cameraTransform => _cameraTransform;

  // The pipeline currently bound on the render pass, or null before the
  // first bind. `clearBindings` does not clear the pipeline, so a draw
  // that reuses it can skip the rebind. Opaque draws are pipeline-sorted,
  // so reuse runs are common.
  gpu.RenderPipeline? _boundPipeline;
  Material? _boundMaterial;
  bool _boundMaterialFallback = false;
  gpu.CullMode? _boundMaterialFaceCull;
  // The faces one draw of a blended double-sided record keeps.
  gpu.CullMode? _faceCull;
  gpu.Shader? _boundMaterialVertex;
  gpu.Shader? _boundFrameInfoShader;
  double _boundFrameInfoDepthBias = double.nan;
  int _boundFrameInfoDepthKey = -1;
  double _boundMaterialFade = double.nan;
  int _boundMaterialLightOffset = -1;
  int _boundMaterialLightCount = -1;
  int _boundMaterialLightChannelMask = -1;
  bool? _boundMaterialReceivesShadows;
  double _boundMaterialModelScaleX = double.nan;
  double _boundMaterialModelScaleY = double.nan;
  double _boundMaterialModelScaleZ = double.nan;
  gpu.WindingOrder? _boundWindingOrder;
  gpu.PrimitiveType? _boundPrimitiveType;
  int _encodedDraws = 0;
  int _encodedInstances = 0;
  DrawPhase _phase = DrawPhase.opaque;

  /// Queues a draw call for [item], unless it is hidden or frustum
  /// culled.
  ///
  /// Both opaque and translucent draws are deferred; [flush] sorts and
  /// emits them. A translucent instanced item is queued as one draw per
  /// instance so each can be depth-sorted independently.
  void submit(RenderItem item) {
    activeRenderCounters.submitted++;
    if (!item.drawsColor) return;
    if ((item.layers & _layerMask) == 0) {
      activeRenderCounters.layerMasked++;
      activeDrawRecorder?.onSkip(item, DrawSkipReason.layerMasked);
      return;
    }
    if (_cullInstances) {
      if (!item.cullVisibleInstances(frustum, _cullingPlanes)) {
        activeRenderCounters.culled++;
        activeDrawRecorder?.onSkip(item, DrawSkipReason.frustumCulled);
        return;
      }
    } else {
      item.visibleInstanceIndices = null;
    }

    // The render scene already rejected this item through its BVH. Reuse its
    // retained world bounds for the LOD metric instead of transforming again.
    final lod = item.lod;
    final worldBounds = item.worldBounds;

    // Queue the level(s) of detail to draw (or cull). A cross-fading node
    // returns its two adjacent levels with complementary dither coverage.
    if (lod != null) {
      final selections = _resolveLod(lod, worldBounds);
      if (selections.isEmpty) {
        activeDrawRecorder?.onSkip(item, DrawSkipReason.lodCulled);
      }
      for (final selection in selections) {
        final level = lod.levels[selection.level];
        _record(item, level.geometry, level.material, selection.fade);
      }
      return;
    }
    _record(item, item.geometry, item.material, 1.0);
  }

  // What the last recorded draw resolved, for the next draw of the same mesh.
  Geometry? _lastGeometry;
  Material? _lastMaterial;
  bool _lastReceivesShadows = false;
  bool _lastFallback = false;
  gpu.Shader? _lastMaterialVertex;
  gpu.RenderPipeline? _lastPipeline;

  // Queues a single draw for [item] using the already-LOD-resolved [geometry]
  // and [material] at cross-fade coverage [fade].
  void _record(
    RenderItem item,
    Geometry geometry,
    Material material,
    double fade,
  ) {
    // Whether the node receives shadows decides whether the draw needs the
    // shadow features, so it must reach the material before the shader pick.
    material.drawReceivesShadows = item.receivesShadows;
    // A material with a `vertex { }` block supplies its own vertex shader for
    // this geometry's mesh type; otherwise the engine's standard one is used.
    // A material that cannot show the active debug view draws through the
    // engine's fallback debug fragment shader instead of its own.
    final fallback = _usesDebugFallback(item, material, geometry);
    final gpu.Shader? materialVertex;
    final gpu.RenderPipeline? pipeline;
    // A run of draws of one mesh picks the same shaders, layout and pipeline
    // every time, so the draw after the first reuses what it found.
    if (identical(geometry, _lastGeometry) &&
        identical(material, _lastMaterial) &&
        item.receivesShadows == _lastReceivesShadows &&
        fallback == _lastFallback) {
      materialVertex = _lastMaterialVertex;
      pipeline = _lastPipeline;
    } else {
      // A shader still to arrive leaves the draw out, and the scene does not
      // show the frame.
      if (ChunkedShaderLibrary.hasUnloadedChunks &&
          !fallback &&
          material.fragmentShaderAwaited(_lighting)) {
        shaderChunkMissed = true;
        return;
      }
      materialVertex = material.vertexShaderForGeometry(geometry);
      final vertexShader = materialVertex ?? geometry.vertexShader;
      final fragmentShader = fallback
          ? _debugFallbackShader
          : material.fragmentShaderForLighting(_lighting);
      // A material declaring `instance_attributes` widens the instance-rate
      // slot, and its custom vertex `attributes` pick the geometry streams,
      // so the pipeline depends on the material as well as the geometry.
      final vertexLayout = geometry.instancedVertexLayoutFor(
        material.instanceAttributes,
        material.vertexAttributesFor(materialVertex),
      );
      pipeline =
          cachedRenderPipeline(vertexShader, fragmentShader, vertexLayout) ??
          _resolveRecordPipeline(
            vertexShader,
            fragmentShader,
            vertexLayout,
            material,
            geometry,
          );
      // A pipeline that was put off or refused is asked for again.
      if (pipeline != null) {
        _lastGeometry = geometry;
        _lastMaterial = material;
        _lastReceivesShadows = item.receivesShadows;
        _lastFallback = fallback;
        _lastMaterialVertex = materialVertex;
        _lastPipeline = pipeline;
      }
    }
    if (pipeline == null) {
      activeRenderCounters.pipelineRejected++;
      activeDrawRecorder?.onSkip(item, DrawSkipReason.pipelineRejected);
      return;
    }

    // Display-referred surfaces draw past the tone curve into their own
    // layer, so they leave both scene buckets. They are depth-sorted like
    // translucency and share its record shape.
    if (material.displayReferred) {
      _addDepthSortedRecord(
        item,
        geometry,
        material,
        fade,
        pipeline,
        _displayReferredRecords,
      );
      return;
    }

    // A draw the clip planes cut takes the twin of the coverage shader that
    // tests them, which a page may still be fetching.
    final clipped =
        clipInUse && !fallback && _clipped(geometry, material, materialVertex);
    final clipCoverage = clipped
        ? material.coverageSurfaceShader ??
              clipTwinShader('CoverageClipFragment')
        : null;
    if (clipped && clipCoverage == null) {
      shaderChunkMissed = true;
      return;
    }
    if (material.drawsOpaque) {
      gpu.RenderPipeline? coveragePipeline;
      if (!fallback && (_cutsOut(material, fade) || clipped)) {
        coveragePipeline = tryResolvePipeline(
          materialVertex ?? geometry.vertexShader,
          clipCoverage ?? material.coverageSurfaceShader ?? _coverageShader,
          vertexLayout: geometry.instancedVertexLayoutFor(
            material.instanceAttributes,
            material.vertexAttributesFor(materialVertex),
          ),
          debugContext: () =>
              'coverage pre-draw for '
              '${fmatSourcePathOf(material) ?? material.runtimeType}',
        );
        if (coveragePipeline == null) {
          activeRenderCounters.pipelineRejected++;
          activeDrawRecorder?.onSkip(item, DrawSkipReason.pipelineRejected);
          return;
        }
      }
      _opaqueRecords.add(
        _obtainOpaqueRecord(
          item,
          geometry,
          material,
          fade,
          pipeline,
          coveragePipeline,
          identityHashCode(pipeline),
          item.windingFor(geometry),
        ),
      );
      return;
    }

    // A cut surface blends in sorted order, since its pre-draw writes depth.
    // TODO(clip): Cut order-independent surfaces in their own layer, which
    // needs the clip test in the lit shaders.
    if (!clipped &&
        _orderIndependentLayer &&
        material.blending == MaterialBlending.orderIndependent &&
        material.blendState == null &&
        !_readsSceneColor(material)) {
      _addDepthSortedRecord(
        item,
        geometry,
        material,
        fade,
        pipeline,
        _orderIndependentRecords,
      );
      return;
    }

    // A blended draw the clip planes cut gets a pre-draw too, which writes
    // its nearest kept depth for the color draw to match.
    gpu.RenderPipeline? clipPipeline;
    if (clipCoverage != null) {
      clipPipeline = tryResolvePipeline(
        materialVertex ?? geometry.vertexShader,
        clipCoverage,
        vertexLayout: geometry.instancedVertexLayoutFor(
          material.instanceAttributes,
          material.vertexAttributesFor(materialVertex),
        ),
        debugContext: () =>
            'clip pre-draw for '
            '${fmatSourcePathOf(material) ?? material.runtimeType}',
      );
    }
    _addDepthSortedRecord(
      item,
      geometry,
      material,
      fade,
      pipeline,
      _translucentRecords,
    );
    _translucentRecords.last.coveragePipeline = clipPipeline;
  }

  // The pipeline of the depth draw a `MaterialBlending.depthPrepass` surface
  // makes ahead of its color, or null when it cannot be made, in which case
  // the surface blends as `MaterialBlending.normal`.
  gpu.RenderPipeline? _depthPrepassPipeline(
    Material material,
    Geometry geometry,
  ) {
    if (material.blending != MaterialBlending.depthPrepass ||
        material.blendState != null) {
      return null;
    }
    final materialVertex = material.vertexShaderForGeometry(geometry);
    return tryResolvePipeline(
      materialVertex ?? geometry.vertexShader,
      material.coverageSurfaceShader ?? _coverageShader,
      vertexLayout: geometry.instancedVertexLayoutFor(
        material.instanceAttributes,
        material.vertexAttributesFor(materialVertex),
      ),
      debugContext: () =>
          'depth pre-draw for '
          '${fmatSourcePathOf(material) ?? material.runtimeType}',
    );
  }

  // The pipeline-cache miss path of [_record]. Its debug closure lives here
  // so the per-draw path does not allocate a capture context.
  gpu.RenderPipeline? _resolveRecordPipeline(
    gpu.Shader vertexShader,
    gpu.Shader fragmentShader,
    VertexLayoutDescriptor? vertexLayout,
    Material material,
    Geometry geometry,
  ) => tryResolvePipeline(
    vertexShader,
    fragmentShader,
    vertexLayout: vertexLayout,
    debugContext: () =>
        '${fmatSourcePathOf(material) ?? material.runtimeType} on '
        '${geometry.runtimeType}'
        '${geometry.hasCustomAttributes ? ' with custom vertex attributes' : ''}',
  );

  // Appends one back-to-front record to [target]. Keeps instanced draws in a
  // single record; their instances are sorted while the transform buffer is
  // packed at draw time.
  void _addDepthSortedRecord(
    RenderItem item,
    Geometry geometry,
    Material material,
    double fade,
    gpu.RenderPipeline pipeline,
    List<_TranslucentRecord> target,
  ) {
    final instances = item.instanceTransforms;
    if (instances != null) {
      final bounds = item.worldBounds;
      target.add(
        _obtainTranslucentRecord(
          item,
          item.worldTransform,
          geometry,
          material,
          fade,
          pipeline,
          bounds == null
              ? _depthOf(item.worldTransform)
              : _depthOfPoint(
                  (bounds.min.x + bounds.max.x) * 0.5,
                  (bounds.min.y + bounds.max.y) * 0.5,
                  (bounds.min.z + bounds.max.z) * 0.5,
                ),
          item.windingFor(geometry),
          item.lightListOffset,
          item.lightListCount,
          item.jointsTexture,
          item.jointsTextureWidth,
        ),
      );
    } else {
      target.add(
        _obtainTranslucentRecord(
          item,
          item.worldTransform,
          geometry,
          material,
          fade,
          pipeline,
          _depthOf(item.worldTransform, geometry),
          item.windingFor(geometry),
          item.lightListOffset,
          item.lightListCount,
          item.jointsTexture,
          item.jointsTextureWidth,
        ),
      );
    }
  }

  _OpaqueRecord _obtainOpaqueRecord(
    RenderItem item,
    Geometry geometry,
    Material material,
    double fade,
    gpu.RenderPipeline pipeline,
    gpu.RenderPipeline? coveragePipeline,
    int pipelineKey,
    bool windingFlipped,
  ) {
    if (_opaqueRecordPool.isEmpty) {
      return _OpaqueRecord(
        item,
        geometry,
        material,
        fade,
        pipeline,
        coveragePipeline,
        pipelineKey,
        windingFlipped,
      );
    }
    return _opaqueRecordPool.removeLast()..reset(
      item,
      geometry,
      material,
      fade,
      pipeline,
      coveragePipeline,
      pipelineKey,
      windingFlipped,
    );
  }

  _TranslucentRecord _obtainTranslucentRecord(
    RenderItem item,
    Matrix4 worldTransform,
    Geometry geometry,
    Material material,
    double fade,
    gpu.RenderPipeline pipeline,
    double depth,
    bool windingFlipped,
    int lightListOffset,
    int lightListCount,
    gpu.Texture? jointsTexture,
    int jointsTextureWidth,
  ) {
    if (_translucentRecordPool.isEmpty) {
      return _TranslucentRecord(
        item,
        worldTransform,
        geometry,
        material,
        fade,
        pipeline,
        depth,
        windingFlipped,
        lightListOffset,
        lightListCount,
        jointsTexture,
        jointsTextureWidth,
      );
    }
    return _translucentRecordPool.removeLast()..reset(
      item,
      worldTransform,
      geometry,
      material,
      fade,
      pipeline,
      depth,
      windingFlipped,
      lightListOffset,
      lightListCount,
      jointsTexture,
      jointsTextureWidth,
    );
  }

  // The level(s) of detail to draw for [lod] from the item's [worldBounds],
  // each with a fade coverage; empty to cull. Falls back to the highest detail
  // when no screen-size metric is available (no bounds, or a degenerate
  // projection).
  List<({int level, double fade})> _resolveLod(
    LodSelection lod,
    Aabb3? worldBounds,
  ) {
    final projection = _lodProjection;
    if (worldBounds == null || projection == null) {
      return const [(level: 0, fade: 1.0)];
    }
    // The circumscribed sphere of the world AABB (conservative, so detail is
    // kept slightly longer than a tight sphere would).
    final radius = worldBounds.max.distanceTo(worldBounds.min) * 0.5;
    final size = projection.orthographic
        ? lodScreenSizeOrthographic(
            radius: radius,
            halfHeight: projection.scaleY,
          )
        : lodScreenSize(
            center: worldBounds.center,
            radius: radius,
            cameraPosition: _cameraPosition,
            fovRadiansY: 2.0 * math.atan(projection.scaleY),
          );
    return lod.resolve(size);
  }

  double _depthOf(Matrix4 worldTransform, [Geometry? geometry]) {
    return sceneSortDepth(
      worldTransform,
      geometry?.localBounds,
      _cameraPosition,
      _cameraForward,
    );
  }

  double _depthOfPoint(double x, double y, double z) {
    final position = _cameraPosition;
    final forward = _cameraForward;
    return (x - position.x) * forward.x +
        (y - position.y) * forward.y +
        (z - position.z) * forward.z;
  }

  // Binds [pipeline] unless it is already the bound one. `clearBindings`
  // leaves the pipeline in place, so consecutive draws that share a
  // pipeline only need to bind it once.
  void _bindPipeline(gpu.RenderPipeline pipeline) {
    if (identical(_boundPipeline, pipeline)) return;
    activeRenderCounters.pipelineBinds++;
    _renderPass.bindPipeline(pipeline);
    _boundPipeline = pipeline;
  }

  // Drops the pass's bindings. The engine-lighting memo tracks what is
  // already bound on the pass, so it has to be forgotten here or the next
  // draw skips rebinding slots that were just wiped; never call
  // `clearBindings` directly.
  void _clearBindings() {
    _renderPass.clearBindings();
    EngineLightingUniforms.invalidateBindMemo();
    _boundMaterial = null;
    _debugViewBoundMaterial = null;
    _boundMaterialVertex = null;
    _boundFrameInfoShader = null;
    _boundFrameInfoDepthBias = double.nan;
    _boundFrameInfoDepthKey = -1;
    _boundMaterialFade = double.nan;
    _boundMaterialLightOffset = -1;
    _boundMaterialLightCount = -1;
    _boundMaterialLightChannelMask = -1;
    _boundMaterialReceivesShadows = null;
    _boundMaterialModelScaleX = double.nan;
    _boundMaterialModelScaleY = double.nan;
    _boundMaterialModelScaleZ = double.nan;
    _boundWindingOrder = null;
    _boundPrimitiveType = null;
  }

  // The debug view [item] shows this frame: its node override when one is
  // set, else the scene view, else none.
  DebugView _effectiveDebugView(RenderItem? item) {
    final frame = _debugView;
    if (frame == null) return DebugView.none;
    return frame.effectiveView(item?.debugView);
  }

  // Whether [material] draws through the engine's fallback debug shader for
  // [item]: a view is active for it, the material cannot show views itself,
  // and the geometry writes the standard varyings the fallback reads.
  bool _usesDebugFallback(
    RenderItem? item,
    Material material,
    Geometry geometry,
  ) {
    if (_debugView == null) return false;
    if (!_effectiveDebugView(item).isActive ||
        material.drawsDebugViews(_lighting)) {
      return false;
    }
    if (material.participatesInDebugViews) _warnDebugViewsCompiledOut();
    // A split against the lit image keeps the material's own draw, and the
    // view side draws again through the fallback (see _litSplitViewPipeline).
    if (_debugView.splitsAgainstLit) return false;
    return geometry.emitsStandardVaryings;
  }

  // The fallback pipeline for the view side of a split against the lit
  // image, when [material] cannot draw the view itself, or null. The draw
  // functions then draw twice, the material's own pipeline left of the split
  // and this one right of it. The cut-out pre-draw writes coverage, not
  // color, so it draws once.
  gpu.RenderPipeline? _litSplitViewPipeline(
    RenderItem? item,
    Material material,
    Geometry geometry,
  ) {
    final frame = _debugView;
    if (frame == null || _coveragePass || !frame.splitsAgainstLit) return null;
    if (!_effectiveDebugView(item).isActive ||
        material.drawsDebugViews(_lighting) ||
        !geometry.emitsStandardVaryings) {
      return null;
    }
    final materialVertex = material.vertexShaderForGeometry(geometry);
    return tryResolvePipeline(
      materialVertex ?? geometry.vertexShader,
      _debugFallbackShader,
      vertexLayout: geometry.instancedVertexLayoutFor(
        material.instanceAttributes,
        material.vertexAttributesFor(materialVertex),
      ),
      debugContext: () =>
          'debug view fallback for '
          '${fmatSourcePathOf(material) ?? material.runtimeType}',
    );
  }

  // The first pixel column right of the split. A pixel shows the view when
  // its center is at or right of the split, as in material_debug.glsl.
  int get _splitColumn => (_debugView!.splitPixels - 0.5).ceil().clamp(
    0,
    _dimensions.width.toInt(),
  );

  void _scissorLitSide() => _renderPass.setScissor(
    gpu.Scissor(width: _splitColumn, height: _dimensions.height.toInt()),
  );

  void _scissorViewSide() {
    final width = _dimensions.width.toInt();
    _renderPass.setScissor(
      gpu.Scissor(
        x: _splitColumn,
        width: width - _splitColumn,
        height: _dimensions.height.toInt(),
      ),
    );
  }

  void _scissorFullTarget() => _renderPass.setScissor(
    gpu.Scissor(
      width: _dimensions.width.toInt(),
      height: _dimensions.height.toInt(),
    ),
  );

  static bool _warnedDebugViewsCompiledOut = false;

  // A material that would show a view itself was built without the views.
  static void _warnDebugViewsCompiledOut() {
    if (_warnedDebugViewsCompiledOut) return;
    _warnedDebugViewsCompiledOut = true;
    debugPrint(
      'flutter_scene: surface debug views are compiled out of this build, so '
      'materials show only the geometry and identity channels. Set '
      "flutter_scene's debug_views hook user-define in the app's pubspec to "
      "compile them in, plus flutter_scene_debug_views under the app's own "
      'name if its hook builds materials or engine assets:\n'
      '  hooks:\n'
      '    user_defines:\n'
      '      flutter_scene:\n'
      '        debug_views: true',
    );
  }

  // Binds the DebugViewInfo block for the draw about to be recorded. Every
  // participating shader declares it, so it is bound even when no view is
  // active (once per material run, the shared off block); an active view
  // binds per draw, since the identity seeds are per item.
  void _bindDebugView(Material material, RenderItem? item, bool fallback) {
    if (_coveragePass) return;
    if (!fallback && !material.drawsDebugViews(_lighting)) return;
    final shader = fallback
        ? _debugFallbackShader
        : material.fragmentShaderForLighting(_lighting);
    if (fallback) {
      // The fallback replaces the material's own shader, so its bind never
      // supplied the view block the debug hook reads.
      EngineLightingUniforms.bindViewInfo(
        _renderPass,
        shader,
        _transientsBuffer,
        _lighting,
      );
    }
    final slot = shader.cachedUniformSlot('DebugViewInfo');
    final view = _effectiveDebugView(item);
    if (!view.isActive) {
      if (identical(_debugViewBoundMaterial, material) &&
          identical(_debugViewBoundShader, shader)) {
        return;
      }
      _renderPass.bindUniform(
        slot,
        _debugViewInactive ??= _transientsBuffer.emplace(
          ByteData.sublistView(DebugViewFrame.inactive),
        ),
      );
      _debugViewBoundMaterial = material;
      _debugViewBoundShader = shader;
      return;
    }
    _debugView!.pack(
      _debugViewScratch,
      view,
      objectSeed: item == null ? 0 : identityHashCode(item.sourceNode ?? item),
      materialSeed: identityHashCode(material),
      raster: _raster,
      pixelScale: _pixelScale,
    );
    _renderPass.bindUniform(
      slot,
      _transientsBuffer.emplace(scratchBytesOf(_debugViewScratch)),
    );
    // A per-draw block; the next draw with this material must rebind.
    _debugViewBoundMaterial = null;
  }

  void _bindMaterial(
    Material material,
    gpu.Shader? materialVertex,
    double fade, {
    bool fallback = false,
    bool windingFlipped = false,
  }) {
    final lightOffset = material.lightListOffset;
    final lightCount = material.lightListCount;
    final lightChannelMask = material.lightChannelMask;
    final receivesShadows = material.drawReceivesShadows;
    final modelScaleX = material.modelScaleX;
    final modelScaleY = material.modelScaleY;
    final modelScaleZ = material.modelScaleZ;
    if (identical(_boundMaterial, material) &&
        identical(_boundMaterialVertex, materialVertex) &&
        _boundMaterialFallback == fallback &&
        _boundMaterialFaceCull == _faceCull &&
        _boundMaterialFade == fade &&
        _boundMaterialLightOffset == lightOffset &&
        _boundMaterialLightCount == lightCount &&
        _boundMaterialLightChannelMask == lightChannelMask &&
        _boundMaterialReceivesShadows == receivesShadows &&
        (!material.usesModelScale ||
            _boundMaterialModelScaleX == modelScaleX &&
                _boundMaterialModelScaleY == modelScaleY &&
                _boundMaterialModelScaleZ == modelScaleZ)) {
      return;
    }
    final winding = windingFlipped
        ? gpu.WindingOrder.clockwise
        : gpu.WindingOrder.counterClockwise;
    if (_coveragePass || fallback) {
      // The coverage pre-draw and the fallback debug shader have none of the
      // material's fragment slots; only the pass state and the vertex stage
      // are the material's.
      _renderPass.setCullMode(material.renderCullMode);
      _renderPass.setWindingOrder(winding);
      if (_coveragePass) _bindCoverage(material, fade);
    } else {
      material.lodFade = fade;
      material.drawWindingOrder = winding;
      material.bind(_renderPass, _transientsBuffer, _lighting);
      // A bind outside the encoder gets the default again.
      material.drawWindingOrder = gpu.WindingOrder.counterClockwise;
      material.bindPassDepth(
        _renderPass,
        material.fragmentShaderForLighting(_lighting),
        _transientsBuffer,
        viewProjection: _drawCameraTransform,
        cameraPosition: _lighting.cameraPosition ?? _camera.position,
        cameraForward: _lighting.cameraForward ?? Vector3(0.0, 0.0, -1.0),
        orthographic: _lighting.orthographic,
      );
    }
    final faceCull = _faceCull;
    if (faceCull != null) _renderPass.setCullMode(faceCull);
    _boundMaterialFaceCull = faceCull;
    _boundWindingOrder = null;
    if (materialVertex != null) {
      material.bindVertexStage(_renderPass, materialVertex, _transientsBuffer);
    }
    _boundMaterialFallback = fallback;
    _boundMaterial = material;
    _boundMaterialVertex = materialVertex;
    _boundMaterialFade = fade;
    _boundMaterialLightOffset = lightOffset;
    _boundMaterialLightCount = lightCount;
    _boundMaterialLightChannelMask = lightChannelMask;
    _boundMaterialReceivesShadows = receivesShadows;
    _boundMaterialModelScaleX = modelScaleX;
    _boundMaterialModelScaleY = modelScaleY;
    _boundMaterialModelScaleZ = modelScaleZ;
  }

  // Binds the coverage pre-draw's fragment inputs: the cross-fade [fade] and
  // the material's alpha mask, or a mask that keeps everything.
  void _bindCoverage(Material material, double fade) {
    final surface = material.coverageSurfaceShader;
    // The pipeline was resolved with the plain shader or its clip twin.
    final shader = _boundPipeline!.fragmentShader;
    _coverageInfoScratch[0] = fade;
    _renderPass.bindUniform(
      shader.getUniformSlot('CoverageInfo'),
      _transientsBuffer.emplace(_coverageInfoBytes),
    );
    if (clipInUse) {
      if (_capRow >= 0) {
        _clipBinding.bindRow(_renderPass, shader, _transientsBuffer, _capRow);
      } else {
        _clipBinding.bind(
          _renderPass,
          shader,
          material,
          _transientsBuffer,
          cut: materialTakesClip(material),
        );
      }
    }
    // A material's own coverage shader binds its mask with the rest of what
    // it reads.
    if (surface != null) {
      material.bindCoverageSurface(
        _renderPass,
        surface,
        _transientsBuffer,
        _lighting,
      );
      return;
    }
    if (material.depthAlphaMasked) {
      material.bindDepthAlphaMask(_renderPass, shader, _transientsBuffer);
      return;
    }
    _renderPass.bindUniform(
      shader.getUniformSlot('MaskInfo'),
      _transientsBuffer.emplace(_noMaskInfo),
    );
    _renderPass.bindTexture(
      shader.getUniformSlot('mask_texture'),
      Material.whitePlaceholder(null),
      sampler: _coverageMaskSampler,
    );
  }

  void _setWindingOrder(gpu.WindingOrder windingOrder) {
    if (_boundWindingOrder == windingOrder) return;
    _renderPass.setWindingOrder(windingOrder);
    _boundWindingOrder = windingOrder;
  }

  void _setPrimitiveType(gpu.PrimitiveType primitiveType) {
    if (_boundPrimitiveType == primitiveType) return;
    _renderPass.setPrimitiveType(primitiveType);
    _boundPrimitiveType = primitiveType;
  }

  void _bindGeometry(
    Geometry geometry,
    Matrix4 worldTransform,
    Material material,
    gpu.Shader? materialVertex,
  ) {
    final depthBias = material.depthBias;
    final depthKey = depthOffsetKey(
      _raster,
      material.depthLayer,
      material.tieBreakRank,
    );
    setCurrentDrawDepthOffset(
      _raster,
      material.depthLayer,
      material.tieBreakRank,
      pixelSlope: _pixelSlope,
    );
    geometry.useVertexAttributes(material.vertexAttributesFor(materialVertex));
    // Morphed geometry takes the full bind, which also binds its morph stage.
    if (geometry is UnskinnedGeometry && geometry.morphTargets == null) {
      geometry.bindGeometryBuffers(_renderPass);
      final shader = materialVertex ?? geometry.vertexShader;
      if (!identical(_boundFrameInfoShader, shader) ||
          _boundFrameInfoDepthBias != depthBias ||
          _boundFrameInfoDepthKey != depthKey) {
        bindUnskinnedFrameInfo(
          _renderPass,
          _transientsBuffer,
          shader,
          _drawCameraTransform,
          _cameraPosition,
          depthBias: depthBias,
        );
        _boundFrameInfoShader = shader;
        _boundFrameInfoDepthBias = depthBias;
        _boundFrameInfoDepthKey = depthKey;
      }
    } else {
      geometry.bind(
        _renderPass,
        _transientsBuffer,
        worldTransform,
        _drawCameraTransform,
        _cameraPosition,
        shaderOverride: materialVertex,
        depthBias: depthBias,
      );
      // The full bind rebinds FrameInfo, possibly on the cached shader.
      _boundFrameInfoShader = null;
      _boundFrameInfoDepthBias = double.nan;
      _boundFrameInfoDepthKey = -1;
    }
  }

  void _bindPackedInstances(Float32List packed, int slot) {
    final watch = profileRendering ? (Stopwatch()..start()) : null;
    bindInstanceData(_renderPass, packed, slot: slot);
    if (profileRendering) {
      watch!.stop();
      _instanceBindMicros += watch.elapsedMicroseconds;
      _instanceBytes += packed.lengthInBytes;
    }
  }

  void _drawGeometry(
    Geometry geometry,
    Material material, {
    int instanceCount = 1,
  }) {
    if (profileRendering) {
      _encodedDraws++;
      _encodedInstances += instanceCount;
    }
    drawOrRejectPipeline(
      _renderPass,
      geometry,
      _boundPipeline,
      instanceCount: instanceCount,
      material: material,
    );
  }

  // Tells the capture recorder what the next draws are, at the cost of one
  // null check per encode in steady state.
  void _describeDraw(
    RenderItem item,
    Geometry geometry,
    Material material,
    gpu.Shader? materialVertex,
    gpu.RenderPipeline pipeline, {
    int batchedItems = 1,
    BatchBreakReason batchBreak = BatchBreakReason.none,
  }) {
    final recorder = activeDrawRecorder;
    if (recorder == null) return;
    recorder.setContext(
      DrawContext(
        phase: _phase,
        item: item,
        geometry: geometry,
        material: material,
        vertexShader: materialVertex ?? geometry.vertexShader,
        fragmentShader: _coveragePass
            ? pipeline.fragmentShader
            : material.fragmentShaderForLighting(_lighting),
        pipeline: pipeline,
        batchedItems: batchedItems,
        batchBreak: batchBreak,
      ),
    );
  }

  void _encode(
    gpu.RenderPipeline pipeline,
    Matrix4 worldTransform,
    Geometry geometry,
    Material material,
    bool windingFlipped,
    double fade, {
    RenderItem? item,
    BatchBreakReason batchBreak = BatchBreakReason.none,
  }) {
    if (item == null) {
      _encodeSingle(
        pipeline,
        worldTransform,
        geometry,
        material,
        windingFlipped,
        fade,
        batchBreak: batchBreak,
      );
      return;
    }
    final selection = beginMeshDraw(
      item,
      geometry,
      MeshDrawPass.color,
      _cameraPosition,
      _primaryView,
    );
    try {
      if (selection.instanceCount == 0) return;
      _encodeSingle(
        pipeline,
        worldTransform,
        geometry,
        material,
        windingFlipped,
        fade,
        item: item,
        batchBreak: batchBreak,
      );
    } finally {
      endMeshDraw(geometry);
    }
  }

  void _encodeSingle(
    gpu.RenderPipeline pipeline,
    Matrix4 worldTransform,
    Geometry geometry,
    Material material,
    bool windingFlipped,
    double fade, {
    RenderItem? item,
    BatchBreakReason batchBreak = BatchBreakReason.none,
    bool? debugFallback,
  }) {
    final viewSide = debugFallback == null
        ? _litSplitViewPipeline(item, material, geometry)
        : null;
    if (viewSide != null) {
      for (final (side, sidePipeline) in [
        (false, pipeline),
        (true, viewSide),
      ]) {
        side ? _scissorViewSide() : _scissorLitSide();
        _encodeSingle(
          sidePipeline,
          worldTransform,
          geometry,
          material,
          windingFlipped,
          fade,
          item: item,
          batchBreak: batchBreak,
          debugFallback: side,
        );
      }
      _scissorFullTarget();
      return;
    }
    final fallback =
        debugFallback ?? _usesDebugFallback(item, material, geometry);
    // Bindings persist across draws within a pass, and every draw binds its
    // full slot set, so clearing is only needed when the pipeline (and with
    // it the shaders' slot layouts) changes; a stale entry from a different
    // layout could otherwise leak into the next command. Opaque draws are
    // pipeline-sorted, so same-pipeline runs skip the clear, which lets the
    // per-draw engine-lighting rebind be skipped too (see
    // EngineLightingUniforms); each bind marshals its slot name across the
    // FFI, and re-issuing the full set per item dominated main-thread frame
    // time in draw-heavy scenes.
    if (!identical(_boundPipeline, pipeline)) {
      _clearBindings();
    }
    _bindPipeline(pipeline);
    // A `vertex { }` material supplies its own vertex shader for this mesh
    // type; the geometry must bind FrameInfo (and skinned's joints texture)
    // against it, since its uniform slots can differ from the engine default.
    final materialVertex = material.vertexShaderForGeometry(geometry);
    if (item != null) {
      _describeDraw(
        item,
        geometry,
        material,
        materialVertex,
        pipeline,
        batchBreak: batchBreak,
      );
    }
    _bindGeometry(geometry, worldTransform, material, materialVertex);
    if (geometry.bindsModelTransformInstance) {
      // The model matrix arrives through the instance-rate vertex buffer,
      // bound to the slot after the geometry's vertex streams.
      bindSingleInstanceData(
        _renderPass,
        worldTransform,
        slot: geometry.vertexStreamCount,
        // A single draw has no per-instance source, so declared attributes
        // read zero.
        attributeFloats: material.instanceAttributes?.floatCount ?? 0,
      );
    }
    _bindMaterial(
      material,
      materialVertex,
      fade,
      fallback: fallback,
      windingFlipped: windingFlipped,
    );
    _bindDebugView(material, item, fallback);
    // A mirrored transform reverses triangle winding. Set both cases because
    // a cached material bind no longer resets it between compatible draws.
    _setWindingOrder(
      windingFlipped
          ? gpu.WindingOrder.clockwise
          : gpu.WindingOrder.counterClockwise,
    );
    _setPrimitiveType(geometry.primitiveType);
    _drawGeometry(geometry, material);
  }

  /// Draws an opaque instanced item with hardware instancing: the instance
  /// world transforms are packed into an instance-rate vertex buffer and the
  /// whole set draws with one call per winding-parity group (mirrored
  /// instances reverse triangle winding, so they draw as a second group
  /// under the flipped winding order).
  ///
  /// Geometry without an instanced vertex layout (skinned) falls back to a
  /// per-instance loop through the per-draw uniform path.
  void _encodeInstanced(
    gpu.RenderPipeline pipeline,
    Matrix4 nodeTransform,
    Geometry geometry,
    Material material,
    List<Matrix4> instances,
    List<Vector4> colors,
    bool windingFlipped,
    double fade, {
    List<bool>? instanceWindingFlipped,
    List<int>? instanceIndices,
    Vector3? sortBackToFrontFrom,
    Float32List? packedWorldData,
    Uint8List? packedWorldWindingFlipped,
    Float32List? attributeData,
    int attributeFloats = 0,
    RenderItem? item,
    BatchBreakReason batchBreak = BatchBreakReason.none,
    bool? debugFallback,
  }) {
    final viewSide = debugFallback == null
        ? _litSplitViewPipeline(item, material, geometry)
        : null;
    if (viewSide != null) {
      for (final (side, sidePipeline) in [
        (false, pipeline),
        (true, viewSide),
      ]) {
        side ? _scissorViewSide() : _scissorLitSide();
        _encodeInstanced(
          sidePipeline,
          nodeTransform,
          geometry,
          material,
          instances,
          colors,
          windingFlipped,
          fade,
          instanceWindingFlipped: instanceWindingFlipped,
          instanceIndices: instanceIndices,
          sortBackToFrontFrom: sortBackToFrontFrom,
          packedWorldData: packedWorldData,
          packedWorldWindingFlipped: packedWorldWindingFlipped,
          attributeData: attributeData,
          attributeFloats: attributeFloats,
          item: item,
          batchBreak: batchBreak,
          debugFallback: side,
        );
      }
      _scissorFullTarget();
      return;
    }
    final selection = item == null
        ? MeshDrawSelection.all
        : beginMeshDraw(
            item,
            geometry,
            MeshDrawPass.color,
            _cameraPosition,
            _primaryView,
          );
    try {
      if (selection.instanceCount == 0) return;
      _encodeInstancedBody(
        pipeline,
        nodeTransform,
        geometry,
        material,
        instances,
        colors,
        windingFlipped,
        fade,
        instanceWindingFlipped: instanceWindingFlipped,
        instanceIndices: instanceIndices,
        sortBackToFrontFrom: sortBackToFrontFrom,
        packedWorldData: packedWorldData,
        packedWorldWindingFlipped: packedWorldWindingFlipped,
        attributeData: attributeData,
        attributeFloats: attributeFloats,
        item: item,
        batchBreak: batchBreak,
        instanceLimit: selection.instanceCount,
        debugFallback: debugFallback,
      );
    } finally {
      endMeshDraw(geometry);
    }
  }

  void _encodeInstancedBody(
    gpu.RenderPipeline pipeline,
    Matrix4 nodeTransform,
    Geometry geometry,
    Material material,
    List<Matrix4> instances,
    List<Vector4> colors,
    bool windingFlipped,
    double fade, {
    List<bool>? instanceWindingFlipped,
    List<int>? instanceIndices,
    Vector3? sortBackToFrontFrom,
    Float32List? packedWorldData,
    Uint8List? packedWorldWindingFlipped,
    Float32List? attributeData,
    int attributeFloats = 0,
    RenderItem? item,
    BatchBreakReason batchBreak = BatchBreakReason.none,
    int? instanceLimit,
    bool? debugFallback,
  }) {
    checkInstanceRecordWidth(material.instanceAttributes, attributeFloats);
    if (!identical(_boundPipeline, pipeline)) {
      _clearBindings();
    }
    _bindPipeline(pipeline);
    final materialVertex = material.vertexShaderForGeometry(geometry);
    if (item != null) {
      _describeDraw(
        item,
        geometry,
        material,
        materialVertex,
        pipeline,
        batchBreak: batchBreak,
      );
    }
    final fallback =
        debugFallback ?? _usesDebugFallback(item, material, geometry);
    _bindMaterial(material, materialVertex, fade, fallback: fallback);
    _bindDebugView(material, item, fallback);
    _setPrimitiveType(geometry.primitiveType);

    final allInstances = instanceIndices == null;
    instanceIndices = limitInstanceIndices(
      instanceIndices,
      instances.length,
      instanceLimit,
    );
    if (!geometry.drawsInstancesTogether) {
      // TODO(instance-draw-order): sort these back to front when asked, as the
      // packed path does.
      final count = instanceIndices?.length ?? instances.length;
      for (var slot = 0; slot < count; slot++) {
        final instanceIndex = instanceIndices?[slot] ?? slot;
        final instanceTransform = instances[instanceIndex];
        _bindGeometry(
          geometry,
          nodeTransform * instanceTransform,
          material,
          materialVertex,
        );
        // Each instance can itself mirror; combine with the node's parity.
        final flip = windingFlipped != (instanceTransform.determinant() < 0);
        _setWindingOrder(
          flip ? gpu.WindingOrder.clockwise : gpu.WindingOrder.counterClockwise,
        );
        _drawGeometry(geometry, material);
      }
      return;
    }

    _bindGeometry(geometry, nodeTransform, material, materialVertex);
    if (sortBackToFrontFrom == null &&
        allInstances &&
        packedWorldData != null &&
        packedWorldWindingFlipped != null) {
      final flipped = bindRetainedInstanceData(
        _renderPass,
        packedWorldData,
        packedWorldWindingFlipped,
        slot: geometry.vertexStreamCount,
      );
      if (flipped != null) {
        _setWindingOrder(
          flipped
              ? gpu.WindingOrder.clockwise
              : gpu.WindingOrder.counterClockwise,
        );
        _drawGeometry(
          geometry,
          material,
          instanceCount: instanceIndices?.length ?? instances.length,
        );
        return;
      }
    }
    final packWatch = profileRendering ? (Stopwatch()..start()) : null;
    final packed =
        sortBackToFrontFrom == null &&
            packedWorldData != null &&
            packedWorldWindingFlipped != null
        ? packInstanceDataBatches(
            transientInstancePackingScratch.singleCachedBatch(
              packedWorldData: packedWorldData,
              packedWindingFlipped: packedWorldWindingFlipped,
              indices: instanceIndices,
              attributeFloats: attributeFloats,
            ),
            attributeFloats: attributeFloats,
            scratch: transientInstancePackingScratch,
          )
        : packInstanceData(
            nodeTransform,
            instances,
            colors,
            nodeWindingFlipped: windingFlipped,
            instanceWindingFlipped: instanceWindingFlipped,
            indices: instanceIndices,
            sortBackToFrontFrom: sortBackToFrontFrom,
            attributeData: attributeData,
            attributeFloats: attributeFloats,
            scratch: transientInstancePackingScratch,
          );
    if (profileRendering) {
      packWatch!.stop();
      _instancePackMicros += packWatch.elapsedMicroseconds;
    }
    transientInstancePackingScratch.releaseSingleBatch();
    final instanceSlot = geometry.vertexStreamCount;
    if (packed.ccwCount > 0) {
      _bindPackedInstances(packed.ccw, instanceSlot);
      _setWindingOrder(gpu.WindingOrder.counterClockwise);
      _drawGeometry(geometry, material, instanceCount: packed.ccwCount);
    }
    if (packed.cwCount > 0) {
      _bindPackedInstances(packed.cw, instanceSlot);
      _setWindingOrder(gpu.WindingOrder.clockwise);
      _drawGeometry(geometry, material, instanceCount: packed.cwCount);
    }
  }

  void _encodeInstancedBatches(
    gpu.RenderPipeline pipeline,
    Geometry geometry,
    Material material,
    List<InstanceDataBatch> batches,
    double fade, {
    RenderItem? item,
    int batchedItems = 1,
    BatchBreakReason batchBreak = BatchBreakReason.none,
    bool? debugFallback,
  }) {
    // Cross-node batching synthesizes instances, so a material declaring
    // per-instance attributes is kept out of it (see opaqueBatchEnd).
    assert(material.instanceAttributes == null);
    final viewSide = debugFallback == null
        ? _litSplitViewPipeline(item, material, geometry)
        : null;
    if (viewSide != null) {
      for (final (side, sidePipeline) in [
        (false, pipeline),
        (true, viewSide),
      ]) {
        side ? _scissorViewSide() : _scissorLitSide();
        _encodeInstancedBatches(
          sidePipeline,
          geometry,
          material,
          batches,
          fade,
          item: item,
          batchedItems: batchedItems,
          batchBreak: batchBreak,
          debugFallback: side,
        );
      }
      _scissorFullTarget();
      return;
    }
    if (!identical(_boundPipeline, pipeline)) {
      _clearBindings();
    }
    _bindPipeline(pipeline);
    final materialVertex = material.vertexShaderForGeometry(geometry);
    if (item != null) {
      _describeDraw(
        item,
        geometry,
        material,
        materialVertex,
        pipeline,
        batchedItems: batchedItems,
        batchBreak: batchBreak,
      );
    }
    final fallback =
        debugFallback ?? _usesDebugFallback(item, material, geometry);
    _bindMaterial(material, materialVertex, fade, fallback: fallback);
    // TODO(debug-views): a cross-node batch carries the first item's object
    // seed, so its members share one object color.
    _bindDebugView(material, item, fallback);
    _setPrimitiveType(geometry.primitiveType);
    _bindGeometry(geometry, _identityTransform, material, materialVertex);
    final packWatch = profileRendering ? (Stopwatch()..start()) : null;
    final packed = packInstanceDataBatches(
      batches,
      scratch: transientInstancePackingScratch,
    );
    if (profileRendering) {
      packWatch!.stop();
      _instancePackMicros += packWatch.elapsedMicroseconds;
    }
    final instanceSlot = geometry.vertexStreamCount;
    if (packed.ccwCount > 0) {
      _bindPackedInstances(packed.ccw, instanceSlot);
      _setWindingOrder(gpu.WindingOrder.counterClockwise);
      _drawGeometry(geometry, material, instanceCount: packed.ccwCount);
    }
    if (packed.cwCount > 0) {
      _bindPackedInstances(packed.cw, instanceSlot);
      _setWindingOrder(gpu.WindingOrder.clockwise);
      _drawGeometry(geometry, material, instanceCount: packed.cwCount);
    }
  }

  static final Matrix4 _identityTransform = Matrix4.identity();

  /// Sorts and emits every deferred draw, then finishes recording.
  ///
  /// Opaque draws are sorted by pipeline, material, and geometry, with
  /// front-to-back depth only as the last tie-breaker, and drawn first.
  /// Translucent draws are then sorted back-to-front and drawn with
  /// premultiplied source-over blending and depth writes disabled. After this
  /// returns the encoder has finished recording into its render pass; the
  /// caller submits the owning command buffer.
  void flush() {
    flushOpaque();
    flushTranslucent();
  }

  /// Emits only the opaque phase (see [flush]). Used with [flushTranslucent]
  /// when the scene pass snapshots the opaque color between them.
  void flushOpaque() {
    _phase = DrawPhase.opaque;
    // Froxel-lit fragments read their lights from the view's grid, so the
    // items' own light lists neither order nor split the opaque runs.
    final froxelLighting = _lighting.froxels != null;
    final sortWatch = profileRendering ? (Stopwatch()..start()) : null;
    _sortOpaque(froxelLighting);
    sortWatch?.stop();
    final encodeWatch = profileRendering ? (Stopwatch()..start()) : null;
    final capping = clipInUse && _capsSections;
    var index = 0;
    while (index < _opaqueRecords.length) {
      final record = _opaqueRecords[index];
      final end = _prepareOpaqueRun(index, froxelLighting);
      // Only a capture asks why a run ended; steady state skips the walk.
      final batchBreak = activeDrawRecorder == null
          ? BatchBreakReason.none
          : opaqueBatchBreakReason(
              _opaqueRecords[end - 1],
              end < _opaqueRecords.length ? _opaqueRecords[end] : null,
              froxelLighting: froxelLighting,
            );
      if (capping &&
          record.coveragePipeline != null &&
          record.material.capsSections &&
          record.material.clipsToScene &&
          // A ribbon or a card has no inside to fill.
          !record.geometry.isDoubleSided &&
          record.geometry.primitiveType == gpu.PrimitiveType.triangle) {
        _capRuns.add(index);
      }
      // A surface that cuts itself out first draws its coverage, writing
      // depth and a stencil mark only where it is kept, then shades exactly
      // the marked pixels (clearing the mark) with an equal depth test. The
      // mark keeps a coplanar surface drawn earlier, whose depth can equal
      // this one's, from passing the equal test where this surface is cut
      // away. The opaque shaders never discard, which keeps early depth
      // testing and hidden-surface removal on for every other draw. The
      // coverage carries the cross-fade, so the color draw shades at full
      // coverage.
      final coverage = record.coveragePipeline;
      if (coverage != null) {
        _coveragePass = true;
        _renderPass.setStencilReference(1);
        _renderPass.setStencilConfig(_markCoverage);
        _encodeOpaqueRun(index, end, coverage, record.fade, batchBreak);
        _coveragePass = false;
        _renderPass.setStencilConfig(_testCoverage);
        _renderPass.setDepthCompareOperation(gpu.CompareFunction.equal);
        _renderPass.setDepthWriteEnable(false);
        _encodeOpaqueRun(index, end, record.pipeline, 1.0, batchBreak);
        _renderPass.setStencilConfig(_noStencil);
        _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
        _renderPass.setDepthWriteEnable(true);
      } else {
        _encodeOpaqueRun(index, end, record.pipeline, 1.0, batchBreak);
      }
      index = end;
    }
    if (_capRuns.isNotEmpty) {
      sectionCapPass?.call(this, froxelLighting);
      _capRuns.clear();
    }
    encodeWatch?.stop();
    if (profileRendering) {
      _opaqueSortMicros = sortWatch!.elapsedMicroseconds;
      _opaqueEncodeMicros = encodeWatch!.elapsedMicroseconds;
    }
    for (final record in _opaqueRecords) {
      if (_opaqueRecordPool.length == _recordPoolLimit) break;
      record.release();
      _opaqueRecordPool.add(record);
    }
    _opaqueRecords.clear();
  }

  // Readies the opaque run starting at [index] for encoding: the per-draw
  // state its first record carries, and the instance batches when it holds
  // more than one record. Returns where the run ends.
  int _prepareOpaqueRun(int index, bool froxelLighting) {
    final record = _opaqueRecords[index];
    final item = record.item;
    record.material.lightListOffset = froxelLighting ? 0 : item.lightListOffset;
    record.material.lightListCount = froxelLighting ? 0 : item.lightListCount;
    record.material.lightChannelMask = item.lightChannelMask;
    record.material.drawReceivesShadows = item.receivesShadows;
    record.material.setModelScaleFromTransform(item.worldTransform);
    item.applyJointsTexture(record.geometry);
    item.applyMorphWeights(record.geometry);

    final end = opaqueBatchEnd(
      _opaqueRecords,
      index,
      froxelLighting: froxelLighting,
    );
    if (end > index + 1) {
      activeRenderCounters.batches++;
      activeRenderCounters.batchedItems += end - index;
      _batchPool.reset();
      for (var batchIndex = index; batchIndex < end; batchIndex++) {
        final item = _opaqueRecords[batchIndex].item;
        _batchPool.addFor(
          item,
          indices: item.visibleInstanceIndices,
          windingFlipped: _opaqueRecords[batchIndex].windingFlipped,
        );
      }
    }
    return end;
  }

  // Whether this flush fills the faces the scene's clip planes cut.
  bool get _capsSections {
    if (sectionCapPass == null) return false;
    final clip = FrameClip.current;
    return clip.caps != null && clip.capMaterial != null && _debugView == null;
  }

  /// The pass that fills cut faces, installed the first time a scene is
  /// given a cap material, so an app that never caps a section carries none
  /// of it.
  static void Function(SceneEncoder encoder, bool froxelLighting)?
  sectionCapPass;

  /// What [sectionCapPass] is set to.
  static void encodeSectionCaps(SceneEncoder encoder, bool froxelLighting) =>
      encoder._encodeSectionCaps(froxelLighting);

  // Where each run that takes part in section caps starts in the records.
  final List<int> _capRuns = [];
  // The scene plane row the cap count is being taken for, or -1.
  int _capRow = -1;

  // Counts front faces down and back faces up, so a pixel ends at zero
  // unless its ray ends inside a mesh.
  static final gpu.StencilConfig _countFront = gpu.StencilConfig(
    depthFailureOperation: gpu.StencilOperation.decrementWrap,
    depthStencilPassOperation: gpu.StencilOperation.decrementWrap,
  );
  static final gpu.StencilConfig _countBack = gpu.StencilConfig(
    depthFailureOperation: gpu.StencilOperation.incrementWrap,
    depthStencilPassOperation: gpu.StencilOperation.incrementWrap,
  );
  static final gpu.StencilConfig _fillCounted = gpu.StencilConfig(
    compareFunction: gpu.CompareFunction.notEqual,
    depthFailureOperation: gpu.StencilOperation.zero,
    depthStencilPassOperation: gpu.StencilOperation.zero,
  );
  static final gpu.StencilConfig _zeroStencil = gpu.StencilConfig(
    depthFailureOperation: gpu.StencilOperation.zero,
    depthStencilPassOperation: gpu.StencilOperation.zero,
  );
  // Leaves the color target as it is.
  static const MaterialBlendState _keepColor = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.zero,
    destinationColorFactor: MaterialBlendFactor.one,
    sourceAlphaFactor: MaterialBlendFactor.zero,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );
  static final gpu.Shader _fullscreenVertex =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _copyFragment = baseShaderLibrary['CopyFragment']!;
  static final gpu.BufferView _fullscreenQuad = () {
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
    return gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: 48);
  }();
  static final Matrix4 _identity = Matrix4.identity();

  // Fills the faces the scene's clip planes cut through closed meshes.
  //
  // For one plane at a time: the stencil is zeroed, every capped run is
  // drawn again cut by that plane alone with no depth test, counting its
  // back faces up and front faces down, and the plane's cap polygon is
  // shaded where the count is not zero. A ray that ends inside a mesh at the
  // plane leaves an unmatched face, so the count marks the cross-section.
  // The cap is depth tested, so whatever is in front still hides it.
  void _encodeSectionCaps(bool froxelLighting) {
    final clip = FrameClip.current;
    final caps = clip.caps!;
    final material = clip.capMaterial!;
    if (ChunkedShaderLibrary.hasUnloadedChunks &&
        material.fragmentShaderAwaited(_lighting)) {
      shaderChunkMissed = true;
      return;
    }
    for (var row = 0; row < caps.count; row++) {
      final geometry = caps.geometryOf(row);
      if (geometry == null) continue;
      final vertexLayout = geometry.instancedVertexLayoutFor(
        material.instanceAttributes,
        material.vertexAttributesFor(null),
      );
      final fragment = material.fragmentShaderForLighting(_lighting);
      final pipeline =
          cachedRenderPipeline(geometry.vertexShader, fragment, vertexLayout) ??
          _resolveRecordPipeline(
            geometry.vertexShader,
            fragment,
            vertexLayout,
            material,
            geometry,
          );
      if (pipeline == null) continue;

      // Zero the stencil over the whole target.
      _clearBindings();
      _boundPipeline = null;
      _renderPass.bindPipeline(
        resolvePipeline(_fullscreenVertex, _copyFragment),
      );
      _renderPass.setColorBlendEnable(true);
      applyMaterialBlendState(_renderPass, _keepColor);
      _renderPass.setDepthWriteEnable(false);
      _renderPass.setDepthCompareOperation(gpu.CompareFunction.always);
      _renderPass.setCullMode(gpu.CullMode.none);
      _renderPass.setPrimitiveType(gpu.PrimitiveType.triangle);
      _renderPass.setStencilReference(0);
      _renderPass.setStencilConfig(_zeroStencil);
      bindVertexBufferCompat(_renderPass, _fullscreenQuad, 6);
      _renderPass.bindTexture(
        _copyFragment.cachedUniformSlot('source_texture'),
        Material.whitePlaceholder(null),
      );
      drawCompat(_renderPass, 6);
      _clearBindings();

      // Count the faces this plane leaves open.
      _renderPass.setStencilConfig(
        _countFront,
        targetFace: gpu.StencilFace.front,
      );
      _renderPass.setStencilConfig(
        _countBack,
        targetFace: gpu.StencilFace.back,
      );
      _coveragePass = true;
      _capRow = row;
      _faceCull = gpu.CullMode.none;
      for (final index in _capRuns) {
        final end = _prepareOpaqueRun(index, froxelLighting);
        _encodeOpaqueRun(
          index,
          end,
          _opaqueRecords[index].coveragePipeline!,
          1.0,
          BatchBreakReason.none,
        );
      }
      _coveragePass = false;
      _capRow = -1;
      _faceCull = null;

      // Shade the cap where the count is not zero, clearing it.
      _writeColor();
      _renderPass.setDepthWriteEnable(true);
      _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
      _renderPass.setStencilConfig(_fillCounted);
      material
        ..lightListOffset = 0
        ..lightListCount = 0
        ..lightChannelMask = 0xFF
        ..drawReceivesShadows = true;
      _encode(pipeline, _identity, geometry, material, false, 1.0);
    }
    _renderPass.setStencilConfig(_noStencil);
    _writeColor();
    _renderPass.setDepthWriteEnable(true);
    _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
  }

  // Ends [_keepColor]. The factors go back too, since SwiftShader's Vulkan
  // reads zero and one as no color write even with blending off.
  void _writeColor() {
    _renderPass.setColorBlendEnable(false);
    applyMaterialBlendState(_renderPass, MaterialBlendState.premultiplied);
  }

  // Sorts the opaque records by render order, then by the state that splits
  // batches, then near to far. Keys go least significant first.
  void _sortOpaque(bool froxelLighting) {
    final records = _opaqueRecords;
    final count = records.length;
    if (count < 2) return;
    final sorter = _drawSorter..begin(count);
    final floats = sorter.floats;
    final ints = sorter.ints;
    final doubles = sorter.doubles;
    for (var i = 0; i < count; i++) {
      final record = records[i];
      floats[i] = _depthOf(record.item.worldTransform, record.geometry);
    }
    sorter.sortByFloats();
    for (var i = 0; i < count; i++) {
      doubles[i] = records[i].fade;
    }
    sorter.sortByDoubles();
    for (var i = 0; i < count; i++) {
      final item = records[i].item;
      ints[i] = item.lightChannelMask << 1 | (item.receivesShadows ? 0 : 1);
    }
    sorter.sortByInts();
    if (!froxelLighting) {
      for (var i = 0; i < count; i++) {
        ints[i] = records[i].item.lightListCount;
      }
      sorter.sortByInts();
      for (var i = 0; i < count; i++) {
        ints[i] = records[i].item.lightListOffset;
      }
      sorter.sortByInts();
    }
    for (var i = 0; i < count; i++) {
      ints[i] = records[i].geometryKey;
    }
    sorter.sortByInts();
    for (var i = 0; i < count; i++) {
      ints[i] = records[i].materialKey;
    }
    sorter.sortByInts();
    for (var i = 0; i < count; i++) {
      ints[i] = records[i].pipelineKey;
    }
    sorter.sortByInts();
    for (var i = 0; i < count; i++) {
      doubles[i] = records[i].item.renderOrder;
    }
    sorter.sortByDoubles();
    for (var i = 0; i < count; i++) {
      doubles[i] = records[i].material.renderOrder;
    }
    sorter.sortByDoubles();

    final order = sorter.order;
    for (var i = 0; i < count; i++) {
      _sortedOpaque.add(records[order[i]]);
    }
    records.setAll(0, _sortedOpaque);
    _sortedOpaque.clear();
  }

  // Encodes the opaque records [index, end) (one batchable run) with
  // [pipeline] at cross-fade coverage [fade].
  void _encodeOpaqueRun(
    int index,
    int end,
    gpu.RenderPipeline pipeline,
    double fade,
    BatchBreakReason batchBreak,
  ) {
    final record = _opaqueRecords[index];
    final item = record.item;
    if (end > index + 1) {
      _encodeInstancedBatches(
        pipeline,
        record.geometry,
        record.material,
        _batchPool.batches,
        fade,
        item: item,
        batchedItems: end - index,
        batchBreak: batchBreak,
      );
      return;
    }
    final instances = item.instanceTransforms;
    if (instances != null) {
      _encodeInstanced(
        pipeline,
        item.worldTransform,
        record.geometry,
        record.material,
        instances,
        item.instanceColors!,
        record.windingFlipped,
        fade,
        instanceWindingFlipped: item.instanceWindingFlipped,
        instanceIndices: item.visibleInstanceIndices,
        packedWorldData: record.windingFlipped == item.windingFlipped
            ? item.instanceWorldData
            : null,
        packedWorldWindingFlipped: record.windingFlipped == item.windingFlipped
            ? item.instanceWorldWindingFlipped
            : null,
        attributeData: item.instanceAttributeData,
        attributeFloats: item.instanceAttributeFloats,
        item: item,
        batchBreak: batchBreak,
      );
      return;
    }
    _encode(
      pipeline,
      item.worldTransform,
      record.geometry,
      record.material,
      record.windingFlipped,
      fade,
      item: item,
      batchBreak: batchBreak,
    );
  }

  void _recordProfile(
    int sortMicros,
    int encodeMicros,
    int draws,
    int instances,
  ) {
    _profile.add('sort', sortMicros);
    _profile.add('encode', encodeMicros);
    _profile.add('instance_pack', _instancePackMicros, trackMax: true);
    _profile.add('instance_bind', _instanceBindMicros);
    _profile.add('instance_bytes', _instanceBytes);
    _profile.add('draws', draws);
    _profile.add('instances', instances);
    final snapshot = _profile.endSample();
    _instancePackMicros = 0;
    _instanceBindMicros = 0;
    _instanceBytes = 0;
    _opaqueSortMicros = 0;
    _opaqueEncodeMicros = 0;
    if (snapshot == null) return;
    // ignore: avoid_print
    print(
      'FLUTTER_SCENE_PROFILE_ENCODER '
      'sort_mean_us=${snapshot.mean('sort')} '
      'encode_mean_us=${snapshot.mean('encode')} '
      'instance_pack_mean_us=${snapshot.mean('instance_pack')} '
      'instance_pack_max_us=${snapshot.max('instance_pack')} '
      'instance_bind_mean_us=${snapshot.mean('instance_bind')} '
      'instance_kib_mean=${snapshot.mean('instance_bytes') ~/ 1024} '
      'draws_mean=${snapshot.mean('draws')} '
      'instances_mean=${snapshot.mean('instances')}',
    );
  }

  bool _translucentPrepared = false;
  int _translucentCursor = 0;
  int _translucentSortMicros = 0;
  int _translucentEncodeMicros = 0;

  Rect2D _screenBoundsOf(_TranslucentRecord record) {
    final cached = record.screenBounds;
    if (cached != null) return cached;
    final bounds = record.item.worldBounds;
    if (bounds == null || _dimensions.isEmpty || record.item.lod != null) {
      return record.screenBounds = _dimensions.asRect();
    }
    return record.screenBounds = _projectBounds(bounds);
  }

  Rect2D _sceneColorSampleBoundsOf(_TranslucentRecord record) {
    final cached = record.sceneColorSampleBounds;
    if (cached != null) return cached;
    final expansion = record.material.sceneColorSampleBoundsExpansion;
    final bounds = record.item.worldBounds;
    if (expansion == null || bounds == null || record.item.lod != null) {
      return record.sceneColorSampleBounds = _dimensions.asRect();
    }
    var projected = _screenBoundsOf(record);
    if (expansion > 0) {
      final transform = record.worldTransform.storage;
      final scaleX = math.sqrt(
        transform[0] * transform[0] +
            transform[1] * transform[1] +
            transform[2] * transform[2],
      );
      final scaleY = math.sqrt(
        transform[4] * transform[4] +
            transform[5] * transform[5] +
            transform[6] * transform[6],
      );
      final scaleZ = math.sqrt(
        transform[8] * transform[8] +
            transform[9] * transform[9] +
            transform[10] * transform[10],
      );
      final worldExpansion =
          expansion * math.max(scaleX, math.max(scaleY, scaleZ));
      final expanded = Aabb3.copy(bounds)
        ..min.sub(Vector3.all(worldExpansion))
        ..max.add(Vector3.all(worldExpansion));
      projected = _projectBounds(expanded);
    }
    final filterFraction = record.material.sceneColorSampleFilterLodFraction;
    if (filterFraction > 0 && !projected.isEmpty) {
      final maxDimension = math.max(_dimensions.width, _dimensions.height);
      final lod = math.log(maxDimension) / math.ln2 * filterFraction;
      final filterRadius = 4.0 * math.pow(2.0, lod.ceil()).toDouble();
      projected = projected.inflate(filterRadius);
    }
    final viewport = _dimensions.asRect();
    return record.sceneColorSampleBounds = projected.intersect(viewport);
  }

  Rect2D _projectBounds(Aabb3 bounds) {
    if (_dimensions.isEmpty) return _dimensions.asRect();

    final min = bounds.min;
    final max = bounds.max;
    var anyBehind = false;
    var anyInFront = false;
    var left = double.infinity;
    var top = double.infinity;
    var right = double.negativeInfinity;
    var bottom = double.negativeInfinity;
    for (var i = 0; i < 8; i++) {
      final corner = Vector4(
        (i & 1) == 0 ? min.x : max.x,
        (i & 2) == 0 ? min.y : max.y,
        (i & 4) == 0 ? min.z : max.z,
        1,
      );
      final clip = _cameraTransform.transform(corner);
      if (clip.w <= 0) {
        anyBehind = true;
        continue;
      }
      anyInFront = true;
      final x = (clip.x / clip.w + 1) * 0.5 * _dimensions.width;
      final y = (1 - clip.y / clip.w) * 0.5 * _dimensions.height;
      if (x < left) left = x;
      if (y < top) top = y;
      if (x > right) right = x;
      if (y > bottom) bottom = y;
    }
    final viewport = _dimensions.asRect();
    if (!anyInFront || anyBehind) return viewport;
    return Rect2D.fromLTRB(
      left.clamp(0.0, _dimensions.width),
      top.clamp(0.0, _dimensions.height),
      right.clamp(0.0, _dimensions.width),
      bottom.clamp(0.0, _dimensions.height),
    );
  }

  int _nextSceneColorBatchEnd() {
    _prepareTranslucent();
    assert(_translucentCursor < _translucentRecords.length);
    assert(_readsSceneColor(_translucentRecords[_translucentCursor].material));
    return _sceneColorBatchEnd(
      _translucentRecords,
      _translucentCursor,
      _dimensions,
      readsSceneColor: (record) => _readsSceneColor(record.material),
      outputBounds: _screenBoundsOf,
      sampleBounds: _sceneColorSampleBoundsOf,
    );
  }

  // Material render order, then node render order, the leading sort keys of
  // every scene pass.
  static int _compareRenderOrder(
    Material materialA,
    RenderItem itemA,
    Material materialB,
    RenderItem itemB,
  ) {
    final byMaterial = materialA.renderOrder.compareTo(materialB.renderOrder);
    if (byMaterial != 0) return byMaterial;
    return itemA.renderOrder.compareTo(itemB.renderOrder);
  }

  // Render order first, then farthest first, then tree order, so draws that
  // tie keep one order from frame to frame.
  static int _backToFront(_TranslucentRecord a, _TranslucentRecord b) {
    final byOrder = _compareRenderOrder(a.material, a.item, b.material, b.item);
    if (byOrder != 0) return byOrder;
    final byDepth = b.depth.compareTo(a.depth);
    return byDepth != 0 ? byDepth : compareTreeOrder(a.item, b.item);
  }

  void _prepareTranslucent() {
    if (_translucentPrepared) return;
    final sortWatch = profileRendering ? (Stopwatch()..start()) : null;
    _translucentRecords.sort(_backToFront);
    sortWatch?.stop();
    _translucentSortMicros = sortWatch?.elapsedMicroseconds ?? 0;
    _translucentPrepared = true;
  }

  /// Whether a deferred translucent draw remains.
  bool get hasPendingTranslucent {
    _prepareTranslucent();
    return _translucentCursor < _translucentRecords.length;
  }

  /// Whether a pending translucent draw samples scene color.
  bool get hasPendingSceneColorReaders {
    _prepareTranslucent();
    for (var i = _translucentCursor; i < _translucentRecords.length; i++) {
      if (_readsSceneColor(_translucentRecords[i].material)) return true;
    }
    return false;
  }

  /// Whether the next translucent batch needs opaque scene color.
  bool get nextTranslucentBatchReadsSceneColor {
    _prepareTranslucent();
    if (_translucentCursor >= _translucentRecords.length) return false;
    return _readsSceneColor(_translucentRecords[_translucentCursor].material);
  }

  /// Whether the next translucent batch needs roughness-filtered scene color.
  bool get nextTranslucentBatchReadsFilteredSceneColor {
    _prepareTranslucent();
    if (_translucentCursor >= _translucentRecords.length) return false;
    return _translucentRecords[_translucentCursor].material.sceneInputs
        .contains(RenderInput.filteredSceneColor);
  }

  /// Number of pending translucent draws that read opaque scene color.
  int get pendingSceneColorReaderCount {
    _prepareTranslucent();
    var count = 0;
    for (var i = _translucentCursor; i < _translucentRecords.length; i++) {
      if (_readsSceneColor(_translucentRecords[i].material)) count++;
    }
    return count;
  }

  /// Whether the next overlap-safe scene-color batch needs filtered color.
  bool get nextSceneColorBatchReadsFilteredSceneColor {
    _prepareTranslucent();
    final end = _nextSceneColorBatchEnd();
    for (var i = _translucentCursor; i < end; i++) {
      if (_translucentRecords[i].material.sceneInputs.contains(
        RenderInput.filteredSceneColor,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Whether any pending translucent draw needs filtered scene color.
  bool get pendingTranslucentReadsFilteredSceneColor {
    _prepareTranslucent();
    for (var i = _translucentCursor; i < _translucentRecords.length; i++) {
      if (_translucentRecords[i].material.sceneInputs.contains(
        RenderInput.filteredSceneColor,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Emits one translucent batch in global back-to-front order.
  ///
  /// A batch ends immediately before the next material that reads scene
  /// color. Batching preserves global back-to-front order while letting the
  /// scene pass replace the render target between batches when needed.
  void flushNextTranslucentBatch({gpu.RenderPass? translucentPass}) {
    _prepareTranslucent();
    var end = _translucentCursor + 1;
    while (end < _translucentRecords.length &&
        !_readsSceneColor(_translucentRecords[end].material)) {
      end++;
    }
    _flushTranslucentThrough(end, translucentPass: translucentPass);
  }

  /// Emits one scene-color batch, grouping readers that cannot overlap.
  void flushNextSceneColorBatch({gpu.RenderPass? translucentPass}) {
    _flushTranslucentThrough(
      _nextSceneColorBatchEnd(),
      translucentPass: translucentPass,
    );
  }

  /// Encodes a blended [record]. A double-sided mesh that culls no face draws
  /// its back faces and then its front faces, so its near side blends over its
  /// far side.
  // Draws [record], with [pipeline] in place of its own when given.
  void _encodeBlended(
    _TranslucentRecord record, {
    gpu.RenderPipeline? pipeline,
  }) {
    if (!record.material.doubleSided ||
        record.material.renderCullMode != gpu.CullMode.none) {
      _encodeBlendedFaces(record, pipeline);
      return;
    }
    try {
      _faceCull = gpu.CullMode.frontFace;
      _encodeBlendedFaces(record, pipeline);
      _faceCull = gpu.CullMode.backFace;
      _encodeBlendedFaces(record, pipeline);
    } finally {
      _faceCull = null;
    }
  }

  void _encodeBlendedFaces(
    _TranslucentRecord record,
    gpu.RenderPipeline? pipeline,
  ) {
    final instances = record.item.instanceTransforms;
    if (instances != null) {
      _encodeInstanced(
        pipeline ?? record.pipeline,
        record.worldTransform,
        record.geometry,
        record.material,
        instances,
        record.item.instanceColors!,
        record.windingFlipped,
        record.fade,
        instanceWindingFlipped: record.item.instanceWindingFlipped,
        instanceIndices: record.item.visibleInstanceIndices,
        sortBackToFrontFrom: record.item.sortTransparentInstances
            ? _cameraPosition
            : null,
        packedWorldData: record.windingFlipped == record.item.windingFlipped
            ? record.item.instanceWorldData
            : null,
        packedWorldWindingFlipped:
            record.windingFlipped == record.item.windingFlipped
            ? record.item.instanceWorldWindingFlipped
            : null,
        attributeData: record.item.instanceAttributeData,
        attributeFloats: record.item.instanceAttributeFloats,
        item: record.item,
      );
    } else {
      _encode(
        pipeline ?? record.pipeline,
        record.worldTransform,
        record.geometry,
        record.material,
        record.windingFlipped,
        record.fade,
        item: record.item,
      );
    }
  }

  // Prepares [record]'s material and geometry for its draw.
  void _prepareBlended(_TranslucentRecord record, bool froxelLighting) {
    record.material.lightListOffset = froxelLighting
        ? 0
        : record.lightListOffset;
    record.material.lightListCount = froxelLighting ? 0 : record.lightListCount;
    record.material.lightChannelMask = record.item.lightChannelMask;
    record.material.drawReceivesShadows = record.item.receivesShadows;
    record.material.setModelScaleFromTransform(record.item.worldTransform);
    record.item.applyJointsTexture(record.geometry);
    record.item.applyMorphWeights(record.geometry);
  }

  /// Whether any recorded draw is order independent (see
  /// `MaterialBlending.orderIndependent`).
  bool get hasOrderIndependent => _orderIndependentRecords.isNotEmpty;

  /// Draws every order-independent surface into [pass] with [blend], in no
  /// particular order and without writing depth. The layer takes two such
  /// draws, and the one with [last] set forgets the records.
  void flushOrderIndependent(
    gpu.RenderPass pass,
    MaterialBlendState blend, {
    required bool last,
  }) {
    if (_orderIndependentRecords.isEmpty) return;
    _phase = DrawPhase.translucent;
    _renderPass = pass;
    invalidateBoundState();
    _renderPass.setDepthWriteEnable(false);
    _renderPass.setColorBlendEnable(true);
    applyMaterialBlendState(_renderPass, blend);
    final froxelLighting = _lighting.froxels != null;
    for (final record in _orderIndependentRecords) {
      _renderPass.setDepthCompareOperation(
        _raster.compare(record.material.depthCompare),
      );
      _prepareBlended(record, froxelLighting);
      _encodeBlended(record);
    }
    if (!last) return;
    for (final record in _orderIndependentRecords) {
      if (_translucentRecordPool.length == _recordPoolLimit) break;
      record.release();
      _translucentRecordPool.add(record);
    }
    _orderIndependentRecords.clear();
  }

  void _flushTranslucentThrough(int end, {gpu.RenderPass? translucentPass}) {
    _prepareTranslucent();
    if (_translucentCursor >= _translucentRecords.length) return;
    _phase = DrawPhase.translucent;

    if (translucentPass != null) {
      _renderPass = translucentPass;
      invalidateBoundState();
    }
    _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
    final encodeWatch = profileRendering ? (Stopwatch()..start()) : null;
    _renderPass.setDepthWriteEnable(false);
    _renderPass.setColorBlendEnable(true);
    // The pass has no blend equation bound yet.
    var blendStale = true;
    MaterialBlendState? activeBlend;
    var activeEmulateMinMax = false;
    var activeNoSnapshotPreserve = false;
    final hasOpaqueSnapshot = _lighting.opaqueSceneColor != null;
    final froxelLighting = _lighting.froxels != null;
    while (_translucentCursor < end) {
      final record = _translucentRecords[_translucentCursor++];
      // A canvas drawn in between leaves its own blend bound.
      if (_drawInterleavedBehind(record.depth)) blendStale = true;
      final desiredBlend = record.material.resolvedBlendState;
      final emulatesMinMax = record.material.emulatesMinMaxInShader;
      final useEmulation = emulatesMinMax && hasOpaqueSnapshot;
      final preserveNoSnapshot = emulatesMinMax && !hasOpaqueSnapshot;
      if (blendStale ||
          desiredBlend != activeBlend ||
          useEmulation != activeEmulateMinMax ||
          preserveNoSnapshot != activeNoSnapshotPreserve) {
        applyMaterialBlendState(
          _renderPass,
          desiredBlend ?? MaterialBlendState.premultiplied,
          emulateMinMaxInShader: useEmulation,
          noSnapshotDestinationPreserving: preserveNoSnapshot,
        );
        blendStale = false;
        activeBlend = desiredBlend;
        activeEmulateMinMax = useEmulation;
        activeNoSnapshotPreserve = preserveNoSnapshot;
      }
      _renderPass.setDepthWriteEnable(record.material.translucentDepthWrite);
      // Set per record, like the depth write above, so a projection volume
      // drawn with `always` cannot leak that test into the next draw.
      _renderPass.setDepthCompareOperation(
        _raster.compare(record.material.depthCompare),
      );
      _prepareBlended(record, froxelLighting);
      // The clip planes' pre-draw is the depth pre-pass's draw too.
      final depthDraw =
          (clipInUse ? record.coveragePipeline : null) ??
          _depthPrepassPipeline(record.material, record.geometry);
      if (depthDraw == null) {
        _encodeBlended(record);
        continue;
      }
      // The mesh's nearest kept layer goes to depth first, marked in stencil
      // and leaving color alone, and the color draw then shades that layer
      // only. The clip planes cut a blended draw this way, since its lit
      // shader has no discard.
      _coveragePass = true;
      applyMaterialBlendState(_renderPass, MaterialBlendState.keepDestination);
      _renderPass.setStencilReference(1);
      _renderPass.setStencilConfig(_markCoverage);
      _renderPass.setDepthWriteEnable(true);
      _encodeBlended(record, pipeline: depthDraw);
      _coveragePass = false;
      invalidateBoundState();
      _renderPass.setStencilConfig(_testCoverage);
      _renderPass.setDepthCompareOperation(gpu.CompareFunction.equal);
      _renderPass.setDepthWriteEnable(false);
      applyMaterialBlendState(
        _renderPass,
        desiredBlend ?? MaterialBlendState.premultiplied,
        emulateMinMaxInShader: useEmulation,
        noSnapshotDestinationPreserving: preserveNoSnapshot,
      );
      _encodeBlended(record);
      _renderPass.setStencilConfig(_noStencil);
    }
    encodeWatch?.stop();
    _translucentEncodeMicros += encodeWatch?.elapsedMicroseconds ?? 0;

    if (_translucentCursor == _translucentRecords.length) {
      if (profileRendering) {
        _recordProfile(
          _opaqueSortMicros + _translucentSortMicros,
          _opaqueEncodeMicros + _translucentEncodeMicros,
          _encodedDraws,
          _encodedInstances,
        );
      }
      for (final record in _translucentRecords) {
        if (_translucentRecordPool.length == _recordPoolLimit) break;
        record.release();
        _translucentRecordPool.add(record);
      }
      _translucentRecords.clear();
      _translucentCursor = 0;
      _translucentPrepared = false;
      _translucentSortMicros = 0;
      _translucentEncodeMicros = 0;
    }
  }

  // Draws placed among the translucent (or display-referred) records by
  // depth, farthest first, and the next one to draw.
  List<double> _interleavedDepths = const [];
  bool Function(gpu.RenderPass pass, int index)? _interleavedDraw;
  int _interleavedCursor = 0;

  /// Places extra draws among the next translucent or display-referred
  /// records by depth: [depths] (along the view, as records sort by),
  /// farthest first, and [draw] encoding one into the pass, returning
  /// whether it drew. Each draws right before the first record nearer than
  /// it, and [flushInterleaved] draws the rest.
  void interleave(
    List<double> depths,
    bool Function(gpu.RenderPass pass, int index) draw,
  ) {
    _interleavedDepths = depths;
    _interleavedDraw = draw;
    _interleavedCursor = 0;
  }

  /// Draws the interleaved draws not drawn yet into [pass] and ends the
  /// interleaving.
  void flushInterleaved(gpu.RenderPass pass) {
    final draw = _interleavedDraw;
    if (draw != null) {
      var drew = false;
      while (_interleavedCursor < _interleavedDepths.length) {
        drew = draw(pass, _interleavedCursor++) || drew;
      }
      if (drew) invalidateBoundState();
    }
    _interleavedDepths = const [];
    _interleavedDraw = null;
    _interleavedCursor = 0;
  }

  // Draws the interleaved draws at or behind [depth] into the current pass,
  // restoring the blended state the records expect. Returns whether any
  // drew.
  bool _drawInterleavedBehind(double depth) {
    final draw = _interleavedDraw;
    if (draw == null) return false;
    var drew = false;
    while (_interleavedCursor < _interleavedDepths.length &&
        _interleavedDepths[_interleavedCursor] >= depth) {
      drew = draw(_renderPass, _interleavedCursor++) || drew;
    }
    if (!drew) return false;
    invalidateBoundState();
    _renderPass.setDepthWriteEnable(false);
    _renderPass.setColorBlendEnable(true);
    return true;
  }

  /// Forgets what this encoder last bound, so its next draw rebinds
  /// everything. Call after drawing into its pass with anything else, which
  /// replaces those bindings.
  void invalidateBoundState() {
    _boundPipeline = null;
    _boundMaterial = null;
    _boundMaterialVertex = null;
    _boundFrameInfoShader = null;
    _boundFrameInfoDepthBias = double.nan;
    _boundFrameInfoDepthKey = -1;
    _boundMaterialFade = double.nan;
    _boundMaterialLightOffset = -1;
    _boundMaterialLightCount = -1;
    _boundMaterialLightChannelMask = -1;
    _boundMaterialReceivesShadows = null;
    _boundMaterialModelScaleX = double.nan;
    _boundMaterialModelScaleY = double.nan;
    _boundMaterialModelScaleZ = double.nan;
    _boundWindingOrder = null;
    _boundPrimitiveType = null;
    EngineLightingUniforms.invalidateBindMemo();
  }

  /// Emits only the translucent phase (see [flush]).
  void flushTranslucent({gpu.RenderPass? translucentPass}) {
    var pass = translucentPass;
    while (hasPendingTranslucent) {
      flushNextTranslucentBatch(translucentPass: pass);
      pass = null;
    }
  }

  /// Whether any recorded draw is display-referred (see
  /// [Material.displayReferred]).
  bool get hasDisplayReferred => _displayReferredRecords.isNotEmpty;

  /// Emits the display-referred layer into [pass], back to front with
  /// premultiplied source-over blending.
  ///
  /// The pass writes display-encoded color into its own target and shares the
  /// scene's depth attachment, so these surfaces are occluded by opaque
  /// geometry but never write depth and never order against translucency.
  void flushDisplayReferred(gpu.RenderPass pass) {
    if (_displayReferredRecords.isEmpty) return;
    _phase = DrawPhase.translucent;
    _drawTransformOverride = _displayReferredCameraTransform;
    _displayReferredRecords.sort(_backToFront);

    _renderPass = pass;
    invalidateBoundState();

    _renderPass.setDepthWriteEnable(false);
    _renderPass.setColorBlendEnable(true);
    // The pass has no blend equation bound yet.
    var blendStale = true;
    MaterialBlendState? activeBlend;
    var activeEmulateMinMax = false;
    var activeNoSnapshotPreserve = false;
    final hasOpaqueSnapshot = _lighting.opaqueSceneColor != null;
    final froxelLighting = _lighting.froxels != null;
    for (final record in _displayReferredRecords) {
      // A canvas drawn in between leaves its own blend bound.
      if (_drawInterleavedBehind(record.depth)) blendStale = true;
      final desiredBlend = record.material.resolvedBlendState;
      final emulatesMinMax = record.material.emulatesMinMaxInShader;
      final useEmulation = emulatesMinMax && hasOpaqueSnapshot;
      final preserveNoSnapshot = emulatesMinMax && !hasOpaqueSnapshot;
      if (blendStale ||
          desiredBlend != activeBlend ||
          useEmulation != activeEmulateMinMax ||
          preserveNoSnapshot != activeNoSnapshotPreserve) {
        applyMaterialBlendState(
          _renderPass,
          desiredBlend ?? MaterialBlendState.premultiplied,
          emulateMinMaxInShader: useEmulation,
          noSnapshotDestinationPreserving: preserveNoSnapshot,
        );
        blendStale = false;
        activeBlend = desiredBlend;
        activeEmulateMinMax = useEmulation;
        activeNoSnapshotPreserve = preserveNoSnapshot;
      }
      _renderPass.setDepthCompareOperation(
        _raster.compare(record.material.depthCompare),
      );
      record.material.lightListOffset = froxelLighting
          ? 0
          : record.lightListOffset;
      record.material.lightListCount = froxelLighting
          ? 0
          : record.lightListCount;
      record.material.lightChannelMask = record.item.lightChannelMask;
      record.material.drawReceivesShadows = record.item.receivesShadows;
      record.material.setModelScaleFromTransform(record.item.worldTransform);
      record.item.applyJointsTexture(record.geometry);
      record.item.applyMorphWeights(record.geometry);
      _encodeBlended(record);
    }

    _drawTransformOverride = null;
    for (final record in _displayReferredRecords) {
      if (_translucentRecordPool.length == _recordPoolLimit) break;
      record.release();
      _translucentRecordPool.add(record);
    }
    _displayReferredRecords.clear();
  }

  static bool _readsSceneColor(Material material) {
    final inputs = material.sceneInputs;
    return inputs.contains(RenderInput.opaqueSceneColor) ||
        inputs.contains(RenderInput.filteredSceneColor);
  }
}
