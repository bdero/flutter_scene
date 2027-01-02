import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show visibleForTesting;
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/scene_encoder.dart';
import 'package:scene_3d/src/splats/gaussian_splats.dart';
import 'package:scene_3d/src/splats/splat_data.dart';
import 'package:scene_3d/src/splats/splat_sort_service.dart';
import 'package:scene_3d/src/splats/splat_sorter.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';

/// How a crop box filters the splats of a `SplatComponent`.
/// {@category Gaussian splatting}
enum SplatCropMode {
  /// No crop; every splat draws.
  none,

  /// Only splats inside the box draw.
  include,

  /// Splats inside the box are dropped.
  exclude,
}

/// Draws a [GaussianSplats] set as one instanced batch of screen-space
/// Gaussian footprints.
///
/// Each instance is one splat. The vertex shader fetches the splat's
/// parameters from the set's data textures and expands a quad over its
/// projected footprint. Instances draw presorted back to front, re-sorted
/// when the view direction drifts. Small sets sort on the calling thread;
/// larger sets sort in the background, so a fast orbit can lag the true
/// order by a few frames.
///
/// Pair with a `SplatMaterial` and attach through a `SplatComponent`.
/// {@category Geometry}
class SplatGeometry extends Geometry {
  @override
  bool get emitsStandardVaryings => false;

  /// Creates geometry for [splats].
  SplatGeometry(this.splats) {
    setVertexShaderName('SplatsVertex');
    final bounds = splats.bounds;
    if (bounds != null) {
      final center = (bounds.min + bounds.max) * 0.5;
      final radius = (bounds.max - bounds.min).length * 0.5;
      setLocalBounds(bounds, vm.Sphere.centerRadius(center, radius));
    }
  }

  /// The splat set this geometry draws.
  final GaussianSplats splats;

  /// Global opacity multiplier in [0, 1].
  double opacity = 1.0;

  /// Multiplier on every splat's footprint (standard deviation), 1 is the
  /// captured size.
  double splatScale = 1.0;

  /// Linear RGBA tint multiplied into every splat.
  vm.Vector4 tint = vm.Vector4(1.0, 1.0, 1.0, 1.0);

  /// Whether the low-pass kernel compensates opacity so distant splats dim
  /// instead of shimmering (the anti-aliased rasterization convention).
  bool antialiased = true;

  /// The most splats drawn, the most important first, or 0 for no limit.
  /// Only a set ordered by importance is thinned.
  int maxSplats = 0;

  /// The size on screen, in pixels, at which the set draws every splat.
  /// Smaller than that it draws fewer, in proportion to the area it covers.
  /// 0 always draws them all.
  double lodPixelSize = 0.0;

  /// The least share of the set [lodPixelSize] thins it to.
  double minLodFraction = 0.02;

  /// How many splats the last bind drew.
  int drawnSplats = 0;

  /// The splats to draw for a set whose bounds are [pixels] across on
  /// screen.
  @visibleForTesting
  int lodCount(double pixels) {
    final count = splats.count;
    if (!splats.isOrderedByImportance) return count;
    var drawn = count;
    if (lodPixelSize > 0.0 && pixels < lodPixelSize) {
      final ratio = pixels / lodPixelSize;
      final fraction = (ratio * ratio).clamp(minLodFraction, 1.0);
      drawn = math.max(1, (count * fraction).ceil());
    }
    if (maxSplats > 0 && drawn > maxSplats) drawn = maxSplats;
    return drawn;
  }

  int _shDegree = 2;

  vm.Matrix4? _cropInverse;
  SplatCropMode _cropMode = SplatCropMode.none;

  /// The active crop box's placement in the splat set's local space (the
  /// box is the unit cube, corners at +/-1), or null when no crop is set.
  vm.Matrix4? get cropBox => _cropBox;
  vm.Matrix4? _cropBox;

  /// How the crop box filters splats.
  SplatCropMode get cropMode => _cropMode;

  /// Sets or clears the crop box.
  ///
  /// [box] places a unit cube (corners at +/-1) in the set's local space;
  /// [mode] keeps only the splats inside it ([SplatCropMode.include]) or
  /// drops them ([SplatCropMode.exclude]). Pass null (or
  /// [SplatCropMode.none]) to clear.
  void setCropBox(
    vm.Matrix4? box, {
    SplatCropMode mode = SplatCropMode.include,
  }) {
    if (box == null || mode == SplatCropMode.none) {
      _cropBox = null;
      _cropInverse = null;
      _cropMode = SplatCropMode.none;
      return;
    }
    _cropBox = box.clone();
    _cropInverse = vm.Matrix4.inverted(box);
    _cropMode = mode;
  }

