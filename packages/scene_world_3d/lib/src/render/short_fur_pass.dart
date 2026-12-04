import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../geometry/vertex_layout.dart';
import '../material/blend_state.dart';
import '../node.dart';
import '../shaders.dart';
import 'custom_render_pass.dart';

/// One visible guard-hair segment in the local space of a short groom.
final class FurSegment {
  FurSegment(this.start, this.end, this.startRadius, this.endRadius);

  final Vector3 start, end;
  final double startRadius, endRadius;
}

/// Experimental renderer for a small patch of short fur on a rigid, round
/// substrate. The input segments are sparse guard hairs with world radii.
/// Visibility accumulates optical coverage and tangent statistics in a
/// bounded buffer. The resolve lights that coverage and integrates the
/// denser undercoat between the outer coat and the opaque substrate.
final class ShortFurPass extends CustomRenderPass {
  ShortFurPass({
    required this.anchor,
    required Vector3 direction,
    required List<FurSegment> segments,
    this.substrateRadius = .9,
    this.thickness = .060,
    this.capCosine = .87,
    this.maxResolution = 384,
    this.segmentBudget = 1600,
  }) : _axis = direction.normalized() {
    RangeError.checkValueInInterval(maxResolution, 32, 1024, 'maxResolution');
    RangeError.checkValueInInterval(segmentBudget, 1, 20000, 'segmentBudget');
    if (!direction.length2.isFinite ||
        direction.length2 < 1e-8 ||
        !substrateRadius.isFinite ||
        substrateRadius <= 0 ||
        !thickness.isFinite ||
        thickness <= 0 ||
        !capCosine.isFinite ||
        capCosine < -1 ||
        capCosine >= 1) {
      throw ArgumentError('Invalid short coat volume.');
    }
    final count = math.min(segments.length, segmentBudget);
    final data = Float32List(count * 6 * 10);
    final selections = const [
      (0.0, -1.0),
      (0.0, 1.0),
      (1.0, -1.0),
      (1.0, -1.0),
      (0.0, 1.0),
      (1.0, 1.0),
    ];
    var offset = 0;
    for (var i = 0; i < count; i++) {
      final segment = segments[i * segments.length ~/ count];
      if (!segment.startRadius.isFinite ||
          !segment.endRadius.isFinite ||
          segment.startRadius < 0 ||
          segment.endRadius < 0 ||
          segment.start.storage.any((v) => !v.isFinite) ||
          segment.end.storage.any((v) => !v.isFinite)) {
        throw ArgumentError('Fur segments require finite positions and radii.');
      }
      for (final (u, side) in selections) {
        data.setRange(offset, offset + 3, segment.start.storage);
        data.setRange(offset + 3, offset + 6, segment.end.storage);
        data[offset + 6] = segment.startRadius;
        data[offset + 7] = segment.endRadius;
        data[offset + 8] = u;
        data[offset + 9] = side;
        offset += 10;
      }
    }
    _vertexCount = count * 6;
    if (count != 0) {
      final bytes = ByteData.sublistView(data);
      _buffer = gpu.BufferView(
        gpu.gpuContext.createDeviceBufferWithCopy(bytes),
        offsetInBytes: 0,
        lengthInBytes: bytes.lengthInBytes,
      );
    }
  }

  /// The rigid coat's transform. Coordinates are centered on the substrate.
  final Node anchor;
  final double substrateRadius, thickness, capCosine;
  final int maxResolution, segmentBudget;
  final Vector3 _axis;
  gpu.BufferView? _buffer;
  late final int _vertexCount;

  /// Surface-to-light direction in world space.
  Vector3 lightDirection = Vector3(-.44, .54, .71);
  Vector3 basePigment = Vector3(.46, .48, .51);

  /// Allows a controlled comparison of the volume and the visibility pass.
  bool showGuardHairs = true;

  static final _layout = VertexLayoutDescriptor(
    buffers: const [
      VertexBufferDescriptor(
        strideInBytes: 40,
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
            name: 'segment_corner',
            format: gpu.VertexFormat.float32x4,
            offsetInBytes: 24,
          ),
        ],
      ),
    ],
  );
  static const _additive = MaterialBlendState.additive;

  @override
  String get name => 'Short fur visibility and volume';
  @override
  RenderStage get stage => RenderStage.afterScene;
  @override
  Set<RenderInput> get inputs => const {RenderInput.depth};

  @override
  void execute(RenderPassContext context) {
    final depth = context.sceneDepthLinear;
    if (depth == null || !anchor.visible) return;
    final model = anchor.globalTransform;
    final inverse = Matrix4.copy(model);
    if (inverse.invert().abs() < 1e-10) return;
    final size = context.dimensions;
    if (size.width < 1 || size.height < 1) return;
    final ratio = math.min(
      1.0,
      maxResolution / math.max(size.width, size.height),
    );
    final useGuards = showGuardHairs && _buffer != null;
    final visibility = context.createTransientTarget(
      'fur_visibility',
      scale: useGuards ? ratio : 1 / math.max(size.width, size.height),
    );
    final source = context.cameraInfo;
    final camera = Float32List.view(source.buffer, source.offsetInBytes, 20);
    final clip = context.camera.getViewTransform(size);
    final light = lightDirection.normalized();
    if (useGuards) {
      final packed = Float32List(48);
      packed.setRange(0, 16, (clip * model).storage);
      packed.setRange(16, 32, model.storage);
      packed.setRange(32, 35, camera, 16);
      packed[35] = camera[15];
      packed.setRange(36, 39, camera, 12);
      packed[39] = camera[1];
      packed[40] = visibility.width.toDouble();
      packed[41] = visibility.height.toDouble();
      packed.setRange(44, 47, light.storage);
      context.drawTransientTriangles(
        target: visibility,
        vertexShader: baseShaderLibrary['ShortFurVisibilityVertex']!,
        fragmentShader: baseShaderLibrary['ShortFurVisibilityFragment']!,
        layout: _layout,
        triangles: _buffer!,
        vertexCount: _vertexCount,
        uniformData: ByteData.sublistView(packed),
        sceneDepth: depth,
        blendState: _additive,
      );
    }
    final packed = Float32List(32);
    packed.setRange(0, 16, inverse.storage);
    packed.setRange(16, 19, _axis.storage);
    packed[19] = capCosine;
    packed.setRange(20, 23, light.storage);
    packed[23] = useGuards ? 1 : 0;
    packed.setRange(24, 27, basePigment.storage);
    packed[27] = thickness;
    packed[28] = substrateRadius;
    context.applyShader(
      baseShaderLibrary['ShortFurCompositeFragment']!,
      textures: {'scene_depth': depth, 'strand_visibility': visibility},
      uniforms: {
        'PostCameraInfo': source,
        'ShortFurInfo': ByteData.sublistView(packed),
      },
    );
  }
}
