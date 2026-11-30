import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/storage_buffer.dart';
import 'package:flutter_scene/src/render/custom_render_pass.dart';
import 'package:flutter_scene/src/render/engine_compute_shaders.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';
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

/// GPU-accelerated particle simulation driven automatically by
/// [GpuParticleEmitterComponent].
///
/// Uses compute shaders on Metal/Vulkan (Flutter 3.53+) and WebGPU, binding
/// the particle state directly as an instanced billboard vertex stream with
/// zero CPU readback. On backends without compute (WebGL2, GLES), falls back
/// seamlessly to the same simulation model so one API runs everywhere.
/// {@category Particles}
// TODO(gpu-particles-fragment-pingpong): upgrade the non-compute fallback on
// WebGL2 and GLES to fragment-shader ping-pong over float textures so large
// particle counts stay GPU-resident there too.
class GpuParticleSystem {
  /// Creates and seeds a particle simulation of [maxParticles] items.
  GpuParticleSystem({
    required this.maxParticles,
    GpuParticleConfig? config,
    int seed = 0,
    gpu.GpuComputePipeline? customPipeline,
  }) : config = config ?? GpuParticleConfig(),
       _customPipeline = customPipeline,
       _rng = math.Random(seed) {
    if (maxParticles <= 0) {
      throw ArgumentError.value(
        maxParticles,
        'maxParticles',
        'must be positive',
      );
    }
    final initial = packInitialParticles(
      maxParticles: maxParticles,
      config: this.config,
      seed: seed,
    );
    if (gpu.supportsCompute &&
        (customPipeline != null || !EngineComputeShaders.failed)) {
      _particleBuffer = StorageBuffer.fromData(
        initial,
        elementStride: strideInBytes,
      );
    } else {
      _cpuParticles = initial;
    }
  }

  /// Bytes per particle record (4 `vec4`s matching `BillboardVertex` layout).
  static const int strideInBytes = 64;

  /// Compute workgroup size matching `shaders/flutter_scene_gpu_particles.comp`.
  static const int workgroupSize = 64;

  /// Whether the active backend accelerates simulation with GPU compute.
  static bool get isSupported =>
      gpu.supportsCompute && !EngineComputeShaders.failed;

  /// Number of simulated particles.
  final int maxParticles;

  /// Mutable simulation parameters uploaded each step.
  final GpuParticleConfig config;

  final gpu.GpuComputePipeline? _customPipeline;
  final math.Random _rng;
  gpu.GpuComputePipeline? _builtinPipeline;
  StorageBuffer? _particleBuffer;
  Float32List? _cpuParticles;
  double _elapsed = 0.0;
  int _frameIndex = 0;
  bool _disposed = false;

  /// Elapsed simulation time in seconds.
  double get time => _elapsed;

  /// Whether this instance is currently executing on GPU compute.
  bool get usesGpuCompute => _particleBuffer != null;

  /// Backing GPU storage buffer when [usesGpuCompute] is true; encapsulated
  /// so the backing representation can vary per backend.
  @internal
  StorageBuffer? get particleBuffer => _particleBuffer;

  /// Backing CPU particle array when running on the non-compute fallback.
  @internal
  Float32List? get cpuParticles => _cpuParticles;

  /// Deterministically packs [maxParticles] initial particle records for
  /// seeding the simulation (or unit testing without a GPU).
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

      final size = config.startSize + (config.endSize - config.startSize) * t;
      out[base + 12] = size;
      out[base + 13] = size;
      out[base + 14] = rng.nextDouble() * math.pi * 2.0;
      out[base + 15] = 0.0;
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
  /// returns null if not running on GPU compute or still loading.
  ComputeDispatch? buildStepDispatch(double dt) {
    if (_disposed) {
      throw StateError('GpuParticleSystem has been disposed.');
    }
    final buffer = _particleBuffer;
    if (buffer == null) return null;
    final pipeline = _resolvePipeline();
    if (pipeline == null) return null;
    final clampedDt = dt.clamp(0.0, 0.1);
    _elapsed += clampedDt;
    _frameIndex++;
    final uniforms = config.packUniforms(
      dt: clampedDt,
      time: _elapsed,
      count: maxParticles,
      frameSeed: (_frameIndex * 2654435761) & 0x00FFFFFF,
    );
    final groups = (maxParticles + workgroupSize - 1) ~/ workgroupSize;
    return ComputeDispatch(
      pipeline: pipeline,
      workgroupCountX: groups,
      storageBuffers: {'Particles': buffer},
      uniforms: {'ParticleSimInfo': uniforms},
    );
  }

  /// Advances the simulation by [dt] seconds on the active backend (submitting
  /// compute work directly when [usesGpuCompute] is true, or stepping the
  /// non-compute fallback otherwise). Called automatically by
  /// [GpuParticleEmitterComponent].
  @internal
  void stepEngine(double dt) {
    if (_disposed) return;
    if (_particleBuffer != null) {
      final job = buildStepDispatch(dt);
      if (job == null) return;
      final cmd = gpu.gpuContext.createCommandBuffer();
      final pass = gpu.createComputePass(cmd);
      final shader = job.pipeline.shader;
      pass.bindPipeline(job.pipeline);
      for (final entry in job.storageBuffers.entries) {
        pass.bindStorageBuffer(
          gpu.getStorageBufferSlot(shader, entry.key),
          entry.value.asBufferView(),
        );
      }
      for (final entry in job.uniforms.entries) {
        final view = uniformTransients.emplace(entry.value);
        pass.bindUniform(shader.cachedUniformSlot(entry.key), view);
      }
      pass.dispatch(job.workgroupCountX, 1, 1);
      pass.end();
      rendererSubmissions.submit(cmd);
      return;
    }
    _stepCpuFallback(dt);
  }

