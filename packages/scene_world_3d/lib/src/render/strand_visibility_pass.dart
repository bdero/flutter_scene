import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../geometry/strand_geometry.dart';
import '../geometry/vertex_layout.dart';
import '../material/blend_state.dart';
import '../material/preprocessed_material.dart';
import '../material/strand_fiber_material.dart';
import '../node.dart';
import '../shaders.dart';
import 'coat_opacity_map.dart';
import 'custom_render_pass.dart';
import 'render_graph.dart' show RenderTargetFormat;
import 'viewport_camera.dart';

/// Rigid centerlines drawn by [StrandVisibilityPass]. Supply linear RGB at
/// each point and local root or surface normals where they are available.
/// The optional wet position stream supplies an alternate shape in the same
/// topology, with the wet mask scaling deformation and wet shading per point.
final class StrandVisibilityGroom {
  StrandVisibilityGroom({
    required this.anchor,
    this.fiberMaterial,
    required Uint32List offsets,
    required Float32List positions,
    required Float32List radii,
    required Float32List pigment,
    Float32List? normals,
    Float32List? wetPositions,
    Float32List? wetMask,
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
        (wetPositions != null &&
            (wetPositions.length != positions.length ||
                wetPositions.any((v) => !v.isFinite))) ||
        (wetMask != null &&
            (wetPositions == null ||
                wetMask.length != radii.length ||
                wetMask.any((v) => !v.isFinite || v < 0 || v > 1))) ||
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
    final target = wetPositions == null
        ? null
        : Float32List.fromList(wetPositions);
    if (target != null && wetMask != null) {
      for (var i = 0; i < target.length; i++) {
        target[i] = positions[i] + (target[i] - positions[i]) * wetMask[i ~/ 3];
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
        final wet = target?[point * 3 + axis] ?? v;
        lo[axis] = math.min(lo[axis], math.min(v, wet) - r);
        hi[axis] = math.max(hi[axis], math.max(v, wet) + r);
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

    if (target != null) {
      _wetShadowSamples = StrandOpacitySamples.sampleRigid(
        offsets,
        target,
        radii,
        radiusSpace: StrandRadiusSpace.object,
        limit: shadowCurveBudget,
      );
      _mixedShadowSamples = StrandOpacitySamples.copy(_shadowSamples);
    }
    final stride = target == null ? 17 : 25;
    var count = 0;
    for (var i = 0; i < selected; i++) {
      final curve = i * curves ~/ selected;
      count += offsets[curve + 1] - offsets[curve] - 1;
    }
    final data = Float32List(count * stride);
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
        if (target != null) {
          data
            ..setRange(write + 17, write + 20, target, a * 3)
            ..[write + 20] = wetMask?[a] ?? 1
            ..setRange(write + 21, write + 24, target, b * 3)
            ..[write + 24] = wetMask?[b] ?? 1;
        }
        write += stride;
      }
    }
    _segmentCount = count;
    _segments = _upload(data);
  }

  /// Supplies the groom's world transform and visibility. It can be a
  /// meshless child of the character.
  final Node anchor;

  /// Overrides the pass's fiber material for this groom group.
  final StrandFiberMaterial? fiberMaterial;
  late final Aabb3 _bounds;
  late final double _population;
  late final StrandOpacitySamples _shadowSamples;
  late final gpu.BufferView _segments;
  late final int _segmentCount;
  StrandOpacitySamples? _wetShadowSamples, _mixedShadowSamples;
  double? _mixedWetness;

  StrandOpacitySamples _samplesAt(double wetness) {
    final wet = _wetShadowSamples;
    if (wet == null || wetness == 0) return _shadowSamples;
    if (wetness == 1) return wet;
    final mixed = _mixedShadowSamples!;
    if (_mixedWetness == wetness) return mixed;
    final dry = _shadowSamples.positions;
    for (var i = 0; i < dry.length; i++) {
      mixed.positions[i] = dry[i] + (wet.positions[i] - dry[i]) * wetness;
    }
    _mixedWetness = wetness;
    return mixed;
  }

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

  /// Direct intensity and linear RGB tint of the directional key.
  double keyIntensity = .94;
  Vector3 keyColor = Vector3.all(1);

  /// Uniform fill used when [useEnvironmentLighting] is off.
  double ambientIntensity = .40;

  /// Use the scene's directional diffuse irradiance for the strand fill.
  ///
  /// Uses the same HDR environment, rotation, intensity and cross-fade as
  /// opaque materials. The strand root normal sets the lookup direction.
  bool useEnvironmentLighting = false;

  /// Strength of the local multiple-scattering approximation, in [0, 1].
  ///
  /// Uses the nearby optical thickness in the coat atlas. Has no effect
  /// when [shadowStrength] is zero. Wet fibers retain less scattered light.
  double get multipleScatteringStrength => _multipleScatteringStrength;
  set multipleScatteringStrength(double value) {
    if (!value.isFinite || value < 0 || value > 1) {
      throw ArgumentError.value(
        value,
        'multipleScatteringStrength',
        'must be in [0, 1]',
      );
    }
    _multipleScatteringStrength = value;
  }

  double _multipleScatteringStrength = 0;

  /// Uses the cylinder scattering model shared with physical .fmat ribbons.
  ///
  /// With no material here or on the groom, the pass uses its original sheen.
  StrandFiberMaterial? fiberMaterial;

  /// Thickness, in world units, of the front layer of a two-layer resolve.
  ///
  /// The split follows the nearest visible strand in each pixel and softly
  /// distributes nearby fragments across the front and rear layers. Zero
  /// uses the single-layer resolve. Overlapping grooms should share this pass.
  double get frontLayerThickness => _frontLayerThickness;
  set frontLayerThickness(double value) {
    if (!value.isFinite || value < 0) {
      throw ArgumentError.value(
        value,
        'frontLayerThickness',
        'must be finite and nonnegative',
      );
    }
    _frontLayerThickness = value;
  }

  double _frontLayerThickness = 0;

  /// Extinction multiplier. Zero allows a visibility-only comparison.
  double shadowStrength = 1;

  /// Filter radius in atlas texels and receiver bias in world units.
  double shadowSoftness = 1.5;
  double shadowBias = .008;

  /// A small amount of forward scatter fills shadowed fibers.
  double scatter = .21;

  /// Blends authored [StrandVisibilityGroom] wet poses and shades wet fibers.
  /// A groom without a wet target is unaffected.
  double get wetness => _wetness;
  set wetness(double value) {
    if (!value.isFinite || value < 0 || value > 1) {
      throw ArgumentError.value(value, 'wetness', 'must be in [0, 1]');
    }
    _wetness = value;
  }

  double _wetness = 0;
  double _lastShadowWetness = 0;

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

  static const _cornerBuffer = VertexBufferDescriptor(
    strideInBytes: 8,
    attributes: [
      VertexAttributeDescriptor(
        name: 'corner',
        format: gpu.VertexFormat.float32x2,
      ),
    ],
  );
  static const _segmentAttributes = [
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
  ];
  static const _dryLayout = VertexLayoutDescriptor(
    buffers: [
      _cornerBuffer,
      VertexBufferDescriptor(
        strideInBytes: 68,
        stepMode: gpu.VertexStepMode.instance,
        attributes: _segmentAttributes,
      ),
    ],
  );
  static const _wetLayout = VertexLayoutDescriptor(
    buffers: [
      _cornerBuffer,
      VertexBufferDescriptor(
        strideInBytes: 100,
        stepMode: gpu.VertexStepMode.instance,
        attributes: [
          ..._segmentAttributes,
          VertexAttributeDescriptor(
            name: 'wet_start',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 68,
          ),
          VertexAttributeDescriptor(
            name: 'wet_end',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 84,
          ),
        ],
      ),
    ],
  );

  List<({StrandVisibilityGroom groom, Matrix4 model})> _visible(int mask) => [
    for (final groom in _grooms)
      if (groom.anchor.internalEffectiveVisible &&
          (groom.anchor.layers & mask) != 0)
        (groom: groom, model: Matrix4.copy(groom.anchor.globalTransform)),
  ];

  Aabb3 _boundsOf(List<({StrandVisibilityGroom groom, Matrix4 model})> poses) {
    Aabb3 world(({StrandVisibilityGroom groom, Matrix4 model}) pose) =>
        Aabb3.copy(pose.groom._bounds)..transform(pose.model);
    final bounds = world(poses.first);
    for (final pose in poses.skip(1)) {
      bounds.hull(world(pose));
    }
    return bounds;
  }

  /// Prepares the same atlas the fiber pass will sample and binds it to
  /// opaque receivers before Scene renders their materials. Receivers declare
  /// the conventional `coat_opacity_map`, `coat_world_to_atlas`,
  /// `coat_shadow_info` and `coat_shadow_axis` .fmat parameters.
  /// Use the same view mask for receivers and the visibility pass.
  void bindCoatShadowReceivers(
    Iterable<PreprocessedMaterial> receivers, {
    int viewLayerMask = 0xffffffff,
    double strength = 1,
  }) {
    if (!strength.isFinite || strength < 0) {
      throw ArgumentError.value(strength, 'strength');
    }
    final poses = _visible(viewLayerMask);
    final active =
        strength > 0 &&
        shadowStrength > 0 &&
        poses.isNotEmpty &&
        lightDirection.length2 > 1e-10 &&
        lightDirection.length2.isFinite;
    if (!active) {
      for (final receiver in receivers) {
        receiver.parameters.setVec4('coat_shadow_info', Vector4.zero());
      }
      return;
    }
    final light = lightDirection.normalized();
    final shadow = _prepareShadow(poses, _boundsOf(poses), light);
    for (final receiver in receivers) {
      shadow.bindTo(receiver, layered: true);
      receiver.parameters
        ..setVec4(
          'coat_shadow_info',
          Vector4(
            shadowDepthLayers.toDouble(),
            strength * shadowStrength,
            shadowSoftness,
            shadowBias,
          ),
        )
        ..setVec3('coat_shadow_axis', light);
    }
  }

  CoatOpacityMap _prepareShadow(
    List<({StrandVisibilityGroom groom, Matrix4 model})> poses,
    Aabb3 bounds,
    Vector3 light,
  ) {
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
        _lastShadowWetness != wetness ||
        _lastPoses.length != poses.length ||
        !_lastPoses.asMap().entries.every((entry) {
          final now = poses[entry.key];
          return identical(now.groom, entry.value.groom) &&
              now.model == entry.value.model;
        })) {
      _shadow!.updateSamples([
        for (final pose in poses)
          (
            node: pose.groom.anchor,
            samples: pose.groom._samplesAt(wetness),
            density: 1.0,
          ),
      ], -light);
      _lastLight = light;
      _lastShadowWetness = wetness;
      _lastPoses = poses;
    }
    return _shadow!;
  }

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
    final visible = _visible(context.viewLayerMask);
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
    final bounds = _boundsOf(visible);
    final (atlas, worldToAtlas) = useShadows
        ? _prepareShadow(visible, bounds, light).sampling
        : (depth, Matrix4.identity());

