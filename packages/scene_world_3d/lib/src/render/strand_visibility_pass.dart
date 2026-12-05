import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../geometry/strand_geometry.dart';
import '../geometry/vertex_layout.dart';
import '../material/blend_state.dart';
import '../node.dart';
import '../shaders.dart';
import 'coat_opacity_map.dart';
import 'custom_render_pass.dart';
import 'viewport_camera.dart';

/// Rigid centerlines drawn by [StrandVisibilityPass]. Supply linear RGB at
/// each point and local root or surface normals where they are available.
final class StrandVisibilityGroom {
  StrandVisibilityGroom({
    required this.anchor,
    required Uint32List offsets,
    required Float32List positions,
    required Float32List radii,
    required Float32List pigment,
    Float32List? normals,
    int curveBudget = 60000,
    int shadowCurveBudget = 8000,
  }) {
    RangeError.checkValueInInterval(curveBudget, 1, 1000000, 'curveBudget');
    RangeError.checkValueInInterval(
      shadowCurveBudget,
      1,
      1000000,
      'shadowCurveBudget',
    );
    if (offsets.length < 2 ||
        offsets.first != 0 ||
        offsets.last != radii.length ||
        positions.length != radii.length * 3 ||
        pigment.length != positions.length ||
        normals != null && normals.length != positions.length ||
        radii.any((v) => !v.isFinite || v < 0) ||
        positions.any((v) => !v.isFinite) ||
        pigment.any((v) => !v.isFinite || v < 0) ||
        (normals?.any((v) => !v.isFinite) ?? false)) {
      throw ArgumentError('Invalid strand visibility streams.');
    }
    for (var i = 1; i < offsets.length; i++) {
      if (offsets[i] > radii.length || offsets[i] - offsets[i - 1] < 2) {
        throw ArgumentError(
          'Each visibility strand needs at least two points.',
        );
      }
    }
    final curves = offsets.length - 1;
    final selected = math.min(curves, curveBudget);
    _population = curves / selected;
    final lo = Vector3.all(double.infinity);
    final hi = Vector3.all(-double.infinity);
    for (var point = 0; point < radii.length; point++) {
      final r = radii[point] + .001;
      for (var axis = 0; axis < 3; axis++) {
        final v = positions[point * 3 + axis];
        lo[axis] = math.min(lo[axis], v - r);
        hi[axis] = math.max(hi[axis], v + r);
      }
    }
    _bounds = Aabb3.minMax(lo, hi);
    _shadowSamples = StrandOpacitySamples.sampleRigid(
      offsets,
      positions,
      radii,
      radiusSpace: StrandRadiusSpace.object,
      limit: shadowCurveBudget,
    );

    var count = 0;
    for (var i = 0; i < selected; i++) {
      final curve = i * curves ~/ selected;
      count += offsets[curve + 1] - offsets[curve] - 1;
    }
    final data = Float32List(count * 17);
    final center = (lo + hi) * .5;
    var write = 0;
    for (var i = 0; i < selected; i++) {
      final curve = i * curves ~/ selected;
      for (var a = offsets[curve]; a < offsets[curve + 1] - 1; a++) {
        final b = a + 1;
        final normal = normals == null
            ? Vector3.array(positions, a * 3) - center
            : Vector3.array(normals, a * 3);
        data
          ..setRange(write, write + 6, positions, a * 3)
          ..[write + 6] = radii[a]
          ..[write + 7] = radii[b]
          ..setRange(write + 8, write + 11, normal.storage)
          ..setRange(write + 11, write + 17, pigment, a * 3);
        write += 17;
      }
    }
    _segmentCount = count;
    _segments = _upload(data);
  }

  /// Supplies the groom's world transform and visibility. It can be a
  /// meshless child of the character.
  final Node anchor;
  late final Aabb3 _bounds;
  late final double _population;
  late final StrandOpacitySamples _shadowSamples;
  late final gpu.BufferView _segments;
  late final int _segmentCount;

  static gpu.BufferView _upload(Float32List values) {
    final bytes = ByteData.sublistView(values);
    return gpu.BufferView(
      gpu.gpuContext.createDeviceBufferWithCopy(bytes),
      offsetInBytes: 0,
      lengthInBytes: bytes.lengthInBytes,
    );
  }
}