  void _stepCpuFallback(double dt) {
    final data = _cpuParticles;
    if (data == null) return;
    final clampedDt = dt.clamp(0.0, 0.1);
    _elapsed += clampedDt;
    _frameIndex++;
    final minLife = math.max(config.minLifetime, 1e-4);
    final maxLife = math.max(config.maxLifetime, minLife);
    final dragFactor = config.drag > 0.0
        ? math.exp(-config.drag * clampedDt)
        : 1.0;
    final turb = config.turbulenceStrength;
    final turbFreq = config.turbulenceFrequency;
    final turbT = _elapsed * config.turbulenceSpeed;
    final attr = config.attractorStrength;
    final ax = config.attractorPosition.x;
    final ay = config.attractorPosition.y;
    final az = config.attractorPosition.z;
    for (var i = 0; i < maxParticles; i++) {
      final base = i * 16;
      var px = data[base + 0];
      var py = data[base + 1];
      var pz = data[base + 2];
      var age = data[base + 3] + clampedDt;
      var vx = data[base + 4];
      var vy = data[base + 5];
      var vz = data[base + 6];
      var life = math.max(data[base + 7], 1e-4);
      var alive = true;
      if (age >= life) {
        if (config.respawn) {
          age = age % life;
          life = minLife + _rng.nextDouble() * (maxLife - minLife);
          px =
              config.emitterCenter.x +
              (_rng.nextDouble() * 2.0 - 1.0) * config.emitterHalfExtents.x;
          py =
              config.emitterCenter.y +
              (_rng.nextDouble() * 2.0 - 1.0) * config.emitterHalfExtents.y;
          pz =
              config.emitterCenter.z +
              (_rng.nextDouble() * 2.0 - 1.0) * config.emitterHalfExtents.z;
          vx =
              config.initialVelocity.x +
              (_rng.nextDouble() * 2.0 - 1.0) * config.velocitySpread;
          vy =
              config.initialVelocity.y +
              (_rng.nextDouble() * 2.0 - 1.0) * config.velocitySpread;
          vz =
              config.initialVelocity.z +
              (_rng.nextDouble() * 2.0 - 1.0) * config.velocitySpread;
        } else {
          age = life;
          vx = 0.0;
          vy = 0.0;
          vz = 0.0;
          alive = false;
        }
      } else {
        var accX = config.gravity.x;
        var accY = config.gravity.y;
        var accZ = config.gravity.z;
        if (turb > 0.0) {
          final qx = px * turbFreq + turbT * 0.37;
          final qy = py * turbFreq - turbT * 0.23;
          final qz = pz * turbFreq + turbT * 0.19;
          final aX = math.sin(qy * 1.7 + math.cos(qz * 1.3));
          final aY = math.sin(qz * 1.9 + math.cos(qx * 1.5));
          final aZ = math.sin(qx * 1.3 + math.cos(qy * 1.7));
          final bX = math.cos(qz * 2.3 - math.sin(qy * 2.1));
          final bY = math.cos(qx * 2.7 - math.sin(qz * 2.3));
          final bZ = math.cos(qy * 2.1 - math.sin(qx * 2.5));
          accX += (aX + bX * 0.5) * 0.6666667 * turb;
          accY += (aY + bY * 0.5) * 0.6666667 * turb;
          accZ += (aZ + bZ * 0.5) * 0.6666667 * turb;
        }
        if (attr != 0.0) {
          final dx = ax - px;
          final dy = ay - py;
          final dz = az - pz;
          final d2 = dx * dx + dy * dy + dz * dz + 0.05;
          final scale = attr / (d2 * math.sqrt(d2));
          accX += dx * scale;
          accY += dy * scale;
          accZ += dz * scale;
        }
        vx = (vx + accX * clampedDt) * dragFactor;
        vy = (vy + accY * clampedDt) * dragFactor;
        vz = (vz + accZ * clampedDt) * dragFactor;
        px += vx * clampedDt;
        py += vy * clampedDt;
        pz += vz * clampedDt;
      }
      final t = (age / life).clamp(0.0, 1.0);
      final size = alive
          ? config.startSize + (config.endSize - config.startSize) * t
          : 0.0;
      data[base + 0] = px;
      data[base + 1] = py;
      data[base + 2] = pz;
      data[base + 3] = age;
      data[base + 4] = vx;
      data[base + 5] = vy;
      data[base + 6] = vz;
      data[base + 7] = life;
      data[base + 8] =
          config.startColor.x + (config.endColor.x - config.startColor.x) * t;
      data[base + 9] =
          config.startColor.y + (config.endColor.y - config.startColor.y) * t;
      data[base + 10] =
          config.startColor.z + (config.endColor.z - config.startColor.z) * t;
      data[base + 11] =
          config.startColor.w + (config.endColor.w - config.startColor.w) * t;
      data[base + 12] = size;
      data[base + 13] = size;
      data[base + 14] +=
          (((i * 2654435761) & 0xFF) / 127.5 - 1.0) * 1.5 * clampedDt;
      data[base + 15] = 0.0;
    }
  }

  /// Dispatches one simulation step into [context] (no-op while loading or on
  /// non-compute fallback). Prefer attaching [GpuParticleEmitterComponent] so
  /// the scene drives stepping and rendering automatically.
  void step(RenderPassContext context, double dt) {
    final dispatch = buildStepDispatch(dt);
    if (dispatch != null) {
      context.dispatchComputeBatch([dispatch]);
    } else if (_cpuParticles != null) {
      _stepCpuFallback(dt);
    }
  }

  /// Releases the underlying GPU particle buffer.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _particleBuffer?.dispose();
    _particleBuffer = null;
    _cpuParticles = null;
  }
}
