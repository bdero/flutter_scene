import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_world_3d/src/render/depth_raster.dart';
import 'package:scene_world_3d/src/geometry/geometry.dart';
import 'package:scene_world_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/render_pass_compat.dart';
import 'package:scene_world_3d/src/shaders.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';

/// Axes scaled below this fraction of the largest count as flattened and do
/// not size billboards.
const double _kFlatAxisFraction = 0.01;

/// The factor a node's [transform] applies to billboard sizes: its smallest
/// basis-vector length, ignoring flattened axes.
@visibleForTesting
double billboardSizeScale(vm.Matrix4 transform) {
  final s = transform.storage;
  final x = math.sqrt(s[0] * s[0] + s[1] * s[1] + s[2] * s[2]);
  final y = math.sqrt(s[4] * s[4] + s[5] * s[5] + s[6] * s[6]);
  final z = math.sqrt(s[8] * s[8] + s[9] * s[9] + s[10] * s[10]);
  final floor = math.max(x, math.max(y, z)) * _kFlatAxisFraction;
  var scale = double.infinity;
  if (x >= floor && x < scale) scale = x;
  if (y >= floor && y < scale) scale = y;
  if (z >= floor && z < scale) scale = z;
  return scale;
}

/// The local bounds of the first [count] instances in [data] for a node
/// whose basis vectors have lengths [axisScales] and which draws sizes times
/// [sizeScale], or null when there are none. Each center is padded by the
/// instance's half-diagonal in world units, divided per axis by that axis's
/// scale so the node's transform maps the pad back to its world extent.
@visibleForTesting
vm.Aabb3? billboardLocalBounds(
  Float32List data,
  int count,
  vm.Vector3 axisScales,
  double sizeScale,
) {
  if (count == 0) return null;
  final padX = sizeScale / math.max(axisScales.x, 1e-6);
  final padY = sizeScale / math.max(axisScales.y, 1e-6);
  final padZ = sizeScale / math.max(axisScales.z, 1e-6);
  var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
  var maxX = double.negativeInfinity,
      maxY = double.negativeInfinity,
      maxZ = double.negativeInfinity;
  for (var i = 0; i < count; i++) {
    final o = i * BillboardGeometry.floatsPerInstance;
    // The half-diagonal keeps a rotated quad inside the box.
    final r = 0.5 * (data[o + 3].abs() + data[o + 4].abs());
    final rx = r * padX, ry = r * padY, rz = r * padZ;
    final x = data[o], y = data[o + 1], z = data[o + 2];
    if (x - rx < minX) minX = x - rx;
    if (y - ry < minY) minY = y - ry;
    if (z - rz < minZ) minZ = z - rz;
    if (x + rx > maxX) maxX = x + rx;
    if (y + ry > maxY) maxY = y + ry;
    if (z + rz > maxZ) maxZ = z + rz;
  }
  return vm.Aabb3.minMax(
    vm.Vector3(minX, minY, minZ),
    vm.Vector3(maxX, maxY, maxZ),
  );
}

/// How a billboard quad orients itself toward the camera.
/// {@category Geometry}
enum BillboardFacing {
  /// Per-particle camera-position facing: every quad's normal points at the
  /// eye. Stable as the camera rotates and the best default.
  spherical,

  /// The quad's up axis is locked to [BillboardGeometry.worldUp] (upright
  /// flames, grass, ground cards) and it yaws to face the camera.
  axisLocked,

  /// The quad's up axis follows its per-instance velocity and its long edge
  /// stretches with speed (sparks, rain, speed lines). In-plane rotation is
  /// ignored in this mode.
  velocityStretched,
}

/// A batch of camera-facing quads ("billboards"), expanded from per-instance
/// data in the vertex shader and drawn in a single instanced call.
///
/// Each instance carries a center, a size, an in-plane rotation, a linear
/// RGBA color, a flipbook frame, and a velocity (used only by
/// [BillboardFacing.velocityStretched]). Centers are in the geometry's local
/// space and the owning node's transform places and orients the whole batch.
/// Sizes scale with the node too, unless [scaleSizesWithNode] is off. Under a
/// non-uniform scale they take the smallest axis scale, ignoring flattened
/// axes, so quads stay square to the camera, stretching a node to widen a
/// spawn area does not enlarge its sprites, and flattening one into a disc
/// does not shrink them. A batch sizes to one node, so give each node its
/// own. Pair it with a `SpriteMaterial` (or any material whose fragment
/// shader reads `v_uv` and `v_color`).
///
/// Write instance data into [instanceData] (a flat [Float32List] of
/// [floatsPerInstance] floats each) and call [commit] with the live count.
/// The batch is the backing primitive for sprites, impostors, and the
/// particle sprite renderer.
/// {@category Geometry}
class BillboardGeometry extends Geometry {
  @override
  bool get emitsStandardVaryings => false;

