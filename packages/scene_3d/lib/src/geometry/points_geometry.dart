import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/geometry/vertex_layout.dart';
import 'package:scene_3d/src/points/point_cloud.dart';
import 'package:scene_3d/src/points/point_lod.dart';
import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/render/view_sizing.dart';
import 'package:scene_3d/src/scene_encoder.dart';

/// Whether a bind draws the points the last view drew instead of choosing
/// them for its own camera. Set around a pick's id images.
@internal
bool pointsRepeatLastViewSelection = false;

/// What a point's size is measured in.
/// {@category Point clouds}
enum PointSizeUnit {
  /// Logical pixels, the same at every distance and on every display.
  pixels,

  /// World units, so a point shrinks with distance like any object.
  world,
}

/// What one frame drew of a point cloud, for tuning its budget.
/// {@category Point clouds}
class PointDrawStats {
  /// Points drawn by the last color pass.
  int drawnPoints = 0;

  /// Chunks drawn by the last color pass.
  int drawnChunks = 0;

  /// Chunks whose points have reached the GPU.
  int uploadedChunks = 0;
}

/// Draws a [PointCloud] as instanced quads, one per point.
///
/// The vertex shader expands a quad around each point by a size in pixels or
/// world units, so points have a real size on every backend. Each chunk of
/// the cloud is one draw. Chunks outside the view are skipped, and the rest
/// share [pointBudget] by the screen area they cover.
///
/// Pair with a `PointsMaterial` and attach through a `PointsComponent`.
/// {@category Geometry}
class PointsGeometry extends Geometry {
  /// Creates geometry for [cloud].
  PointsGeometry(this.cloud)
    : _selection = PointChunkSelection(cloud.chunks.length),
      _chunkBuffers = List<gpu.DeviceBuffer?>.filled(
        cloud.chunks.length,
        null,
      ) {
    setVertexShaderName('PointsVertex');
    final bounds = cloud.bounds;
    if (bounds != null) {
      final center = (bounds.min + bounds.max) * 0.5;
      final radius = (bounds.max - bounds.min).length * 0.5;
      setLocalBounds(bounds, vm.Sphere.centerRadius(center, radius));
    }
  }

  /// The points this geometry draws.
  final PointCloud cloud;

  /// The size of each point, in [sizeUnit].
  double size = 2.0;

  /// What [size] is measured in.
  PointSizeUnit sizeUnit = PointSizeUnit.pixels;

  /// The smallest a point sized in world units draws, in logical pixels, so
  /// a distant cloud does not dissolve.
  double minPixelSize = 1.0;

  /// The largest a point sized in world units draws, in logical pixels.
  double maxPixelSize = 256.0;

  /// Linear RGBA multiplied into every point's color.
  vm.Vector4 color = vm.Vector4(1.0, 1.0, 1.0, 1.0);

  /// The most points one view draws, 0 for no limit. Only an organized
  /// cloud can be held to it.
  int pointBudget = 2000000;

  /// Whether a chunk draws no more points than cover the screen area it
  /// takes, so a distant part of the cloud thins out.
  bool adaptiveDensity = true;

  /// How many layers of points [adaptiveDensity] keeps over a chunk's
  /// screen area. Higher values leave fewer gaps and draw more points.
  double density = 3.0;

  /// The bytes of point data uploaded per frame while the cloud loads. The
  /// rest follows on later frames, nearest chunks first.
  int uploadBytesPerFrame = 16 * 1024 * 1024;

  /// What the last color pass drew.
  final PointDrawStats stats = PointDrawStats();

  final PointChunkSelection _selection;

  // What the last view drew of each chunk, which a pick repeats.
  late final Int32List _viewCounts = Int32List(cloud.chunks.length);
  late final Float32List _viewScales = Float32List(cloud.chunks.length);
  final List<gpu.DeviceBuffer?> _chunkBuffers;
  int _uploadedChunks = 0;
  int _uploadMarker = 0;
  int _uploadFrame = -1;
  int _uploadedThisFrame = 0;

  // The draws the last bind prepared, a chunk index, an instance count and
  // the FrameInfo block for each.
  final List<int> _drawChunks = <int>[];
  final List<int> _drawCounts = <int>[];
  final List<gpu.BufferView> _drawFrameInfo = <gpu.BufferView>[];

