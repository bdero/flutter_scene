import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/storage_buffer.dart';
import 'package:flutter_scene/src/render/custom_render_pass.dart';
import 'package:flutter_scene/src/render/engine_compute_shaders.dart';
import 'package:vector_math/vector_math.dart';

/// Simulation parameters for a [GpuParticleSystem].
/// {@category Particles}
class GpuParticleConfig {
  /// Creates a GPU particle simulation configuration.
  GpuParticleConfig({
    Vector3? gravity,
    this.drag = 0.0,
    this.turbulenceStrength = 0.0,
    this.turbulenceFrequency = 1.0,
    this.turbulenceSpeed = 1.0,
    Vector3? attractorPosition,
    this.attractorStrength = 0.0,
    Vector3? emitterCenter,
    Vector3? emitterHalfExtents,
    Vector3? initialVelocity,
    this.velocitySpread = 0.5,
    this.minLifetime = 1.0,
    this.maxLifetime = 3.0,
    this.startSize = 0.1,
    this.endSize = 0.02,
    Vector4? startColor,
    Vector4? endColor,
    this.respawn = true,
  }) : gravity = gravity ?? Vector3(0.0, -9.81, 0.0),
       attractorPosition = attractorPosition ?? Vector3.zero(),
       emitterCenter = emitterCenter ?? Vector3.zero(),
       emitterHalfExtents = emitterHalfExtents ?? Vector3(0.5, 0.5, 0.5),
       initialVelocity = initialVelocity ?? Vector3(0.0, 2.0, 0.0),
       startColor = startColor ?? Vector4(1.0, 1.0, 1.0, 1.0),
       endColor = endColor ?? Vector4(1.0, 1.0, 1.0, 0.0);

  /// Constant world-space acceleration.
  Vector3 gravity;

  /// Exponential velocity damping coefficient (`exp(-drag * dt)`).
  double drag;

  /// Curl-noise turbulence force amplitude.
  double turbulenceStrength;

  /// Spatial frequency of curl turbulence.
  double turbulenceFrequency;

  /// Temporal evolution speed of curl turbulence.
  double turbulenceSpeed;

  /// Point attractor/repulsor world-space position.
  Vector3 attractorPosition;

  /// Attractor strength (positive attracts, negative repels, 0 disables).
  double attractorStrength;

  /// Spawn box center in local/world space.
  Vector3 emitterCenter;

  /// Spawn box half-extents along X, Y, Z.
  Vector3 emitterHalfExtents;

  /// Mean initial velocity vector at spawn.
  Vector3 initialVelocity;

  /// Uniform random half-range added per component to [initialVelocity].
  double velocitySpread;

  /// Minimum and maximum particle lifetime in seconds.
  double minLifetime;
  double maxLifetime;

  /// Particle size interpolated from birth to death.
  double startSize;
  double endSize;

  /// Linear RGBA color interpolated from birth to death.
  Vector4 startColor;
  Vector4 endColor;

  /// Whether expired particles automatically respawn inside the emitter box.
  bool respawn;

  /// Size in bytes of the packed `ParticleSimInfo` std140 uniform block
  /// (10 `vec4`s = 160 bytes).
  static const int uniformByteLength = 10 * 16;