  /// Creates a billboard batch sized for up to [capacity] instances.
  BillboardGeometry({this.capacity = 256})
    : assert(capacity > 0),
      _instanceData = Float32List(capacity * floatsPerInstance) {
    setVertexShader(baseShaderLibrary['BillboardVertex']!);
    final quad = _sharedQuad();
    setVertices(quad.vertices, _kQuadVertexCount);
    setIndices(quad.indices, gpu.IndexType.int16);
  }

  /// The number of floats per instance in [instanceData]: center (3), size
  /// (2), rotation (1), color (4), flipbook frame (1), velocity (3).
  static const int floatsPerInstance = 14;

  static const int _kQuadVertexCount = 4;
  static const int _kInstanceStrideBytes = floatsPerInstance * 4;

  /// The maximum number of instances this batch can draw.
  final int capacity;

  final Float32List _instanceData;
  int _instanceCount = 0;

  /// How the quads orient toward the camera.
  BillboardFacing facing = BillboardFacing.spherical;

  /// The world up axis used to build the billboard basis (and the locked axis
  /// for [BillboardFacing.axisLocked]). Defaults to +Y.
  vm.Vector3 worldUp = vm.Vector3(0, 1, 0);

  /// Flipbook atlas columns and rows. `1 x 1` (the default) samples the whole
  /// texture; larger grids select the cell for each instance's frame.
  int flipbookColumns = 1;
  int flipbookRows = 1;

  /// When true, fractional frame values crossfade between the two adjacent
  /// flipbook cells (wrapping at the end of the grid) instead of snapping to
  /// the nearest cell, so low-rate flipbooks still animate smoothly.
  bool flipbookBlend = false;

  /// Whether instance sizes scale with the owning node (the default). When
  /// false, sizes are in world units whatever the node's scale.
  bool get scaleSizesWithNode => _scaleSizesWithNode;
  bool _scaleSizesWithNode = true;
  set scaleSizesWithNode(bool value) {
    if (value == _scaleSizesWithNode) return;
    _scaleSizesWithNode = value;
    _recomputeBounds(_instanceCount);
  }

  // The owning node's basis-vector lengths and size scale, which the bounds
  // padding depends on. Updated before culling by [coverWorldTransform].
  final vm.Vector3 _nodeAxisScales = vm.Vector3.all(1.0);
  double _nodeSizeScale = 1.0;

  /// Extra length added per unit of world-space speed in
  /// [BillboardFacing.velocityStretched].
  double velocityStretch = 0.0;

  /// The flat per-instance buffer the caller writes into, [capacity] *
  /// [floatsPerInstance] floats long. Lay out each instance as: center x,y,z;
  /// size x,y; rotation; color r,g,b,a; frame; velocity x,y,z. Call [commit]
  /// after writing.
  Float32List get instanceData => _instanceData;

  /// The number of instances drawn last [commit].
  int get instanceCount => _instanceCount;

  /// Writes one instance's fields at [index] into [instanceData]. A
  /// convenience over hand-indexing the flat buffer; call [commit] when done.
  void setInstance(
    int index, {
    required vm.Vector3 center,
    required double width,
    required double height,
    double rotation = 0.0,
    vm.Vector4? color,
    double frame = 0.0,
    vm.Vector3? velocity,
  }) {
    assert(index >= 0 && index < capacity);
    final o = index * floatsPerInstance;
    final d = _instanceData;
    d[o] = center.x;
    d[o + 1] = center.y;
    d[o + 2] = center.z;
    d[o + 3] = width;
    d[o + 4] = height;
    d[o + 5] = rotation;
    d[o + 6] = color?.x ?? 1.0;
    d[o + 7] = color?.y ?? 1.0;
    d[o + 8] = color?.z ?? 1.0;
    d[o + 9] = color?.w ?? 1.0;
    d[o + 10] = frame;
    d[o + 11] = velocity?.x ?? 0.0;
    d[o + 12] = velocity?.y ?? 0.0;
    d[o + 13] = velocity?.z ?? 0.0;
  }