  /// The spherical-harmonic degree evaluated per splat, clamped to what the
  /// set carries. Lowering it cheapens the vertex stage.
  int get shDegree => math.min(_shDegree, splats.data.shDegree);

  /// The degree asked for, before the clamp to what the set carries.
  int get requestedShDegree => _shDegree;
  set shDegree(int value) {
    _shDegree = value.clamp(0, 2);
  }

  // Re-sort when the local-space view direction rotates by more than about
  // one degree (dot < cos(1.1 degrees)).
  static const double _kResortDotThreshold = 0.99982;

  // A ring of sorted-order instance buffers, so a completing sort never
  // overwrites one a recent frame's command buffer may still read. Slots
  // fill lazily; _activeSlot is the one bind() uses this frame.
  // TODO(splats): reuse slots with completion tracking (the transient
  // arena's mechanism) instead of relying on sort cadence spacing.
  static const int _kIndexRingSize = 3;
  final List<gpu.DeviceBuffer?> _indexRing = List<gpu.DeviceBuffer?>.filled(
    _kIndexRingSize,
    null,
  );
  int _activeSlot = 0;
  int _sortGeneration = 0;
  bool _sortInFlight = false;
  vm.Vector3? _lastSortDir;
  vm.Vector3? _pendingSortDir;

  SplatSortService? _sorter;

  /// Shuts down the background sorter (called when the owning component
  /// unmounts). A later draw lazily respawns it.
  void disposeSorter() {
    _sorter?.dispose();
    _sorter = null;
    _sortInFlight = false;
    _pendingSortDir = null;
    // Force a fresh sort on remount.
    _lastSortDir = null;
  }

  gpu.BufferView? _quadVertices;
  gpu.BufferView? _quadIndices;

  static const int _kQuadIndexCount = 6;

  final gpu.SamplerOptions _dataSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    mipFilter: gpu.MipFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  VertexLayoutDescriptor? get defaultVertexLayout => _kSplatLayout;

  // The splat index arrives through the slot-1 instance buffer; the model
  // transform rides the FrameInfo uniform.
  @override
  bool get bindsModelTransformInstance => false;

  // A screen-space footprint has no meaningful winding.
  @override
  bool get isDoubleSided => true;

  @override
  vm.Vector3? elementPosition(int index) {
    if (index < 0 || index >= splats.count) return null;
    final positions = splats.data.positions;
    final o = index * 3;
    return vm.Vector3(positions[o], positions[o + 1], positions[o + 2]);
  }

  // The footprint expansion runs in the engine's own vertex shader, so a
  // custom material's vertex shader does not apply to this geometry.
  @override
  String? get materialVertexVariant => null;