  gpu.BufferView? _quadVertices;
  gpu.BufferView? _quadIndices;

  static const int _kQuadIndexCount = 6;
  static const int _kPointStrideBytes = kPointFloats * 4;

  /// Whether every chunk has reached the GPU.
  bool get isFullyUploaded => _uploadedChunks == cloud.chunks.length;

  @override
  bool get emitsStandardVaryings => false;

  @override
  VertexLayoutDescriptor? get defaultVertexLayout => _kPointsLayout;

  // The points arrive through the slot-1 instance buffer; the model
  // transform rides the FrameInfo uniform.
  @override
  bool get bindsModelTransformInstance => false;

  // A screen-facing sprite has no meaningful winding.
  @override
  bool get isDoubleSided => true;

  @override
  vm.Vector3? elementPosition(int index) =>
      index < 0 || index >= cloud.count ? null : cloud.positionAt(index);

  // The quad expansion runs in the engine's own vertex shader, so a custom
  // material's vertex shader does not apply to this geometry.
  @override
  String? get materialVertexVariant => null;

  void _ensureQuad() {
    if (_quadVertices != null) return;
    final shared = _sharedQuad();
    _quadVertices = shared.vertices;
    _quadIndices = shared.indices;
    setVertices(_quadVertices!, 4);
    setIndices(_quadIndices!, gpu.IndexType.int16);
  }

  static ({gpu.BufferView vertices, gpu.BufferView indices})? _quad;

  // The unit quad, corners in [-1, 1], shared by every point cloud.
  static ({gpu.BufferView vertices, gpu.BufferView indices}) _sharedQuad() {
    final cached = _quad;
    if (cached != null) return cached;
    final verts = Float32List.fromList(<double>[-1, -1, 1, -1, -1, 1, 1, 1]);
    final indices = Uint16List.fromList(<int>[0, 1, 2, 2, 1, 3]);
    return _quad = (
      vertices: gpu.BufferView(
        gpu.gpuContext.createDeviceBufferWithCopy(ByteData.sublistView(verts)),
        offsetInBytes: 0,
        lengthInBytes: verts.lengthInBytes,
      ),
      indices: gpu.BufferView(
        gpu.gpuContext.createDeviceBufferWithCopy(
          ByteData.sublistView(indices),
        ),
        offsetInBytes: 0,
        lengthInBytes: indices.lengthInBytes,
      ),
    );
  }

  late final int _largestChunk = cloud.chunks.fold(
    0,
    (largest, chunk) => math.max(largest, chunk.count),
  );

  static gpu.DeviceBuffer? _indices;
  static int _indexCount = 0;

