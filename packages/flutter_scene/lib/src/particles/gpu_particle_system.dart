import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/src/base/foundation.dart';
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

  /// Packs this configuration and per-step timing into a freshly allocated
  /// 160-byte `ParticleSimInfo` std140 uniform block.
  ByteData packUniforms({
    required double dt,
    required double time,
    required int count,
    required int frameSeed,
  }) {
    final floats = Float32List(40);
    packUniformsInto(
      floats,
      dt: dt,
      time: time,
      count: count,
      frameSeed: frameSeed,
    );
    return ByteData.sublistView(floats);
  }

  /// Packs the uniform block into a caller-provided 40-float buffer without
  /// allocating.
  @internal
  void packUniformsInto(
    Float32List floats, {
    required double dt,
    required double time,
    required int count,
    required int frameSeed,
  }) {
    floats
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
  }
}

/// GPU-accelerated particle simulation driven automatically by
/// [GpuParticleEmitterComponent].
///
/// Uses compute shaders on Metal/Vulkan (Flutter 3.53+) and WebGPU, binding
/// the particle state directly as an instanced billboard vertex stream with
/// zero CPU readback. On backends without compute (WebGL2, GLES), or if the
/// compute shader bundle fails to load, falls back automatically to CPU
/// simulation written straight into the billboard stream so one API runs
/// everywhere.
/// {@category Particles}
// TODO(gpu-particles-fragment-pingpong): upgrade the CPU fallback on WebGL2
// and GLES to fragment-shader ping-pong over float textures so large particle
// counts stay GPU-resident there too.
class GpuParticleSystem {
  /// Creates a particle simulation of [maxParticles] items.
  ///
  /// The GPU compute vs CPU fallback backend is selected lazily on the first
  /// step so WebGPU initialization and asynchronous compute shader loading can
  /// complete (or fall back cleanly on failure) before allocating buffers.
  GpuParticleSystem({
    required this.maxParticles,
    GpuParticleConfig? config,
    int seed = 0,
    gpu.GpuComputePipeline? customPipeline,
  }) : config = config ?? GpuParticleConfig(),
       _seed = seed,
       _customPipeline = customPipeline,
       _rng = math.Random(seed) {
    if (maxParticles <= 0) {
      throw ArgumentError.value(
        maxParticles,
        'maxParticles',
        'must be positive',
      );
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

  final int _seed;
  final gpu.GpuComputePipeline? _customPipeline;
  final math.Random _rng;
  final Float32List _uniformScratch = Float32List(40);
  late final ByteData _uniformBytes = ByteData.sublistView(_uniformScratch);
  gpu.GpuComputePipeline? _builtinPipeline;
  StorageBuffer? _particleBuffer;
  gpu.BufferView? _cachedParticleView;
  ComputeDispatch? _cachedDispatch;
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

  /// Cached [gpu.BufferView] for [particleBuffer], avoiding per-frame
  /// allocations in [GpuParticleEmitterComponent].
  @internal
  gpu.BufferView? get particleBufferView => _cachedParticleView;

  /// Backing CPU particle array when running on the CPU fallback.
  @internal
  Float32List? get cpuParticles => _cpuParticles;

  /// Conservative local bounding box covering emitter extents plus worst-case
  /// ballistic travel, attractor pull, and particle radius, used by
  /// [GpuParticleEmitterComponent] on the GPU compute path where particle
  /// positions are not read back.
  @internal
  Aabb3 estimateLocalBounds() {
    final life = math.max(
      config.maxLifetime,
      math.max(config.minLifetime, 0.1),
    );
    final v0 = config.initialVelocity.length + config.velocitySpread;
    final g = config.gravity.length;
    final turb = config.turbulenceStrength;
    final attr = config.attractorStrength.abs();
    final maxSize = math.max(config.startSize.abs(), config.endSize.abs());
    final travel = v0 * life + 0.5 * (g + turb + attr) * life * life + maxSize;
    final hx = config.emitterHalfExtents.x.abs() + travel;
    final hy = config.emitterHalfExtents.y.abs() + travel;
    final hz = config.emitterHalfExtents.z.abs() + travel;
    var minX = config.emitterCenter.x - hx;
    var minY = config.emitterCenter.y - hy;
    var minZ = config.emitterCenter.z - hz;
    var maxX = config.emitterCenter.x + hx;
    var maxY = config.emitterCenter.y + hy;
    var maxZ = config.emitterCenter.z + hz;
    if (attr > 0.0) {
      final ax = config.attractorPosition.x;
      final ay = config.attractorPosition.y;
      final az = config.attractorPosition.z;
      final pad = maxSize + 0.5 * attr * life * life;
      if (ax - pad < minX) minX = ax - pad;
      if (ay - pad < minY) minY = ay - pad;
      if (az - pad < minZ) minZ = az - pad;
      if (ax + pad > maxX) maxX = ax + pad;
      if (ay + pad > maxY) maxY = ay + pad;
      if (az + pad > maxZ) maxZ = az + pad;
    }
    return Aabb3.minMax(Vector3(minX, minY, minZ), Vector3(maxX, maxY, maxZ));
  }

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

  void _switchToCpuFallback() {
    _particleBuffer?.dispose();
    _particleBuffer = null;
    _cachedParticleView = null;
    _cachedDispatch = null;
    _cpuParticles ??= packInitialParticles(
      maxParticles: maxParticles,
      config: config,
      seed: _seed,
    );
  }

  /// Resolves the compute pipeline lazily on first step, waiting until the GPU
  /// backend has initialized and falling back to CPU simulation only once the
  /// initialized backend reports no compute or the compute bundle fails.
  gpu.GpuComputePipeline? _resolveOrFallback() {
    if (_cpuParticles != null) return null;
    if (!gpu.isGpuBackendInitialized) return null;
    if (!gpu.supportsCompute) {
      _switchToCpuFallback();
      return null;
    }
    gpu.GpuComputePipeline? pipeline = _customPipeline ?? _builtinPipeline;
    if (pipeline == null) {
      if (EngineComputeShaders.failed) {
        _switchToCpuFallback();
        return null;
      }
      final lib = EngineComputeShaders.request();
      if (EngineComputeShaders.failed) {
        _switchToCpuFallback();
        return null;
      }
      final shader = lib?['GpuParticles'];
      if (shader == null) return null;
      pipeline = _builtinPipeline = gpu.createComputePipeline(shader);
    }
    if (_particleBuffer == null) {
      final initial = packInitialParticles(
        maxParticles: maxParticles,
        config: config,
        seed: _seed,
      );
      final buffer = _particleBuffer = StorageBuffer.fromData(
        initial,
        elementStride: strideInBytes,
      );
      _cachedParticleView = buffer.asBufferView();
      final groups = (maxParticles + workgroupSize - 1) ~/ workgroupSize;
      _cachedDispatch = ComputeDispatch(
        pipeline: pipeline,
        workgroupCountX: groups,
        storageBuffers: {'Particles': buffer},
        uniforms: {'ParticleSimInfo': _uniformBytes},
      );
    }
    return pipeline;
  }

  /// Builds (or updates) a reusable [ComputeDispatch] advancing the simulation
  /// by [dt] seconds, or returns null when running on the CPU fallback or while
  /// the compute shader bundle is still loading.
  ComputeDispatch? buildStepDispatch(double dt) {
    if (_disposed) {
      throw StateError('GpuParticleSystem has been disposed.');
    }
    final pipeline = _resolveOrFallback();
    if (pipeline == null) return null;
    final clampedDt = dt.clamp(0.0, 0.1);
    _elapsed += clampedDt;
    _frameIndex++;
    config.packUniformsInto(
      _uniformScratch,
      dt: clampedDt,
      time: _elapsed,
      count: maxParticles,
      frameSeed: (_frameIndex * 2654435761) & 0x00FFFFFF,
    );
    return _cachedDispatch;
  }

  /// Advances the simulation by [dt] seconds on the active backend (submitting
  /// compute work directly when GPU compute is active, or stepping the CPU
  /// fallback directly into [targetBillboardData] when provided). Called
  /// automatically by [GpuParticleEmitterComponent].
  @internal
  void stepEngine(double dt, {Float32List? targetBillboardData}) {
    if (_disposed) return;
    final job = buildStepDispatch(dt);
    if (job != null) {
      final cmd = gpu.gpuContext.createCommandBuffer();
      final pass = gpu.createComputePass(cmd);
      final shader = job.pipeline.shader;
      pass.bindPipeline(job.pipeline);
      pass.bindStorageBuffer(
        gpu.getStorageBufferSlot(shader, 'Particles'),
        _cachedParticleView!,
      );
      pass.bindUniform(
        shader.cachedUniformSlot('ParticleSimInfo'),
        uniformTransients.emplace(_uniformBytes),
      );
      pass.dispatch(job.workgroupCountX, 1, 1);
      pass.end();
      rendererSubmissions.submit(cmd);
      return;
    }
    if (_cpuParticles != null) {
      _stepCpuFallback(dt, targetBillboardData: targetBillboardData);
    }
  }

  void _stepCpuFallback(double dt, {Float32List? targetBillboardData}) {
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
      final r =
          config.startColor.x + (config.endColor.x - config.startColor.x) * t;
      final g =
          config.startColor.y + (config.endColor.y - config.startColor.y) * t;
      final b =
          config.startColor.z + (config.endColor.z - config.startColor.z) * t;
      final a =
          config.startColor.w + (config.endColor.w - config.startColor.w) * t;
      final rot =
          data[base + 14] +
          (((i * 2654435761) & 0xFF) / 127.5 - 1.0) * 1.5 * clampedDt;
      data[base + 0] = px;
      data[base + 1] = py;
      data[base + 2] = pz;
      data[base + 3] = age;
      data[base + 4] = vx;
      data[base + 5] = vy;
      data[base + 6] = vz;
      data[base + 7] = life;
      data[base + 8] = r;
      data[base + 9] = g;
      data[base + 10] = b;
      data[base + 11] = a;
      data[base + 12] = size;
      data[base + 13] = size;
      data[base + 14] = rot;
      data[base + 15] = 0.0;
      // Emplace directly into BillboardGeometry's 14-float instance buffer when
      // attached to a GpuParticleEmitterComponent, avoiding a second pass.
      if (targetBillboardData != null) {
        final o = i * 14;
        targetBillboardData[o + 0] = px;
        targetBillboardData[o + 1] = py;
        targetBillboardData[o + 2] = pz;
        targetBillboardData[o + 3] = size;
        targetBillboardData[o + 4] = size;
        targetBillboardData[o + 5] = rot;
        targetBillboardData[o + 6] = r;
        targetBillboardData[o + 7] = g;
        targetBillboardData[o + 8] = b;
        targetBillboardData[o + 9] = a;
        targetBillboardData[o + 10] = 0.0;
        targetBillboardData[o + 11] = vx;
        targetBillboardData[o + 12] = vy;
        targetBillboardData[o + 13] = vz;
      }
    }
  }

  /// Dispatches one simulation step into [context] (no-op while loading, or
  /// steps the CPU fallback when compute is unavailable). Prefer attaching
  /// [GpuParticleEmitterComponent] so the scene drives stepping and rendering
  /// automatically.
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
    _cachedParticleView = null;
    _cachedDispatch = null;
    _cpuParticles = null;
  }
}