  void _ensureGpuResources() {
    if (_quadVertices != null) return;

    // The unit quad, corners in [-1, 1] (two triangles, shared by every
    // draw of this geometry).
    final verts = Float32List.fromList(<double>[-1, -1, 1, -1, -1, 1, 1, 1]);
    final indices = Uint16List.fromList(<int>[0, 1, 2, 2, 1, 3]);
    final vBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(verts),
    );
    final iBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(indices),
    );
    _quadVertices = gpu.BufferView(
      vBuffer,
      offsetInBytes: 0,
      lengthInBytes: verts.lengthInBytes,
    );
    _quadIndices = gpu.BufferView(
      iBuffer,
      offsetInBytes: 0,
      lengthInBytes: indices.lengthInBytes,
    );
    setVertices(_quadVertices!, 4);
    setIndices(_quadIndices!, gpu.IndexType.int16);

    // Slot 0 starts as identity order so the set renders (approximately)
    // before the first sort lands.
    final identity = Float32List(splats.count);
    for (var i = 0; i < identity.length; i++) {
      identity[i] = i.toDouble();
    }
    _indexRing[0] = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(identity),
    );
    _activeSlot = 0;
  }

  // Sets with at most this many splats sort on the calling thread. The sort
  // is far cheaper than a worker round-trip at this size, and the order takes
  // effect within the requesting frame, so a small set never draws in the
  // identity-order fallback (which single-frame captures can otherwise
  // observe while the first background sort is in flight).
  static const int _kSyncSortMax = 4096;

  // Kicks a sort along [dirLocal] (the local-space direction of increasing
  // view depth). Small sets sort synchronously; larger sets go to the
  // background sorter, coalescing to the latest request while one is in
  // flight. The sorter worker holds its own copy of the positions, so a
  // request ships twelve bytes out and the order transfers back.
  void _requestSort(vm.Vector3 dirLocal) {
    if (splats.count <= _kSyncSortMax) {
      _lastSortDir = dirLocal;
      _applyOrder(
        sortSplatsBackToFront(
          splats.data.positions,
          splats.count,
          dirLocal.x,
          dirLocal.y,
          dirLocal.z,
        ),
      );
      return;
    }
    if (_sortInFlight) {
      _pendingSortDir = dirLocal;
      return;
    }
    _sortInFlight = true;
    _lastSortDir = dirLocal;
    final generation = ++_sortGeneration;
    final sorter = _sorter ??= SplatSortService(
      splats.data.positions,
      splats.count,
    );
    sorter.sort(dirLocal.x, dirLocal.y, dirLocal.z).then((order) {
      _sortInFlight = false;
      if (order == null) return; // Disposed mid-sort.
      if (generation != _sortGeneration) return;
      _applyOrder(order);
      final pending = _pendingSortDir;
      _pendingSortDir = null;
      if (pending != null) _requestSort(pending);
    });
  }

  // Uploads [order] into the next ring slot and makes it the active order.
  void _applyOrder(Float32List order) {
    final slot = (_activeSlot + 1) % _kIndexRingSize;
    final bytes = ByteData.sublistView(order);
    final buffer =
        _indexRing[slot] ??
        gpu.gpuContext.createDeviceBuffer(
          gpu.StorageMode.hostVisible,
          splats.count * 4,
        );
    buffer.overwrite(bytes);
    _indexRing[slot] = buffer;
    _activeSlot = slot;
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    // Splats use the engine's splat vertex shader; custom material vertex
    // variants do not apply, so this override is accepted and ignored.
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    if (splats.count == 0) return;
    _ensureGpuResources();

    final mvp = cameraTransform * modelTransform;

    // The MVP's w row measures view depth per unit of local position, so its
    // xyz is the local-space sort direction. An orthographic w row is
    // constant; its depth gradient is the camera forward carried into local
    // space (the model's linear part transposed). Ordering along a direction
    // is unaffected by camera translation, so only rotation triggers a
    // re-sort.
    final storage = mvp.storage;
    final orthographic = isOrthographicTransform(cameraTransform);
    final vm.Vector3 sortDir;
    vm.Vector3? orthographicWorldForward;
    if (orthographic) {
      final forward = orthographicWorldForward = orthographicForward(
        cameraTransform,
      );
      final m = modelTransform.storage;
      sortDir = vm.Vector3(
        m[0] * forward.x + m[1] * forward.y + m[2] * forward.z,
        m[4] * forward.x + m[5] * forward.y + m[6] * forward.z,
        m[8] * forward.x + m[9] * forward.y + m[10] * forward.z,
      );
    } else {
      sortDir = vm.Vector3(storage[3], storage[7], storage[11]);
    }
    if (sortDir.length2 > 1e-12) {
      sortDir.normalize();
      final last = _lastSortDir;
      if (last == null || last.dot(sortDir) < _kResortDotThreshold) {
        _requestSort(sortDir);
      }
    }

    // Slot 0 is the quad, slot 1 the sorted splat indices (instance rate).
    bindGeometryBuffers(pass);
    final indexBuffer = _indexRing[_activeSlot]!;
    pass.bindVertexBuffer(
      gpu.BufferView(
        indexBuffer,
        offsetInBytes: 0,
        lengthInBytes: splats.count * 4,
      ),
      slot: 1,
    );

    pass.bindTexture(
      vertexShader.cachedUniformSlot('splat_params_texture'),
      splats.paramsTexture,
      sampler: _dataSampler,
    );
    // The SH slot must always be bound; a set with no rest coefficients
    // binds the params texture as a placeholder (degree 0 never samples it).
    pass.bindTexture(
      vertexShader.cachedUniformSlot('splat_sh_texture'),
      splats.shTexture ?? splats.paramsTexture,
      sampler: _dataSampler,
    );

    final viewport = currentSceneEncoderViewport;
    final frameInfo = _frameInfoScratch..fillRange(0, 80, 0.0);
    frameInfo.setRange(0, 16, mvp.storage);
    frameInfo.setRange(16, 32, modelTransform.storage);
    final cropInverse = _cropInverse;
    if (cropInverse != null) {
      frameInfo.setRange(32, 48, cropInverse.storage);
    }
    frameInfo[48] = cameraPosition.x;
    frameInfo[49] = cameraPosition.y;
    frameInfo[50] = cameraPosition.z;
    frameInfo[51] = splats.colorSpace == SplatColorSpace.linear ? 1.0 : 0.0;
    frameInfo[52] = splats.paramsWidth.toDouble();
    frameInfo[53] = splats.paramsHeight.toDouble();
    // How many of the set's first splats draw, 0 for all. The set's bounding
    // sphere on screen picks the count, its depth the clip w of its center.
    var drawn = splats.count;
    final sphere = localBoundingSphere;
    if (splats.isOrderedByImportance &&
        (maxSplats > 0 || lodPixelSize > 0.0) &&
        sphere != null) {
      final center = sphere.center;
      final w =
          storage[3] * center.x +
          storage[7] * center.y +
          storage[11] * center.z +
          storage[15];
      final c = cameraTransform.storage;
      final m = modelTransform.storage;
      final projectionScale = math.sqrt(
        c[1] * c[1] + c[5] * c[5] + c[9] * c[9],
      );
      final modelScale = math.sqrt(m[0] * m[0] + m[1] * m[1] + m[2] * m[2]);
      final radius = sphere.radius * modelScale;
      final depth = orthographic ? 1.0 : math.max(w, radius);
      drawn = lodCount(
        2.0 * radius * projectionScale * 0.5 * viewport.height / depth,
      );
    }
    drawnSplats = drawn;
    frameInfo[54] = drawn < splats.count ? drawn.toDouble() : 0.0;
    // [55] reserved.
    frameInfo[56] = splats.shWidth.toDouble();
    frameInfo[57] = splats.shHeight.toDouble();
    frameInfo[58] = splats.shStride.toDouble();
    frameInfo[59] = shDegree.toDouble();
    frameInfo[60] = viewport.width;
    frameInfo[61] = viewport.height;
    frameInfo[62] = antialiased ? 1.0 : 0.0;
    frameInfo[63] = splatScale * splats.coverageScale;
    frameInfo[64] = opacity;
    frameInfo[65] = switch (_cropMode) {
      SplatCropMode.none => 0.0,
      SplatCropMode.include => 1.0,
      SplatCropMode.exclude => 2.0,
    };
    // [66], [67] reserved.
    frameInfo[68] = tint.x;
    frameInfo[69] = tint.y;
    frameInfo[70] = tint.z;
    frameInfo[71] = tint.w;
    // view_direction: under an orthographic camera every view ray runs along
    // the camera's forward axis.
    final forward = orthographicWorldForward;
    if (forward != null) {
      frameInfo[72] = forward.x;
      frameInfo[73] = forward.y;
      frameInfo[74] = forward.z;
      frameInfo[75] = 1.0;
    }
    frameInfo[76] = currentDrawDepthOffset[0];
    frameInfo[77] = currentDrawDepthOffset[1];
    frameInfo[78] = currentRasterFarClipDepth;
    pass.bindUniform(
      vertexShader.cachedUniformSlot('FrameInfo'),
      transientsBuffer.emplace(scratchBytesOf(frameInfo)),
    );
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    if (splats.count == 0 || !splats.texturesLanded) return;
    drawIndexedCompat(pass, _kQuadIndexCount, instanceCount: splats.count);
  }
}

/// The splat pipeline layout, slot 0 the per-vertex unit quad and slot 1 the
/// per-instance splat index (a float, since the broadest GLES tier has no
/// integer vertex attributes).
final VertexLayoutDescriptor _kSplatLayout = VertexLayoutDescriptor(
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
      strideInBytes: 4,
      stepMode: gpu.VertexStepMode.instance,
      attributes: [
        VertexAttributeDescriptor(
          name: 'splat_index',
          format: gpu.VertexFormat.float32,
        ),
      ],
    ),
  ],
);

// Shared by every draw; emplace copies it out.
final Float32List _frameInfoScratch = Float32List(80);