  /// Packs this configuration and per-step timing into the `ParticleSimInfo`
  /// std140 uniform block.
  ByteData packUniforms({
    required double dt,
    required double time,
    required int count,
    required int frameSeed,
  }) {
    final floats = Float32List(40)
      ..[0] = dt
      ..[1] = time
      ..[2] = count.toDouble()
      ..[3] = (frameSeed & 0x00FFFFFF).toDouble()
      ..[4] = gravity.x
      ..[5] = gravity.y
      ..[6] = gravity.z
      ..[7] = drag
      ..[8] = turbulenceStrength
      ..[9] = turbulenceFrequency
      ..[10] = turbulenceSpeed
      ..[11] = respawn ? 1.0 : 0.0
      ..[12] = attractorPosition.x
      ..[13] = attractorPosition.y
      ..[14] = attractorPosition.z
      ..[15] = attractorStrength
      ..[16] = emitterCenter.x
      ..[17] = emitterCenter.y
      ..[18] = emitterCenter.z
      ..[19] = math.max(minLifetime, 1e-4)
      ..[20] = emitterHalfExtents.x
      ..[21] = emitterHalfExtents.y
      ..[22] = emitterHalfExtents.z
      ..[23] = math.max(maxLifetime, math.max(minLifetime, 1e-4))
      ..[24] = initialVelocity.x
      ..[25] = initialVelocity.y
      ..[26] = initialVelocity.z
      ..[27] = velocitySpread
      ..[28] = startSize
      ..[29] = endSize
      ..[30] = 0.0
      ..[31] = 0.0
      ..[32] = startColor.x
      ..[33] = startColor.y
      ..[34] = startColor.z
      ..[35] = startColor.w
      ..[36] = endColor.x
      ..[37] = endColor.y
      ..[38] = endColor.z
      ..[39] = endColor.w;
    return ByteData.sublistView(floats);
  }
}

/// GPU-resident compute particle simulation storing all particle state in a
/// [StorageBuffer] (64 bytes per particle, std430).
///
/// Runs on Metal/Vulkan (Flutter 3.53+) and WebGPU with zero CPU round-trips
/// per frame. Bind [particleBuffer] directly as a vertex/instance stream or
/// storage buffer in a custom render pass or shader material.
/// {@category Particles}
class GpuParticleSystem {
  /// Creates and seeds a GPU-resident particle buffer of [maxParticles] items.
  ///
  /// Throws [UnsupportedError] when [isSupported] is false (unless
  /// [customPipeline] is provided and `gpu.supportsCompute` is true).
  GpuParticleSystem({
    required this.maxParticles,
    GpuParticleConfig? config,
    int seed = 0,
    gpu.GpuComputePipeline? customPipeline,
  }) : config = config ?? GpuParticleConfig(),
       _customPipeline = customPipeline {
    if (maxParticles <= 0) {
      throw ArgumentError.value(
        maxParticles,
        'maxParticles',
        'must be positive',
      );
    }
    if (!gpu.supportsCompute) {
      throw UnsupportedError(
        'GpuParticleSystem requires GPU compute; check '
        'GpuParticleSystem.isSupported first.',
      );
    }
    final initial = packInitialParticles(
      maxParticles: maxParticles,
      config: this.config,
      seed: seed,
    );
    _particleBuffer = StorageBuffer.fromData(
      initial,
      elementStride: strideInBytes,
    );
  }

  /// Bytes per particle record (4 `vec4`s: `position_age`, `velocity_lifetime`,
  /// `color`, `size_rot_seed`).
  static const int strideInBytes = 64;

  /// Compute workgroup size matching `shaders/flutter_scene_gpu_particles.comp`.
  static const int workgroupSize = 64;

  /// Whether the active backend can run the GPU particle compute shader.
  static bool get isSupported =>
      gpu.supportsCompute && !EngineComputeShaders.failed;

  /// Number of simulated particles.
  final int maxParticles;

  /// Mutable simulation parameters uploaded each step.
  final GpuParticleConfig config;

  final gpu.GpuComputePipeline? _customPipeline;
  gpu.GpuComputePipeline? _builtinPipeline;
  late final StorageBuffer _particleBuffer;
  double _elapsed = 0.0;
  int _frameIndex = 0;
  bool _disposed = false;

  /// Elapsed simulation time in seconds.
  double get time => _elapsed;

  /// GPU storage buffer holding `[maxParticles]` x 64-byte records.
  StorageBuffer get particleBuffer => _particleBuffer;