/// Optical-coverage visibility for short fur and hair on rigid grooms.
///
/// The pass tests against opaque depth, accumulates depth-weighted radiance
/// and optical thickness in separate targets, then composites into linear
/// HDR before display effects. Nearby layers are blended approximately.
/// The key light is directional. Its filtered opacity atlas is reused during
/// camera-only motion and rebuilt when a visible groom or light moves.
final class StrandVisibilityPass extends CustomRenderPass {
  StrandVisibilityPass({
    required Iterable<StrandVisibilityGroom> grooms,
    this.maxResolution = 1024,
    this.shadowResolution = 96,
    this.shadowDepthLayers = 64,
  }) : _grooms = List.unmodifiable(grooms) {
    if (_grooms.isEmpty) throw ArgumentError('At least one groom is required.');
    RangeError.checkValueInInterval(maxResolution, 32, 4096, 'maxResolution');
    RangeError.checkValueInInterval(
      shadowResolution,
      16,
      512,
      'shadowResolution',
    );
    RangeError.checkValueInInterval(
      shadowDepthLayers,
      4,
      128,
      'shadowDepthLayers',
    );
    if (shadowDepthLayers % 4 != 0) {
      throw ArgumentError.value(shadowDepthLayers, 'shadowDepthLayers');
    }
    _corners = StrandVisibilityGroom._upload(
      Float32List.fromList([0, -1, 0, 1, 1, -1, 1, -1, 0, 1, 1, 1]),
    );
  }

  final List<StrandVisibilityGroom> _grooms;
  final int maxResolution, shadowResolution, shadowDepthLayers;
  late final gpu.BufferView _corners;

  /// Surface-to-light direction in world space.
  Vector3 lightDirection = Vector3(-.44, .54, .71);

  /// Direct and indirect linear light intensities.
  double keyIntensity = .94;
  double ambientIntensity = .40;

  /// Extinction multiplier. Zero allows a visibility-only comparison.
  double shadowStrength = 1;

  /// Filter radius in atlas texels and receiver bias in world units.
  double shadowSoftness = 1.5;
  double shadowBias = .008;

  /// A small amount of forward scatter fills shadowed fibers.
  double scatter = .21;

  CoatOpacityMap? _shadow;
  Aabb3? _shadowBounds;
  Vector3? _lastLight;
  List<({StrandVisibilityGroom groom, Matrix4 model})> _lastPoses = const [];

  // The color target accumulates its weight in alpha. The ordinary material
  // additive blend deliberately preserves framebuffer alpha.
  static const _accumulate = MaterialBlendState(
    sourceColorFactor: MaterialBlendFactor.one,
    destinationColorFactor: MaterialBlendFactor.one,
    sourceAlphaFactor: MaterialBlendFactor.one,
    destinationAlphaFactor: MaterialBlendFactor.one,
  );

