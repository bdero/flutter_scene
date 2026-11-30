import 'package:flutter_scene/src/components/mesh_component.dart';
import 'package:flutter_scene/src/geometry/billboard_geometry.dart';
import 'package:flutter_scene/src/geometry/vertex_layout.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/material/sprite_material.dart';
import 'package:flutter_scene/src/mesh.dart';
import 'package:flutter_scene/src/particles/gpu_particle_system.dart';
import 'package:vector_math/vector_math.dart';

/// An engine component that advances a [GpuParticleSystem] automatically with
/// the scene's frame delta and renders its particles as camera-facing
/// billboards.
///
/// On Metal/Vulkan (Flutter 3.53+) and WebGPU, the compute shader updates the
/// particle buffer directly on the GPU and this component binds it straight as
/// an instanced vertex stream with zero CPU readback. On backends without
/// compute (WebGL2, GLES), the same system steps its fallback state and draws
/// through the identical [SpriteMaterial] billboard path.
/// {@category Particles}
class GpuParticleEmitterComponent extends MeshComponent {
  /// Creates an emitter that drives and renders [system].
  factory GpuParticleEmitterComponent({
    required GpuParticleSystem system,
    SpriteMaterial? material,
  }) {
    final geometry = BillboardGeometry(
      capacity: system.usesGpuCompute ? 1 : system.maxParticles,
    );
    final spriteMaterial = material ?? SpriteMaterial();
    final component = GpuParticleEmitterComponent._(
      system,
      geometry,
      spriteMaterial,
    );
    component._syncStream();
    return component;
  }

  GpuParticleEmitterComponent._(this.system, this._geometry, this._material)
    : super(Mesh(_geometry, _material));

  /// The particle simulation driven and rendered by this component.
  final GpuParticleSystem system;

  final BillboardGeometry _geometry;
  final SpriteMaterial _material;
  final Vector3 _center = Vector3.zero();
  final Vector4 _color = Vector4.zero();
  final Vector3 _velocity = Vector3.zero();

  /// The material the particle billboards draw with.
  SpriteMaterial get material => _material;

  /// When true, particles keep rendering but stop advancing.
  bool paused = false;

  @override
  bool get requiresContinuousTick => enabled && !paused;

  /// How the particle billboards orient toward the camera.
  BillboardFacing get facing => _geometry.facing;
  set facing(BillboardFacing value) => _geometry.facing = value;

  /// Extra length added per unit of speed when [facing] is
  /// [BillboardFacing.velocityStretched].
  double get velocityStretch => _geometry.velocityStretch;
  set velocityStretch(double value) => _geometry.velocityStretch = value;

  /// Whether particle sizes scale with the owning node's transform.
  bool get scaleSizesWithNode => _geometry.scaleSizesWithNode;
  set scaleSizesWithNode(bool value) => _geometry.scaleSizesWithNode = value;

  @override
  void update(double deltaSeconds) {
    if (!paused) {
      system.stepEngine(deltaSeconds);
    }
    _syncStream();
  }

  void _syncStream() {
    final gpuBuffer = system.particleBuffer;
    if (gpuBuffer != null && gpuBuffer.isValid) {
      _geometry.setExternalInstanceStream(
        gpuBuffer.asBufferView(),
        system.maxParticles,
        _kGpuParticleBillboardLayout,
      );
      return;
    }
    final data = system.cpuParticles;
    if (data == null) {
      _geometry.commit(0);
      return;
    }
    final count = system.maxParticles;
    for (var i = 0; i < count; i++) {
      final o = i * 16;
      _center.setValues(data[o + 0], data[o + 1], data[o + 2]);
      _velocity.setValues(data[o + 4], data[o + 5], data[o + 6]);
      _color.setValues(data[o + 8], data[o + 9], data[o + 10], data[o + 11]);
      _geometry.setInstance(
        i,
        center: _center,
        width: data[o + 12],
        height: data[o + 13],
        rotation: data[o + 14],
        color: _color,
        frame: data[o + 15],
        velocity: _velocity,
      );
    }
    _geometry.commit(count);
  }
}

/// Vertex layout binding the 64-byte `GpuParticleSystem` compute records
/// directly to `BillboardVertex`'s instance attributes on slot 1.
final VertexLayoutDescriptor _kGpuParticleBillboardLayout =
    VertexLayoutDescriptor(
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
          strideInBytes: GpuParticleSystem.strideInBytes,
          stepMode: gpu.VertexStepMode.instance,
          attributes: [
            VertexAttributeDescriptor(
              name: 'i_center',
              format: gpu.VertexFormat.float32x3,
              offsetInBytes: 0,
            ),
            VertexAttributeDescriptor(
              name: 'i_velocity',
              format: gpu.VertexFormat.float32x3,
              offsetInBytes: 16,
            ),
            VertexAttributeDescriptor(
              name: 'i_color',
              format: gpu.VertexFormat.float32x4,
              offsetInBytes: 32,
            ),
            VertexAttributeDescriptor(
              name: 'i_size',
              format: gpu.VertexFormat.float32x2,
              offsetInBytes: 48,
            ),
            VertexAttributeDescriptor(
              name: 'i_rotation',
              format: gpu.VertexFormat.float32,
              offsetInBytes: 56,
            ),
            VertexAttributeDescriptor(
              name: 'i_frame',
              format: gpu.VertexFormat.float32,
              offsetInBytes: 60,
            ),
          ],
        ),
      ],
    );