  /// Deterministically packs [maxParticles] initial particle records on the
  /// CPU for seeding [particleBuffer] (or unit testing without a GPU).
  static Float32List packInitialParticles({
    required int maxParticles,
    required GpuParticleConfig config,
    int seed = 0,
  }) {
    final rng = math.Random(seed);
    final out = Float32List(maxParticles * 16);
    final minLife = math.max(config.minLifetime, 1e-4);
    final maxLife = math.max(config.maxLifetime, minLife);
    for (var i = 0; i < maxParticles; i++) {
      final base = i * 16;
      final life = minLife + rng.nextDouble() * (maxLife - minLife);
      final age = rng.nextDouble() * life;
      final t = (age / life).clamp(0.0, 1.0);
      out[base + 0] =
          config.emitterCenter.x +
          (rng.nextDouble() * 2.0 - 1.0) * config.emitterHalfExtents.x;
      out[base + 1] =
          config.emitterCenter.y +
          (rng.nextDouble() * 2.0 - 1.0) * config.emitterHalfExtents.y;
      out[base + 2] =
          config.emitterCenter.z +
          (rng.nextDouble() * 2.0 - 1.0) * config.emitterHalfExtents.z;
      out[base + 3] = age;

      out[base + 4] =
          config.initialVelocity.x +
          (rng.nextDouble() * 2.0 - 1.0) * config.velocitySpread;
      out[base + 5] =
          config.initialVelocity.y +
          (rng.nextDouble() * 2.0 - 1.0) * config.velocitySpread;
      out[base + 6] =
          config.initialVelocity.z +
          (rng.nextDouble() * 2.0 - 1.0) * config.velocitySpread;
      out[base + 7] = life;

      out[base + 8] =
          config.startColor.x + (config.endColor.x - config.startColor.x) * t;
      out[base + 9] =
          config.startColor.y + (config.endColor.y - config.startColor.y) * t;
      out[base + 10] =
          config.startColor.z + (config.endColor.z - config.startColor.z) * t;
      out[base + 11] =
          config.startColor.w + (config.endColor.w - config.startColor.w) * t;

      out[base + 12] =
          config.startSize + (config.endSize - config.startSize) * t;
      out[base + 13] = rng.nextDouble() * math.pi * 2.0;
      out[base + 14] = (rng.nextDouble() * 2.0 - 1.0) * 1.5;
      out[base + 15] = rng.nextDouble();
    }
    return out;
  }

  /// Resolves the compute pipeline, or returns null while the engine compute
  /// shader bundle is still loading asynchronously.
  gpu.GpuComputePipeline? _resolvePipeline() {
    if (_customPipeline != null) return _customPipeline;
    if (_builtinPipeline != null) return _builtinPipeline;
    final lib = EngineComputeShaders.request();
    final shader = lib?['GpuParticles'];
    if (shader == null) return null;
    return _builtinPipeline = gpu.createComputePipeline(shader);
  }

  /// Builds a [ComputeDispatch] advancing the simulation by [dt] seconds, or
  /// returns null if the engine compute bundle is still loading.
  ComputeDispatch? buildStepDispatch(double dt) {
    if (_disposed) {
      throw StateError('GpuParticleSystem has been disposed.');
    }
    final pipeline = _resolvePipeline();
    if (pipeline == null) return null;
    final clampedDt = dt.clamp(0.0, 0.1);
    _elapsed += clampedDt;
    _frameIndex++;
    final uniforms = config.packUniforms(
      dt: clampedDt,
      time: _elapsed,
      count: maxParticles,
      frameSeed: _frameIndex * 2654435761,
    );
    final groups = (maxParticles + workgroupSize - 1) ~/ workgroupSize;
    return ComputeDispatch(
      pipeline: pipeline,
      workgroupCountX: groups,
      storageBuffers: {'Particles': _particleBuffer},
      uniforms: {'ParticleSimInfo': uniforms},
    );
  }

  /// Dispatches one simulation step into [context] (no-op while loading).
  void step(RenderPassContext context, double dt) {
    final dispatch = buildStepDispatch(dt);
    if (dispatch != null) {
      context.dispatchComputeBatch([dispatch]);
    }
  }

  /// Releases the underlying GPU particle buffer.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _particleBuffer.dispose();
  }
}