  /// Sets the number of live instances to draw and recomputes the batch's
  /// local bounds from their centers and sizes (so the owning item culls and,
  /// with an [LodComponent], measures its screen size correctly).
  void commit(int count) {
    assert(count >= 0 && count <= capacity);
    _instanceCount = count;
    _recomputeBounds(count);
  }

  @internal
  @override
  void coverWorldTransform(vm.Matrix4 worldTransform) {
    final s = worldTransform.storage;
    final x = math.sqrt(s[0] * s[0] + s[1] * s[1] + s[2] * s[2]);
    final y = math.sqrt(s[4] * s[4] + s[5] * s[5] + s[6] * s[6]);
    final z = math.sqrt(s[8] * s[8] + s[9] * s[9] + s[10] * s[10]);
    final sizeScale = billboardSizeScale(worldTransform);
    final axes = _nodeAxisScales;
    if (x == axes.x &&
        y == axes.y &&
        z == axes.z &&
        sizeScale == _nodeSizeScale) {
      return;
    }
    axes.setValues(x, y, z);
    _nodeSizeScale = sizeScale;
    _recomputeBounds(_instanceCount);
  }

  void _recomputeBounds(int count) {
    // External GPU-resident streams (e.g. compute particle buffers) do not live
    // in CPU `_instanceData`; keep their explicit bounds intact.
    if (_externalInstanceStream != null) {
      return;
    }
    final aabb = billboardLocalBounds(
      _instanceData,
      count,
      _nodeAxisScales,
      _scaleSizesWithNode ? _nodeSizeScale : 1.0,
    );
    if (aabb == null) {
      setLocalBounds(null, null);
      return;
    }
    final center = (aabb.min + aabb.max) * 0.5;
    final radius = (aabb.max - aabb.min).length * 0.5;
    setLocalBounds(aabb, vm.Sphere.centerRadius(center, radius));
  }

  gpu.BufferView? _externalInstanceStream;
  VertexLayoutDescriptor? _externalVertexLayout;

  /// Binds a GPU-resident instance stream (such as a compute particle buffer)
  /// directly to slot 1 with [layout] instead of uploading CPU [_instanceData].
  ///
  /// Pass explicit [localBounds] (or null to disable frustum culling) so
  /// transforms and [scaleSizesWithNode] never scan CPU [_instanceData].
  @internal
  void setExternalInstanceStream(
    gpu.BufferView? view,
    int count,
    VertexLayoutDescriptor? layout, {
    vm.Aabb3? localBounds,
  }) {
    _externalInstanceStream = view;
    _externalVertexLayout = layout;
    _instanceCount = view == null ? 0 : count;
    if (view != null) {
      if (localBounds == null) {
        setLocalBounds(null, null);
      } else {
        final center = (localBounds.min + localBounds.max) * 0.5;
        final radius = (localBounds.max - localBounds.min).length * 0.5;
        setLocalBounds(localBounds, vm.Sphere.centerRadius(center, radius));
      }
    }
  }

  @override
  VertexLayoutDescriptor? get defaultVertexLayout =>
      _externalVertexLayout ?? _kBillboardLayout;

  // The billboard supplies its own slot-1 instance buffer (per-instance
  // attributes) and reads the model transform from the FrameInfo uniform, so
  // the color encoder must not bind a model-transform buffer over slot 1.
  @override
  bool get bindsModelTransformInstance => false;

  // A camera-facing quad's winding flips with the viewing angle, so the
  // material-less passes (selection mask, depth, shadow) must not cull it.
  @override
  bool get isDoubleSided => true;

  // The quad expansion runs in the engine's own vertex shader, so a custom
  // material's vertex shader does not apply to this geometry.
  @override
  String? get materialVertexVariant => null;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    // Billboards use the engine's billboard vertex shader; custom material
    // vertex variants do not apply, so this override is accepted and ignored.
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    // Slot 0: the shared unit quad (and its indices).
    bindGeometryBuffers(pass);

    // Slot 1: the live per-instance attributes (either a GPU-resident compute
    // stream or the CPU-staged billboard instance array).
    if (_instanceCount > 0) {
      final external = _externalInstanceStream;
      if (external != null) {
        pass.bindVertexBuffer(external, slot: 1);
      } else {
        final live = Float32List.sublistView(
          _instanceData,
          0,
          _instanceCount * floatsPerInstance,
        );
        pass.bindVertexBuffer(instanceTransients.emplaceTyped(live), slot: 1);
      }
    }