    final environment = useEnvironmentLighting
        ? context.sceneDiffuseEnvironment
        : null;
    final environmentTransform = Matrix4.identity();
    final rotation = environment?.transform;
    if (rotation != null) environmentTransform.setRotation(rotation);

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
    final layered = frontLayerThickness > 0;
    final rear = layered
        ? context.createTransientTarget('strand_rear_color', scale: resolution)
        : null;
    final frontDepth = layered
        ? context.createTransientTarget(
            'strand_front_depth',
            format: RenderTargetFormat.r32Float,
            scale: resolution,
          )
        : null;
    final raster = depthRasterOf(context.camera);
    final depthAttachment = frontDepth == null
        ? null
        : context.createTransientDepthTarget(
            frontDepth,
            format: raster.depthStencilFormat,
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
    final priorWetness = temporal?.previousWetness[this] ?? wetness;
    temporal?.currentWetness[this] = wetness;
    final draws = <TransientTriangleDraw>[];
    for (final pose in visible) {
      final groom = pose.groom;
      final previous = temporal?.previousModels[groom.anchor];
      final previousProjection = temporal?.previousViewProjection;
      temporal?.currentModels[groom.anchor] = pose.model;
      final canWet = groom._wetShadowSamples != null;
      final fiber = groom.fiberMaterial ?? fiberMaterial;
      final data = Float32List(140)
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
        )
        ..[104] = canWet ? wetness : 0
        ..[105] = canWet ? priorWetness : 0
        ..setRange(108, 124, environmentTransform.storage)
        ..[124] = environment?.intensity ?? 0
        ..[125] = environment?.blend ?? 0
        ..[126] = environment == null ? 0 : 1
        ..setRange(128, 131, keyColor.storage)
        ..[131] = multipleScatteringStrength;
      if (fiber != null) {
        data
          ..[132] = fiber.longitudinalRoughness
          ..[133] = fiber.radialRoughness
          ..[134] = fiber.cuticleTilt
          ..[135] = fiber.indexOfRefraction
          ..[136] = fiber.transmission
          ..[137] = fiber.medullaScatter
          ..[138] = 1;
      }
      data[139] = frontLayerThickness;
      draws.add((
        vertexShader:
            baseShaderLibrary[canWet
                ? 'StrandVisibilityWetVertex'
                : 'StrandVisibilityVertex']!,
        layout: canWet ? _wetLayout : _dryLayout,
        triangles: _corners,
        vertexCount: 6,
        uniforms: ByteData.sublistView(data),
        instances: groom._segments,
        instanceCount: groom._segmentCount,
      ));
    }
    if (frontDepth != null && depthAttachment != null) {
      context.drawTransientDepthBatch(
        target: frontDepth,
        depthAttachment: gpu.DepthStencilAttachment(
          texture: depthAttachment,
          depthClearValue: raster.clearDepth,
        ),
        depthCompare: raster.nearerOrEqual,
        fragmentShader: baseShaderLibrary['StrandFrontDepthFragment']!,
        sceneDepth: depth,
        uniformBlock: 'StrandVisibilityInfo',
        draws: draws,
      );
    }
    final shadingShader =
        baseShaderLibrary[switch ((layered, motion != null)) {
          (false, false) => 'StrandVisibilityFragment',
          (false, true) => 'StrandVisibilityTemporalFragment',
          (true, false) => 'StrandVisibilityLayeredFragment',
          (true, true) => 'StrandVisibilityLayeredTemporalFragment',
        }]!;
    for (final (index, draw) in draws.indexed) {
      context.drawTransientTriangles(
        target: color,
        secondaryTarget: optical,
        tertiaryTarget: rear ?? motion,
        additionalTargets: [if (rear != null && motion != null) motion],
        vertexShader: draw.vertexShader,
        fragmentShader: shadingShader,
        uniformBlock: 'StrandVisibilityInfo',
        uniformData: draw.uniforms,
        layout: draw.layout,
        triangles: draw.triangles,
        vertexCount: draw.vertexCount,
        instances: draw.instances,
        instanceCount: draw.instanceCount,
        sceneDepth: depth,
        textures: {
          'coat_opacity': atlas,
          'strand_environment_sh': environment?.coefficients ?? depth,
          if (frontDepth != null) 'strand_front_depth': frontDepth,
        },
        blendState: _accumulate,
        clear: index == 0,
      );
    }
    final resolveTextures = {
      'strand_color': color,
      'strand_optical_depth': optical,
      if (rear != null) 'rear_strand_color': rear,
    };
    if (temporal == null || motion == null) {
      context.applyShader(
        baseShaderLibrary[layered
            ? 'StrandVisibilityLayeredResolveFragment'
            : 'StrandVisibilityResolveFragment']!,
        textures: resolveTextures,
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
      baseShaderLibrary[layered
          ? 'StrandVisibilityLayeredTemporalResolveFragment'
          : 'StrandVisibilityTemporalResolveFragment']!,
      chainAttachments: [metadata],
      textures: {
        ...resolveTextures,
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
