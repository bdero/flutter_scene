import 'dart:typed_data';

import 'package:scene_world_3d/src/components/mesh_component.dart';
import 'package:scene_world_3d/src/geometry/billboard_geometry.dart';
import 'package:scene_world_3d/src/geometry/vertex_layout.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/material/sprite_material.dart';
import 'package:scene_world_3d/src/mesh.dart';
import 'package:scene_world_3d/src/particles/gpu_particle_system.dart';

/// An engine component that advances a [GpuParticleSystem] automatically with
/// the scene's frame delta and renders its particles as camera-facing
/// billboards.
///
/// On Metal/Vulkan (Flutter 3.53+) and WebGPU, the compute shader updates the
/// particle buffer directly on the GPU and this component binds it straight as
/// an instanced vertex stream with zero CPU readback. On backends without
/// compute (WebGL2, GLES), or if the compute shader bundle fails to load, the
/// system runs its fallback simulation on the CPU and writes straight into the
/// billboard buffer.
///
/// Ownership: the caller owns [system] and is responsible for calling
/// [GpuParticleSystem.dispose] when the emitter is no longer needed.
/// {@category Particles}
class GpuParticleEmitterComponent extends MeshComponent {
  /// Creates an emitter that drives and renders [system].
  factory GpuParticleEmitterComponent({
    required GpuParticleSystem system,
    SpriteMaterial? material,
  }) {
    final geometry = BillboardGeometry(
      capacity: GpuParticleSystem.isSupported ? 1 : system.maxParticles,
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

  /// The particle simulation driven and rendered by this component (owned by
  /// the caller; call [GpuParticleSystem.dispose] when done).
  final GpuParticleSystem system;

  BillboardGeometry _geometry;
  final SpriteMaterial _material;
  bool _boundExternalStream = false;
  // The config fields estimateLocalBounds reads, as of the last bind.
  final Float64List _boundsInputs = Float64List(22);

  bool _setBoundsInput(int index, double value) {
    if (_boundsInputs[index] == value) return false;
    _boundsInputs[index] = value;
    return true;
  }

  // Copies the bounds inputs into [_boundsInputs] and reports whether any
  // changed, comparing in place so the per-frame check allocates nothing.
  bool _updateBoundsInputs() {
    final c = system.config;
    var changed = false;
    changed = _setBoundsInput(0, c.emitterCenter.x) || changed;
    changed = _setBoundsInput(1, c.emitterCenter.y) || changed;
    changed = _setBoundsInput(2, c.emitterCenter.z) || changed;
    changed = _setBoundsInput(3, c.emitterHalfExtents.x) || changed;
    changed = _setBoundsInput(4, c.emitterHalfExtents.y) || changed;
    changed = _setBoundsInput(5, c.emitterHalfExtents.z) || changed;
    changed = _setBoundsInput(6, c.initialVelocity.x) || changed;
    changed = _setBoundsInput(7, c.initialVelocity.y) || changed;
    changed = _setBoundsInput(8, c.initialVelocity.z) || changed;
    changed = _setBoundsInput(9, c.velocitySpread) || changed;
    changed = _setBoundsInput(10, c.gravity.x) || changed;
    changed = _setBoundsInput(11, c.gravity.y) || changed;
    changed = _setBoundsInput(12, c.gravity.z) || changed;
    changed = _setBoundsInput(13, c.turbulenceStrength) || changed;
    changed = _setBoundsInput(14, c.attractorPosition.x) || changed;
    changed = _setBoundsInput(15, c.attractorPosition.y) || changed;
    changed = _setBoundsInput(16, c.attractorPosition.z) || changed;
    changed = _setBoundsInput(17, c.attractorStrength) || changed;
    changed = _setBoundsInput(18, c.minLifetime) || changed;
    changed = _setBoundsInput(19, c.maxLifetime) || changed;
    changed = _setBoundsInput(20, c.startSize) || changed;
    changed = _setBoundsInput(21, c.endSize) || changed;
    return changed;
  }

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

  BillboardGeometry _ensureCpuCapacity() {
    if (_geometry.capacity >= system.maxParticles) return _geometry;
    final replacement = BillboardGeometry(capacity: system.maxParticles)
      ..facing = _geometry.facing
      ..velocityStretch = _geometry.velocityStretch
      ..scaleSizesWithNode = _geometry.scaleSizesWithNode;
    _geometry = replacement;
    mesh = Mesh(replacement, _material);
    _boundExternalStream = false;
    return replacement;
  }

  @override
  void update(double deltaSeconds) {
    if (!paused) {
      if (system.usesGpuCompute) {
        system.stepEngine(deltaSeconds);
      } else {
        final target = system.cpuParticles != null
            ? _ensureCpuCapacity().instanceData
            : null;
        system.stepEngine(deltaSeconds, targetBillboardData: target);
        // If stepEngine lazily switched to CPU fallback on this tick without
        // targetBillboardData, copy once into the newly sized billboard buffer.
        if (target == null && system.cpuParticles != null) {
          _copyCpuIntoBillboard(_ensureCpuCapacity(), system.cpuParticles!);
        }
      }
    }
    _syncStream();
  }

  void _copyCpuIntoBillboard(BillboardGeometry geo, List<double> data) {
    final dst = geo.instanceData;
    final count = system.maxParticles;
    for (var i = 0; i < count; i++) {
      final s = i * 16;
      final d = i * 14;
      dst[d + 0] = data[s + 0];
      dst[d + 1] = data[s + 1];
      dst[d + 2] = data[s + 2];
      dst[d + 3] = data[s + 12];
      dst[d + 4] = data[s + 13];
      dst[d + 5] = data[s + 14];
      dst[d + 6] = data[s + 8];
      dst[d + 7] = data[s + 9];
      dst[d + 8] = data[s + 10];
      dst[d + 9] = data[s + 11];
      dst[d + 10] = data[s + 15];
      dst[d + 11] = data[s + 4];
      dst[d + 12] = data[s + 5];
      dst[d + 13] = data[s + 6];
    }
  }

  void _syncStream() {
    final view = system.particleBufferView;
    if (view != null && (system.particleBuffer?.isValid ?? false)) {
      final boundsChanged = _updateBoundsInputs();
      if (!_boundExternalStream || boundsChanged) {
        _geometry.setExternalInstanceStream(
          view,
          system.maxParticles,
          _kGpuParticleBillboardLayout,
          localBounds: system.estimateLocalBounds(),
        );
        _boundExternalStream = true;
      }
      return;
    }
    if (_boundExternalStream) {
      _geometry.setExternalInstanceStream(null, 0, null);
      _boundExternalStream = false;
    }
    if (system.cpuParticles == null) {
      _geometry.commit(0);
      return;
    }
    _ensureCpuCapacity().commit(system.maxParticles);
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