  // The numbers 0, 1, 2 and on as floats, each point's index within its
  // chunk, shared by every cloud. A vertex attribute, since the instance
  // index built in to the shading language reads differently per backend.
  static gpu.DeviceBuffer _sharedIndices(int count) {
    final cached = _indices;
    if (cached != null && _indexCount >= count) return cached;
    final size = math.max(count, kDefaultPointChunkSize);
    final values = Float32List(size);
    for (var i = 0; i < size; i++) {
      values[i] = i.toDouble();
    }
    _indexCount = size;
    return _indices = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(values),
    );
  }

  // Uploads [chunk] if this frame's allowance has room. The first chunk of a
  // frame always goes, so a cloud of oversized chunks still loads.
  bool _ensureChunk(int index) {
    if (_chunkBuffers[index] != null) return true;
    final chunk = cloud.chunks[index];
    final bytes = chunk.count * _kPointStrideBytes;
    final frame = rendererSubmissions.endedFrames;
    if (frame != _uploadFrame) {
      _uploadFrame = frame;
      _uploadedThisFrame = 0;
    }
    if (_uploadedThisFrame > 0 &&
        _uploadedThisFrame + bytes > uploadBytesPerFrame) {
      return false;
    }
    _chunkBuffers[index] = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        cloud.packed,
        chunk.start * kPointFloats,
        (chunk.start + chunk.count) * kPointFloats,
      ),
    );
    _uploadedThisFrame += bytes;
    _uploadedChunks++;
    _uploadMarker = markUpload();
    stats.uploadedChunks = _uploadedChunks;
    return true;
  }

  /// Uploads every remaining chunk now, for a one-shot render or capture
  /// that cannot wait for the cloud to load over several frames.
  void uploadAll() {
    final saved = uploadBytesPerFrame;
    uploadBytesPerFrame = 1 << 62;
    for (var i = 0; i < cloud.chunks.length; i++) {
      _ensureChunk(i);
    }
    uploadBytesPerFrame = saved;
  }

  /// The size of one of this geometry's sprites at [worldPosition] under
  /// [cameraTransform], in the pixels [viewportHeight] is measured in, for a
  /// query that needs a point's footprint.
  @internal
  double pixelSizeAt(
    vm.Matrix4 cameraTransform,
    vm.Matrix4 modelTransform,
    vm.Vector3 worldPosition,
    double viewportHeight,
  ) {
    if (sizeUnit == PointSizeUnit.pixels) return size;
    final s = cameraTransform.storage;
    final w =
        s[3] * worldPosition.x +
        s[7] * worldPosition.y +
        s[11] * worldPosition.z +
        s[15];
    final projectionScale = math.sqrt(s[1] * s[1] + s[5] * s[5] + s[9] * s[9]);
    final pixels =
        size *
        _nodeScale(modelTransform) *
        projectionScale *
        0.5 *
        viewportHeight /
        math.max(w.abs(), 1e-6);
    return pixels.clamp(minPixelSize, math.max(minPixelSize, maxPixelSize));
  }

  // The factor the node's transform applies to a world size, its largest
  // axis scale.
  static double _nodeScale(vm.Matrix4 model) {
    final s = model.storage;
    return math.sqrt(
      math.max(
        s[0] * s[0] + s[1] * s[1] + s[2] * s[2],
        math.max(
          s[4] * s[4] + s[5] * s[5] + s[6] * s[6],
          s[8] * s[8] + s[9] * s[9] + s[10] * s[10],
        ),
      ),
    );
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    // Points use the engine's points vertex shader; custom material vertex
    // variants do not apply, so this override is accepted and ignored.
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    _drawChunks.clear();
    _drawCounts.clear();
    _drawFrameInfo.clear();
    if (cloud.count == 0) return;
    _ensureQuad();

    // Sizes are logical pixels, so the shader and the chunk selection
    // measure them against the view's logical size.
    final viewport = currentSceneEncoderViewport / currentViewSizingPixelRatio;
    final world = sizeUnit == PointSizeUnit.world;
    // A pick looks through a few pixels of the view, where a chunk's share
    // of the screen says nothing about how much of it the view drew. It
    // culls against its own window and draws what the view last drew.
    final repeatView = pointsRepeatLastViewSelection;
    selectPointChunks(
      cloud,
      _selection,
      viewProjection: cameraTransform,
      model: modelTransform,
      viewportWidth: viewport.width,
      viewportHeight: viewport.height,
      pixelSize: world ? null : size,
      worldSize: size,
      minPixelSize: minPixelSize,
      maxPixelSize: maxPixelSize,
      budget: repeatView ? 0 : pointBudget,
      adaptiveDensity: !repeatView && adaptiveDensity,
      density: density,
    );
    final viewCounts = _viewCounts;
    final viewScales = _viewScales;
    if (repeatView) {
      for (var c = 0; c < viewCounts.length; c++) {
        if (_selection.counts[c] == 0) continue;
        _selection.counts[c] = viewCounts[c];
        _selection.sizeScales[c] = viewScales[c];
      }
    } else {
      viewCounts.setAll(0, _selection.counts);
      viewScales.setAll(0, _selection.sizeScales);
    }

    // Slot 0 is the quad; each chunk binds its own slot 1 in draw().
    bindGeometryBuffers(pass);

    // The camera's up axis in world space, the view-projection's y row over
    // its linear part.
    final s = cameraTransform.storage;
    final upLength = math.sqrt(s[1] * s[1] + s[5] * s[5] + s[9] * s[9]);
    final upScale = upLength > 0 ? 1.0 / upLength : 0.0;

    final frameInfo = _frameInfoScratch..fillRange(0, _kFrameInfoFloats, 0.0);
    frameInfo.setRange(0, 16, s);
    frameInfo.setRange(16, 32, modelTransform.storage);
    frameInfo[32] = cameraPosition.x;
    frameInfo[33] = cameraPosition.y;
    frameInfo[34] = cameraPosition.z;
    frameInfo[35] = cloud.colorSpace == PointColorSpace.linear ? 1.0 : 0.0;
    frameInfo[36] = s[1] * upScale;
    frameInfo[37] = s[5] * upScale;
    frameInfo[38] = s[9] * upScale;
    frameInfo[39] = cloud.hasColors ? 1.0 : 0.0;
    frameInfo[41] = world ? 1.0 : 0.0;
    frameInfo[42] = minPixelSize;
    frameInfo[43] = math.max(minPixelSize, maxPixelSize);
    frameInfo[44] = viewport.width;
    frameInfo[45] = viewport.height;
    frameInfo[46] = _nodeScale(modelTransform);
    frameInfo[48] = color.x;
    frameInfo[49] = color.y;
    frameInfo[50] = color.z;
    frameInfo[51] = color.w;
    frameInfo[52] = currentDrawDepthOffset[0];
    frameInfo[53] = currentDrawDepthOffset[1];

    final counts = _selection.counts;
    final scales = _selection.sizeScales;
    final chunks = cloud.chunks;
    var pending = false;
    var drawn = 0;
    for (var c = 0; c < chunks.length; c++) {
      final n = counts[c];
      if (n == 0) continue;
      if (!_ensureChunk(c)) {
        pending = true;
        continue;
      }
      frameInfo[40] = size * scales[c];
      // TODO(points-pick): an id image holds 24 bits of index, so a cloud
      // past 16.7 million points picks the wrong point above that. Give each
      // chunk a pick slot of its own and write the index within the chunk.
      frameInfo[56] = chunks[c].start.toDouble();
      _drawChunks.add(c);
      _drawCounts.add(n);
      _drawFrameInfo.add(transientsBuffer.emplace(scratchBytesOf(frameInfo)));
      drawn += n;
    }
    if (!repeatView) {
      stats
        ..drawnPoints = drawn
        ..drawnChunks = _drawChunks.length;
    }
    // Chunks left for a later frame repaint the scene once this frame's
    // uploads land.
    if (pending) uploadHasLanded(_uploadMarker);
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    if (_drawChunks.isEmpty) return;
    final slot = vertexShader.cachedUniformSlot('FrameInfo');
    final chunks = cloud.chunks;
    final index = _sharedIndices(_largestChunk);
    for (var i = 0; i < _drawChunks.length; i++) {
      final c = _drawChunks[i];
      pass.bindVertexBuffer(
        gpu.BufferView(
          _chunkBuffers[c]!,
          offsetInBytes: 0,
          lengthInBytes: chunks[c].count * _kPointStrideBytes,
        ),
        slot: 1,
      );
      pass.bindVertexBuffer(
        gpu.BufferView(
          index,
          offsetInBytes: 0,
          lengthInBytes: chunks[c].count * 4,
        ),
        slot: 2,
      );
      pass.bindUniform(slot, _drawFrameInfo[i]);
      drawIndexedCompat(pass, _kQuadIndexCount, instanceCount: _drawCounts[i]);
    }
  }
}

/// The points pipeline layout, slot 0 the per-vertex unit quad, slot 1 the
/// per-instance point and slot 2 its index within the draw.
final VertexLayoutDescriptor _kPointsLayout = VertexLayoutDescriptor(
  buffers: const [
    VertexBufferDescriptor(
      strideInBytes: 8,
      attributes: [
        VertexAttributeDescriptor(
          name: 'corner',
          format: gpu.VertexFormat.float32x2,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: 16,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'point_position',
          format: gpu.VertexFormat.float32x3,
        ),
        VertexAttributeDescriptor(
          name: 'point_color',
          format: gpu.VertexFormat.float32,
          offsetInBytes: 12,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: 4,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'point_index',
          format: gpu.VertexFormat.float32,
        ),
      ],
    ),
  ],
);

const int _kFrameInfoFloats = 60;

// Shared by every draw; emplace copies it out.
final Float32List _frameInfoScratch = Float32List(_kFrameInfoFloats);