    final frameInfo = _frameInfoScratch..fillRange(0, 48, 0.0);
    frameInfo.setRange(0, 16, cameraTransform.storage);
    frameInfo.setRange(16, 32, modelTransform.storage);
    frameInfo[32] = cameraPosition.x;
    frameInfo[33] = cameraPosition.y;
    frameInfo[34] = cameraPosition.z;
    frameInfo[35] = _scaleSizesWithNode
        ? billboardSizeScale(modelTransform)
        : 1.0;
    frameInfo[36] = worldUp.x;
    frameInfo[37] = worldUp.y;
    frameInfo[38] = worldUp.z;
    frameInfo[39] = flipbookBlend ? 1.0 : 0.0;
    frameInfo[40] = _facingValue(facing);
    frameInfo[41] = flipbookColumns.toDouble();
    frameInfo[42] = flipbookRows.toDouble();
    frameInfo[43] = velocityStretch;
    frameInfo[44] = currentDrawDepthOffset[0];
    frameInfo[45] = currentDrawDepthOffset[1];
    pass.bindUniform(
      vertexShader.cachedUniformSlot('FrameInfo'),
      transientsBuffer.emplace(scratchBytesOf(frameInfo)),
    );
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    if (_instanceCount == 0) return;
    drawIndexedCompat(pass, _kQuadIndexCount, instanceCount: _instanceCount);
  }

  static double _facingValue(BillboardFacing facing) => switch (facing) {
    BillboardFacing.spherical => 0.0,
    BillboardFacing.axisLocked => 1.0,
    BillboardFacing.velocityStretched => 2.0,
  };

  // The static unit quad, shared by every billboard batch (one GPU context per
  // process). Slot 0 layout: corner.xy (centered, [-0.5, 0.5]) then quad_uv.xy.
  static const int _kQuadIndexCount = 6;
  static ({gpu.BufferView vertices, gpu.BufferView indices})? _quad;

  static ({gpu.BufferView vertices, gpu.BufferView indices}) _sharedQuad() {
    final cached = _quad;
    if (cached != null) return cached;
    final verts = Float32List.fromList(<double>[
      // corner.x, corner.y, u, v  (uv top-left origin: corner.y +0.5 -> v 0)
      -0.5, -0.5, 0.0, 1.0,
      0.5, -0.5, 1.0, 1.0,
      -0.5, 0.5, 0.0, 0.0,
      0.5, 0.5, 1.0, 0.0,
    ]);
    final indices = Uint16List.fromList(<int>[0, 1, 2, 2, 1, 3]);
    final vBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(verts),
    );
    final iBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(indices),
    );
    final quad = (
      vertices: gpu.BufferView(
        vBuffer,
        offsetInBytes: 0,
        lengthInBytes: verts.lengthInBytes,
      ),
      indices: gpu.BufferView(
        iBuffer,
        offsetInBytes: 0,
        lengthInBytes: indices.lengthInBytes,
      ),
    );
    _quad = quad;
    return quad;
  }
}

/// The billboard pipeline layout: slot 0 the per-vertex unit quad, slot 1 the
/// per-instance attributes.
final VertexLayoutDescriptor _kBillboardLayout = VertexLayoutDescriptor(
  buffers: const [
    VertexBufferDescriptor(
      strideInBytes: 16,
      attributes: [
        VertexAttributeDescriptor(
          name: 'corner',
          format: gpu.VertexFormat.float32x2,
        ),
        VertexAttributeDescriptor(
          name: 'quad_uv',
          format: gpu.VertexFormat.float32x2,
          offsetInBytes: 8,
        ),
      ],
    ),
    VertexBufferDescriptor(
      strideInBytes: BillboardGeometry._kInstanceStrideBytes,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'i_center',
          format: gpu.VertexFormat.float32x3,
        ),
        VertexAttributeDescriptor(
          name: 'i_size',
          format: gpu.VertexFormat.float32x2,
          offsetInBytes: 12,
        ),
        VertexAttributeDescriptor(
          name: 'i_rotation',
          format: gpu.VertexFormat.float32,
          offsetInBytes: 20,
        ),
        VertexAttributeDescriptor(
          name: 'i_color',
          format: gpu.VertexFormat.float32x4,
          offsetInBytes: 24,
        ),
        VertexAttributeDescriptor(
          name: 'i_frame',
          format: gpu.VertexFormat.float32,
          offsetInBytes: 40,
        ),
        VertexAttributeDescriptor(
          name: 'i_velocity',
          format: gpu.VertexFormat.float32x3,
          offsetInBytes: 44,
        ),
      ],
    ),
  ],
);

// Shared by every draw; emplace copies it out.
final Float32List _frameInfoScratch = Float32List(48);