  static const _layout = VertexLayoutDescriptor(
    buffers: [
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
        strideInBytes: 68,
        stepMode: gpu.VertexStepMode.instance,
        attributes: [
          VertexAttributeDescriptor(
            name: 'segment_start',
            format: gpu.VertexFormat.float32x3,
          ),
          VertexAttributeDescriptor(
            name: 'segment_end',
            format: gpu.VertexFormat.float32x3,
            offsetInBytes: 12,
          ),
          VertexAttributeDescriptor(
            name: 'radii',
            format: gpu.VertexFormat.float32x2,
            offsetInBytes: 24,
          ),
          VertexAttributeDescriptor(
            name: 'root_normal',
            format: gpu.VertexFormat.float32x3,
            offsetInBytes: 32,
          ),
          VertexAttributeDescriptor(
            name: 'pigment_start',
            format: gpu.VertexFormat.float32x3,
            offsetInBytes: 44,
          ),
          VertexAttributeDescriptor(
            name: 'pigment_end',
            format: gpu.VertexFormat.float32x3,
            offsetInBytes: 56,
          ),
        ],
      ),
    ],
  );

  @override
  String get name => 'Strand visibility and self-shadowing';
  @override
  RenderStage get stage => RenderStage.afterScene;
  @override
  Set<RenderInput> get inputs => const {RenderInput.depth};

  @override
  void execute(RenderPassContext context) {
    final depth = context.sceneDepthLinear;
    if (depth == null) return;
    final visible = [
      for (final groom in _grooms)
        if (groom.anchor.internalEffectiveVisible &&
            (groom.anchor.layers & context.viewLayerMask) != 0)
          (groom: groom, model: Matrix4.copy(groom.anchor.globalTransform)),
    ];
    if (visible.isEmpty) return;
    final size = context.dimensions;
    if (size.width < 1 ||
        size.height < 1 ||
        lightDirection.length2 < 1e-10 ||
        !lightDirection.length2.isFinite) {
      return;
    }
    final light = lightDirection.normalized();
    final useShadows = shadowStrength > 0;
    Aabb3 boundsOf(({StrandVisibilityGroom groom, Matrix4 model}) pose) =>
        Aabb3.copy(pose.groom._bounds)..transform(pose.model);
    final bounds = boundsOf(visible.first);
    for (final pose in visible.skip(1)) {
      bounds.hull(boundsOf(pose));
    }

    var atlas = depth;
    var worldToAtlas = Matrix4.identity();
    if (useShadows) {
      if (_shadowBounds == null ||
          _shadowBounds!.min != bounds.min ||
          _shadowBounds!.max != bounds.max) {
        _shadow ??= CoatOpacityMap(
          bounds: bounds,
          resolution: shadowResolution,
          depthLayers: shadowDepthLayers,
        );
        _shadow!.setBounds(bounds);
        _shadowBounds = bounds;
        _lastPoses = const [];
      }
      if (_lastLight != light ||
          _lastPoses.length != visible.length ||
          !_lastPoses.asMap().entries.every((entry) {
            final now = visible[entry.key];
            return identical(now.groom, entry.value.groom) &&
                now.model == entry.value.model;
          })) {
        _shadow!.updateSamples([
          for (final pose in visible)
            (
              node: pose.groom.anchor,
              samples: pose.groom._shadowSamples,
              density: 1.0,
            ),
        ], -light);
        _lastLight = light;
        _lastPoses = visible;
      }
      (atlas, worldToAtlas) = _shadow!.sampling;
    }

    final resolution = math.min(
      1.0,
      maxResolution / math.max(size.width, size.height),
    );
    final color = context.createTransientTarget(
      'strand_color',
      scale: resolution,
    );
    final optical = context.createTransientTarget(
      'strand_optical_depth',
      scale: resolution,
    );
    final source = context.cameraInfo;
    final camera = Float32List.view(source.buffer, source.offsetInBytes, 20);
    final temporal = context.strandTaaFrame;
    final unjittered = context.camera.getViewTransform(size);
    final rasterCamera = context.camera;
    final clip = rasterCamera is ViewportBoundCamera
        ? rasterCamera.rasterViewTransform(jitter: context.currentJitterNdc)
        : unjittered;
    final motion = temporal == null
        ? null
        : context.createTransientTarget(
            'strand_motion_depth',
            scale: resolution,
          );
    final forward = Vector3.array(camera, 12);
    final eye = Vector3.array(camera, 16);
    final closest =
        (bounds.center - eye).dot(forward) -
        (bounds.max - bounds.center).dot(
          Vector3(forward.x.abs(), forward.y.abs(), forward.z.abs()),
        );
    for (final (index, pose) in visible.indexed) {
      final groom = pose.groom;
      final previous = temporal?.previousModels[groom.anchor];
      final previousProjection = temporal?.previousViewProjection;
      temporal?.currentModels[groom.anchor] = pose.model;
      final data = Float32List(104)
        ..setRange(0, 16, (clip * pose.model).storage)
        ..setRange(16, 32, pose.model.storage)
        ..setRange(32, 48, worldToAtlas.storage)
        ..setRange(48, 51, eye.storage)
        ..[51] = pose.model.getMaxScaleOnAxis()
        ..setRange(52, 55, forward.storage)
        ..[55] = closest
        ..[56] = color.width.toDouble()
        ..[57] = color.height.toDouble()
        ..[58] = groom._population
        ..[59] = useShadows ? shadowDepthLayers.toDouble() : 0
        ..setRange(60, 63, light.storage)
        ..[63] = keyIntensity
        ..[64] = ambientIntensity
        ..[65] = shadowStrength
        ..[66] = shadowSoftness
        ..[67] = shadowBias
        ..[68] = scatter
        ..[69] = camera[15]
        ..[70] = camera[1]
        ..[71] = previous != null && previousProjection != null ? 1.0 : 0.0
        ..setRange(72, 88, (unjittered * pose.model).storage)
        ..setRange(
          88,
          104,
          ((previousProjection ?? unjittered) * (previous ?? pose.model))
              .storage,
        );
      context.drawTransientTriangles(
        target: color,
        secondaryTarget: optical,
        tertiaryTarget: motion,
        vertexShader: baseShaderLibrary['StrandVisibilityVertex']!,
        fragmentShader:
            baseShaderLibrary[motion == null
                ? 'StrandVisibilityFragment'
                : 'StrandVisibilityTemporalFragment']!,
        uniformBlock: 'StrandVisibilityInfo',
        uniformData: ByteData.sublistView(data),
        layout: _layout,
        triangles: _corners,
        vertexCount: 6,
        instances: groom._segments,
        instanceCount: groom._segmentCount,
        sceneDepth: depth,
        textures: {'coat_opacity': atlas},
        blendState: _accumulate,
        clear: index == 0,
      );
    }
    if (temporal == null || motion == null) {
      context.applyShader(
        baseShaderLibrary['StrandVisibilityResolveFragment']!,
        textures: {'strand_color': color, 'strand_optical_depth': optical},
      );
      return;
    }
    final metadata = context.createTransientTarget('strand_temporal_metadata');
    final previousPass = temporal.metadata;
    final resolveInfo = Float32List.fromList([
      closest,
      previousPass == null ? 0 : 1,
      0,
      0,
    ]);
    context.applyShader(
      baseShaderLibrary['StrandVisibilityTemporalResolveFragment']!,
      chainAttachments: [metadata],
      textures: {
        'strand_color': color,
        'strand_optical_depth': optical,
        'strand_motion_depth': motion,
        'prior_strand_metadata': previousPass ?? optical,
      },
      uniforms: {
        'StrandTemporalResolveInfo': ByteData.sublistView(resolveInfo),
      },
    );
    temporal.metadata = metadata;
  }
}
