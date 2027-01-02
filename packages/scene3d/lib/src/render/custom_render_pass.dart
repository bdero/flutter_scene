import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_pass_compat.dart';
import 'package:scene_core/src/gpu/storage_buffer.dart';
import 'package:scene3d/src/material/blend_state.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/light.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/render/depth_prepass.dart';
import 'package:scene3d/src/render/object_filter.dart';
import 'package:scene3d/src/render/projection_params.dart';
import 'package:scene3d/src/render/render_graph.dart';
import 'package:scene3d/src/render/render_graph_capture.dart'
    show RenderGraphDebug;
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene3d/src/render/resolve_pass.dart';
import 'package:scene3d/src/render/scene_pass.dart';
import 'package:scene3d/src/render/shadow_pass.dart';
import 'package:scene3d/src/render/velocity_pass.dart'
    show kVelocityBlackboardKey;
import 'package:scene3d/src/shader_uniform_bindings.dart';
import 'package:scene3d/src/shaders.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/shadow_atlas_layout.dart';
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/render/viewport_camera.dart' show depthRasterOf;

/// Packs the `PostShadowInfo` std140 block a depth-aware custom pass reads
/// (exposed as [RenderPassContext.shadowInfo]) from the frame's [cascades],
/// the light's world-space travel [direction], its [color] premultiplied by
/// intensity, and where the cascades sit in the shadow [atlas]. Layout:
/// `mat4 light_space_matrix[4]` (world -> cascade clip), `vec4
/// cascade_splits` (view-space split distance per cascade), `vec4
/// light_direction` (xyz direction, w = cascade count), `vec4 light_color`,
/// `vec4 cascade_atlas` (see [RenderPassContext.shadowInfo]), whose w is
/// the light's [shadowStrength].
ByteData packPostShadowInfo(
  List<ShadowCascade> cascades,
  Vector3 direction,
  Vector3 color, {
  ShadowAtlasLayout? atlas,
  double shadowStrength = 1.0,
}) {
  final f = Float32List(80); // 4 mat4 + 4 vec4
  final count = cascades.length < 4 ? cascades.length : 4;
  for (var i = 0; i < count; i++) {
    f.setRange(i * 16, i * 16 + 16, cascades[i].lightSpaceMatrix.storage);
    f[64 + i] = cascades[i].splitDistance;
  }
  f[68] = direction.x;
  f[69] = direction.y;
  f[70] = direction.z;
  f[71] = count.toDouble();
  f[72] = color.x;
  f[73] = color.y;
  f[74] = color.z;
  if (atlas != null && atlas.cascadeColumns > 0) {
    final extent = atlas.cascadeUvExtent;
    f[76] = extent.x;
    f[77] = extent.y;
    f[78] = atlas.cascadeColumns.toDouble();
  }
  f[79] = shadowStrength.clamp(0.0, 1.0);
  return ByteData.sublistView(f);
}

/// Packs the `PostCameraPrevInfo` std140 block consumed by
/// `shaders/motion_vectors.glsl` (exposed as
/// [RenderPassContext.cameraPrevInfo]).
///
/// Layout: `mat4 current_to_previous_view_projection`, `vec4 projection_params`
/// (xy scale, z far, w near), `vec4 jitter_params` (xy current NDC, zw previous
/// NDC), and `vec4 projection_offset` (xy NDC axis offset, z 1 if orthographic,
/// w 1 when a velocity texture is bound).
ByteData packPostCameraPrevInfo({
  required Camera camera,
  required Size2D dimensions,
  required Matrix4 previousViewProjection,
  Vector2? currentJitterNdc,
  Vector2? previousJitterNdc,
  bool hasVelocityTexture = false,
}) {
  final f = Float32List(28); // 1 mat4 (16) + 3 vec4 (12)
  final forward = camera.forward.normalized();
  final right = forward.cross(camera.up)..normalize();
  final up = right.cross(forward)..normalize();
  final viewToWorld = Matrix4(
    right.x,
    right.y,
    right.z,
    0.0, //
    up.x,
    up.y,
    up.z,
    0.0, //
    forward.x,
    forward.y,
    forward.z,
    0.0, //
    camera.position.x,
    camera.position.y,
    camera.position.z,
    1.0,
  );
  final currentToPrev = previousViewProjection * viewToWorld;
  f.setRange(0, 16, currentToPrev.storage);
  if (dimensions.height > 0) {
    final projection = ProjectionParams.of(camera.projection, dimensions);
    f[16] = projection.scaleX;
    f[17] = projection.scaleY;
    f[18] = projection.far;
    f[19] = depthRasterOf(camera).near ?? projection.near;
    f[24] = projection.offsetX;
    f[25] = projection.offsetY;
    f[26] = projection.orthographicFlag;
  }
  if (currentJitterNdc != null) {
    f[20] = currentJitterNdc.x;
    f[21] = currentJitterNdc.y;
  }
  if (previousJitterNdc != null) {
    f[22] = previousJitterNdc.x;
    f[23] = previousJitterNdc.y;
  }
  f[27] = hasVelocityTexture ? 1.0 : 0.0;
  return ByteData.sublistView(f);
}

/// Downsample filter used when generating texture mipmaps.
/// {@category Rendering}
enum MipmapFilter {
  /// Standard 2x2 bilinear box filter.
  box,

  /// Wide 13-tap overlapping tent filter.
  tent13,

  /// Wide 13-tap overlapping tent filter with Karis inverse-luminance
  /// weighting on the first mip transition (`0 -> 1`) to suppress bright
  /// HDR outliers, followed by unweighted [tent13] on deeper mips.
  tent13Karis,
}

/// Whether a pass samples a texture of [format] with linear filtering when
/// the caller names no sampler. False for 32-bit float formats.
@visibleForTesting
bool passTextureFiltersLinearly(gpu.PixelFormat format) => switch (format) {
  gpu.PixelFormat.r32Float || gpu.PixelFormat.r32g32b32a32Float => false,
  _ => true,
};

/// Populates mip levels `1..levels - 1` of [texture] through pooled single-mip
/// staging targets so no pass ever reads and writes the same texture
/// simultaneously or triggers implicit LOD > 0 sampling against uninitialized
/// mip levels.
///
/// When [baseSource] is provided, it must be a single-mip texture matching
/// level 0 of [texture], letting callers skip the initial level-0 staging copy.
@internal
void generateTextureMipmaps(
  gpu.Texture texture,
  TransientTexturePool pool,
  TransientWriter transientsBuffer, {
  MipmapFilter filter = MipmapFilter.box,
  gpu.Texture? baseSource,
  int? mipCount,
  String debugPrefix = 'mipgen',
}) {
  final levels = math.min(
    mipCount ?? texture.mipLevelCount,
    texture.mipLevelCount,
  );
  if (levels <= 1) return;
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final copyShader = baseShaderLibrary['CopyFragment']!;
  final copyPipeline = resolvePipeline(vertexShader, copyShader);
  final gpu.Shader? downsampleShader = filter == MipmapFilter.box
      ? null
      : baseShaderLibrary['BloomDownsampleFragment']!;
  final gpu.RenderPipeline? downsamplePipeline = downsampleShader == null
      ? null
      : resolvePipeline(vertexShader, downsampleShader);
  final linearClamp = RenderPassContext._linearClamp;

  final cmd = gpu.gpuContext.createCommandBuffer();
  void encodeCopy(gpu.Texture src, gpu.Texture dst, {int mipLevel = 0}) {
    final pass = cmd.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: dst, mipLevel: mipLevel),
      ),
    );
    pass.bindPipeline(copyPipeline);
    pass.setColorBlendEnable(false);
    pass.setCullMode(gpu.CullMode.none);
    pass.setPrimitiveType(gpu.PrimitiveType.triangle);
    bindVertexBufferCompat(pass, RenderPassContext._quadView, 6);
    pass.bindTexture(
      copyShader.cachedUniformSlot('source_texture'),
      src,
      sampler: linearClamp,
    );
    drawCompat(pass, 6);
  }

  void encodeTent13(
    gpu.Texture src,
    gpu.Texture dst,
    int srcW,
    int srcH, {
    required bool karisWeight,
  }) {
    final pass = cmd.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: dst)),
    );
    pass.bindPipeline(downsamplePipeline!);
    pass.setColorBlendEnable(false);
    pass.setCullMode(gpu.CullMode.none);
    pass.setPrimitiveType(gpu.PrimitiveType.triangle);
    bindVertexBufferCompat(pass, RenderPassContext._quadView, 6);
    final info = Float32List(4)
      ..[0] = 1.0 / srcW
      ..[1] = 1.0 / srcH
      ..[2] = 0.0
      ..[3] = karisWeight ? 1.0 : 0.0;
    pass.bindUniform(
      downsampleShader!.cachedUniformSlot('BloomFilterInfo'),
      transientsBuffer.emplace(ByteData.sublistView(info)),
    );
    pass.bindTexture(
      downsampleShader.cachedUniformSlot('source'),
      src,
      sampler: linearClamp,
    );
    drawCompat(pass, 6);
  }

  var srcWidth = math.max(1, texture.width);
  var srcHeight = math.max(1, texture.height);
  var ownsSrcTexture = false;
  late gpu.Texture srcTexture;
  if (baseSource != null) {
    srcTexture = baseSource;
  } else {
    // Copy base mip 0 at 1:1 into a single-mip staging target so level 1's
    // downsample never computes implicit LOD 1 against uninitialized mip
    // levels of [texture].
    srcTexture = pool.acquireScoped(
      TransientTextureDescriptor.color(
        width: srcWidth,
        height: srcHeight,
        format: texture.format,
        debugName: '${debugPrefix}_stage_0',
      ),
    );
    ownsSrcTexture = true;
    encodeCopy(texture, srcTexture);
  }

  for (var level = 1; level < levels; level++) {
    final dstWidth = math.max(1, srcWidth >> 1);
    final dstHeight = math.max(1, srcHeight >> 1);
    final staged = pool.acquireScoped(
      TransientTextureDescriptor.color(
        width: dstWidth,
        height: dstHeight,
        format: texture.format,
        debugName: '${debugPrefix}_stage_$level',
      ),
    );
    if (filter == MipmapFilter.box) {
      encodeCopy(srcTexture, staged);
    } else {
      encodeTent13(
        srcTexture,
        staged,
        srcWidth,
        srcHeight,
        karisWeight: filter == MipmapFilter.tent13Karis && level == 1,
      );
    }
    if (ownsSrcTexture) {
      pool.releaseScoped(srcTexture);
    }
    encodeCopy(staged, texture, mipLevel: level);

    srcTexture = staged;
    ownsSrcTexture = true;
    srcWidth = dstWidth;
    srcHeight = dstHeight;
  }
  if (ownsSrcTexture) {
    pool.releaseScoped(srcTexture);
  }
  rendererSubmissions.submit(cmd);
}

/// One sub-frame sample produced by
/// [RenderPassContext.drawLitSceneSubframes].
///
/// [color] is the linear HDR scene color (RGBA16F) and [depth] is linear
/// view-space depth in world units (R32F), the same value
/// [RenderPassContext.sceneDepthLinear] carries for the main view. Both are
/// transient targets valid while [RenderPassContext.drawLitSceneSubframes]
/// calls `onSample`.
/// {@category Rendering}
class LitSceneSample {
  /// Creates a sub-frame sample description handed to a custom pass.
  const LitSceneSample({
    required this.index,
    required this.time,
    required this.color,
    required this.depth,
  });

  /// Zero-based index into the requested sample times.
  final int index;

  /// The sample time passed to the prepare callback and the material time.
  final double time;

  /// The sample's linear HDR scene color.
  final gpu.Texture color;

  /// The sample's linear view-space depth in world units.
  final gpu.Texture depth;
}

/// Depth attachment policy for [RenderPassContext.drawLitScene].
/// {@category Rendering}
enum SubSceneDepthMode {
  /// Allocate and clear a fresh depth buffer for the sub-scene pass.
  clear,

  /// Reuse the main view's depth buffer when available (falling back to
  /// [clear] if the view has no stored prepass depth).
  loadSceneDepth,

  /// Render without a depth attachment.
  none,
}

/// Describes one compute shader dispatch inside a [RenderPassContext] compute
/// pass (`dispatchCompute` or `dispatchComputeBatch`).
/// {@category Rendering}
class ComputeDispatch {
  /// Creates a compute dispatch descriptor.
  const ComputeDispatch({
    required this.pipeline,
    this.workgroupCountX = 1,
    this.workgroupCountY = 1,
    this.workgroupCountZ = 1,
    this.indirectBuffer,
    this.indirectOffsetInBytes = 0,
    this.fallbackWorkgroupCount,
    this.storageBuffers = const {},
    this.uniforms = const {},
    this.textures = const {},
    this.storageTextures = const {},
    this.samplers = const {},
  }) : assert(
         indirectBuffer == null || fallbackWorkgroupCount != null,
         'ComputeDispatch.fallbackWorkgroupCount is required whenever '
         'indirectBuffer is set.',
       );

  /// The compiled compute pipeline to run.
  final gpu.GpuComputePipeline pipeline;

  /// Number of workgroups along X, Y, and Z when [indirectBuffer] is null.
  final int workgroupCountX;
  final int workgroupCountY;
  final int workgroupCountZ;

  /// Optional GPU buffer holding a 12-byte `DispatchIndirectArgs` record at
  /// [indirectOffsetInBytes].
  ///
  /// On backends where `gpu.supportsIndirectDispatch` is false (Metal/Vulkan),
  /// the engine emulates indirect dispatch without CPU readback by dispatching
  /// [fallbackWorkgroupCount] directly (required on those backends and clamped
  /// to `gpu.computeLimits.maxWorkgroupCount`). Compute kernels using
  /// [indirectBuffer] must bind the args buffer and early-out when any
  /// component of `gl_WorkGroupID` is `>=` the stored count so one kernel runs
  /// unchanged across every compute backend.
  final StorageBuffer? indirectBuffer;

  /// Byte offset into [indirectBuffer] (must be 4-byte aligned).
  final int indirectOffsetInBytes;

  /// Explicit upper-bound `(x, y, z)` workgroup capacity dispatched directly
  /// on backends where `gpu.supportsIndirectDispatch` is false. Required when
  /// [indirectBuffer] is set on such backends; clamped to
  /// `gpu.computeLimits.maxWorkgroupCount`.
  final (int, int, int)? fallbackWorkgroupCount;

  /// Storage buffer bindings keyed by shader block name.
  final Map<String, StorageBuffer> storageBuffers;

  /// Uniform block bindings keyed by shader uniform struct name.
  final Map<String, ByteData> uniforms;

  /// Sampled texture bindings keyed by shader texture name.
  final Map<String, gpu.Texture> textures;

  /// Writable storage texture bindings (`image2D`/`image3D`) keyed by shader
  /// name, with optional target mip level.
  final Map<String, ({gpu.Texture texture, int mipLevel})> storageTextures;

  /// Optional sampler overrides for entries in [textures].
  final Map<String, gpu.SamplerOptions> samplers;
}

/// A persistent ping-pong texture pair managed per view for a
/// [CustomRenderPass].
///
/// Sample [previous] to read last frame's written result and write this
/// frame's result into [current]. On the first frame (or immediately after a
/// resize or format change), [valid] is `false` so shaders can initialize
/// cleanly instead of reading undefined history.
/// {@category Rendering}
class RenderHistoryTarget {
  /// Creates a history handle referencing the [previous] and [current]
  /// textures and whether [previous] holds valid data from a prior frame.
  const RenderHistoryTarget({
    required this.previous,
    required this.current,
    required this.valid,
  });

  /// The texture written by the previous frame.
  final gpu.Texture previous;

  /// The texture to write during the current frame.
  final gpu.Texture current;

  /// Whether [previous] contains valid pixels from an earlier frame.
  final bool valid;
}

class _HistoryEntry {
  _HistoryEntry({
    required this.a,
    required this.b,
    required this.width,
    required this.height,
    required this.format,
  });

  final gpu.Texture a;
  final gpu.Texture b;
  final int width;
  final int height;
  final gpu.PixelFormat format;
  bool flip = false;
  bool valid = false;
  bool touchedThisFrame = false;
  int lastTouchedFrame = 0;

  RenderHistoryTarget get handle => RenderHistoryTarget(
    previous: flip ? b : a,
    current: flip ? a : b,
    valid: valid,
  );

  void release() {
    gpu.gpuHost.releaseTexture(a);
    gpu.gpuHost.releaseTexture(b);
  }
}

/// Per-view persistent ping-pong texture store backing
/// [RenderPassContext.getHistoryTarget].
@internal
class CustomHistoryStore {
  final Map<String, _HistoryEntry> _entries = {};
  int _frame = 0;

  /// Whether any persistent history textures are currently allocated.
  bool get isNotEmpty => _entries.isNotEmpty;

  /// Acquires or reallocates the ping-pong pair keyed by [key].
  RenderHistoryTarget acquire(
    String key, {
    required int width,
    required int height,
    required gpu.PixelFormat format,
  }) {
    var entry = _entries[key];
    if (entry == null ||
        entry.width != width ||
        entry.height != height ||
        entry.format != format) {
      entry?.release();
      final a = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        width,
        height,
        format: format,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      );
      final b = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        width,
        height,
        format: format,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      );
      entry = _HistoryEntry(
        a: a,
        b: b,
        width: width,
        height: height,
        format: format,
      );
      _entries[key] = entry;
    }
    entry.touchedThisFrame = true;
    entry.lastTouchedFrame = _frame;
    return entry.handle;
  }

  /// Swaps read/write sides for every entry touched this frame and prunes
  /// entries left unused for more than [_kIdlePruneFrames] frames (such as
  /// removed passes, without thrashing time-sliced or toggled passes).
  static const int _kIdlePruneFrames = 60;

  void advanceFrame() {
    List<String>? staleKeys;
    for (final MapEntry(:key, value: entry) in _entries.entries) {
      if (entry.touchedThisFrame) {
        entry.touchedThisFrame = false;
        entry.flip = !entry.flip;
        entry.valid = true;
      } else if (_frame - entry.lastTouchedFrame >= _kIdlePruneFrames) {
        (staleKeys ??= []).add(key);
      }
    }
    if (staleKeys != null) {
      for (final key in staleKeys) {
        _entries.remove(key)?.release();
      }
    }
    _frame++;
  }

  /// Releases all held history textures.
  void dispose() {
    for (final entry in _entries.values) {
      entry.release();
    }
    _entries.clear();
  }
}

/// Callback supplied by `Scene` so [RenderPassContext.drawLitScene] renders
/// with the active view's lighting, shadows, environment, and fog.
@internal
typedef SubSceneRenderer =
    void Function({
      required RenderGraphContext graphContext,
      required gpu.Texture target,
      required Camera camera,
      required Size2D dimensions,
      required int layerMask,
      Set<Node>? excludeNodes,
      Vector4? clearColor,
      required SubSceneDepthMode depthMode,
      required bool includeSkybox,
      required bool enableMsaa,
    });

/// Callback supplied by `Scene` so [RenderPassContext.drawLitSceneSubframes]
/// renders sub-frame samples with the active view's lighting, shadows,
/// environment, and fog.
@internal
typedef SubframeSceneRenderer =
    void Function({
      required RenderGraphContext graphContext,
      required List<double> times,
      required void Function(double time) prepare,
      required void Function(LitSceneSample sample) onSample,
      required gpu.Texture colorTarget,
      required gpu.Texture depthTarget,
      required Camera camera,
      required Size2D dimensions,
      required int layerMask,
      Set<Node>? excludeNodes,
      required Vector4? clearColor,
      required bool includeViewBackground,
      required bool includeSkybox,
      required bool enableMsaa,
    });

/// A named anchor point in the built-in render pipeline where a
/// [CustomRenderPass] runs. Ordering within one stage follows the order the
/// passes were added.
///
/// The stages are coarse and stable, so a custom pass keeps working as the
/// internal pipeline evolves. [beforeScene] runs before anything of the view
/// is drawn and has no color to work on; [afterScene] and
/// [beforeToneMapping] operate on the linear HDR scene color (before tone
/// mapping); the last two operate on the display-referred image (after the
/// resolve/tone-mapping pass).
/// {@category Rendering}
enum RenderStage {
  /// Before anything of the view is drawn (its shadows, depth prepass and
  /// scene), with this frame's camera, for output the same frame's draws
  /// read, such as a [RenderPassContext.drawObjects] mask a material samples.
  ///
  /// There is no color chain, so [RenderPassContext.currentColor] and
  /// [RenderPassContext.applyShader] without an explicit target throw here,
  /// and the pass's [CustomRenderPass.inputs] are not produced for it.
  beforeScene,

  /// Right after the scene is drawn (opaque and transparent), on the linear
  /// HDR scene color, before depth of field and bloom.
  afterScene,

  /// On the linear HDR scene color right after depth of field and before
  /// temporal anti-aliasing and bloom, for crisp post-DoF overlays (sparks,
  /// fireflies, atmospheric particles) that still feed into bloom.
  afterDepthOfField,

  /// On the linear HDR scene color just before tone mapping, after bloom
  /// and HDR custom effects.
  beforeToneMapping,

  /// On the display-referred image right after tone mapping, before
  /// anti-aliasing.
  afterToneMapping,

  /// At the very end, after anti-aliasing and display-referred custom
  /// effects (the overlay slot the built-in selection outline uses).
  afterAntiAliasing,
}

/// An engine geometry buffer a [CustomRenderPass] can request through
/// [CustomRenderPass.inputs]. Declaring one makes the engine produce it this
/// frame and exposes it on the [RenderPassContext], so a pass can read the
/// scene's geometry (depth, normals, shadows, motion vectors), not just its
/// color. Together they turn the custom-pass API into a general depth/shadow-
/// aware post-process system (contact shadows, custom occlusion, volumetrics,
/// temporal effects, and so on).
/// {@category Rendering}
enum RenderInput {
  /// The linear (view-space) depth buffer, on
  /// [RenderPassContext.sceneDepthLinear]. Reconstruct positions with
  /// [RenderPassContext.cameraInfo]. It holds the nearest visible surface,
  /// including translucent materials that write depth.
  depth,

  /// View-space normals, octahedral-packed into the green/blue channels of the
  /// same buffer as [depth] (which this implies).
  normals,

  /// The directional light's cascaded shadow map, on
  /// [RenderPassContext.shadowMap], with [RenderPassContext.shadowInfo] for its
  /// cascade transforms. Null unless the scene has a shadow-casting directional
  /// light.
  shadowMap,

  /// The accumulated scene color behind the current material draw. Declared by
  /// materials (see `Material.sceneInputs`) so a translucent surface can
  /// sample what is behind it (refraction, absorption). Requesting it splits
  /// the scene pass around each screen-reading layer, so it costs nothing when
  /// unused.
  /// Custom render passes read the finished scene color from their pass
  /// texture instead and should not request this.
  opaqueSceneColor,

  /// A roughness-filtered atlas of the accumulated scene color behind the
  /// current material draw. Materials use it for rough refraction. This
  /// implies [opaqueSceneColor] capture and is produced only when requested.
  filteredSceneColor,

  /// The screen-space object velocity buffer, on
  /// [RenderPassContext.velocityTexture], paired with
  /// [RenderPassContext.cameraPrevInfo] and `shaders/motion_vectors.glsl` for
  /// full camera + dynamic-object motion reprojection even when TAA is off.
  /// Implies [depth].
  ///
  /// Covers moving nodes, skinned meshes, and what an unskinned `.fmat`
  /// material's `vertex { }` hook moves through its parameters (on a node
  /// that stands still too), whatever the TAA settings say. A hook on a
  /// skinned or instanced mesh reports only the bone or node motion.
  velocity,
}

/// A user-supplied render pass inserted into the built-in pipeline at a
/// named [stage]. Add one with `Scene.addRenderPass`.
///
/// A pass composes engine-driven primitives on the [RenderPassContext]:
/// [RenderPassContext.createTransientTarget] and
/// [RenderPassContext.getHistoryTarget] for intermediate and persistent
/// targets, [RenderPassContext.drawObjects] and
/// [RenderPassContext.drawLitScene] for filtered scene draws,
/// [RenderPassContext.generateMipmaps] for mip pyramids, and
/// [RenderPassContext.applyShader] for single-target or MRT full-screen
/// passes.
/// {@category Rendering}
abstract class CustomRenderPass {
  static int _nextPassId = 1;

  /// Stable identity used to key persistent history targets across enable/order
  /// changes.
  @internal
  final int internalId = _nextPassId++;

  /// A short human-readable name, used for debugging.
  String get name;

  /// Where in the pipeline this pass runs.
  RenderStage get stage;

  /// The engine geometry buffers this pass reads, beyond the always-available
  /// scene color. Declaring one makes the engine produce it this frame and
  /// exposes it on the [RenderPassContext]. Empty by default (color only).
  Set<RenderInput> get inputs => const {};

  /// Whether this pass runs. A disabled pass is skipped entirely (it never
  /// consumes a buffer), so toggling it does not disturb the rest of the
  /// chain.
  bool enabled = true;

  /// Records this pass's work for one frame using [context].
  void execute(RenderPassContext context);
}

/// The frame context handed to [CustomRenderPass.execute].
///
/// A friendlier facade over the internal render graph. It exposes the
/// standard pipeline buffers as read-only [gpu.Texture] handles, transient and
/// persistent history targets, object/sub-scene draws, mipmap generation, and
/// full-screen or MRT shader passes ([applyShader]). The engine owns all GPU
/// orchestration; a pass never creates command buffers or pipelines itself.
/// It is created by the engine; do not construct one.
/// {@category Rendering}
class RenderPassContext {
  RenderPassContext._(
    this._context,
    this.stage,
    this.camera,
    this.dimensions,
    this._destination,
    this._renderScene,
    this._viewLayerMask,
    this._passKey,
    this._time, {
    this.primaryView = false,
    Matrix4? previousViewProjection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
    CustomHistoryStore? historyStore,
    SubSceneRenderer? subSceneRenderer,
    SubframeSceneRenderer? subframeSceneRenderer,
  }) : _previousViewProjection = previousViewProjection,
       _currentJitterNdc = currentJitterNdc,
       _previousJitterNdc = previousJitterNdc,
       _historyStore = historyStore,
       _subSceneRenderer = subSceneRenderer,
       _subframeSceneRenderer = subframeSceneRenderer;

  final RenderGraphContext _context;

  /// The stage this pass was registered for.
  final RenderStage stage;

  /// The camera the current view is rendered with.
  final Camera camera;

  /// The render-target size in physical pixels.
  final Size2D dimensions;

  /// Whether this pass draws for a screen view's camera, as mesh draw
  /// selectors see it. False for texture views and reflection captures.
  final bool primaryView;

  // Null at [RenderStage.beforeScene], which has no color chain.
  final gpu.Texture? _destination;
  final RenderScene _renderScene;
  final int _viewLayerMask;
  final String _passKey;
  final double _time;
  final Matrix4? _previousViewProjection;
  final Vector2? _currentJitterNdc;
  final Vector2? _previousJitterNdc;
  final CustomHistoryStore? _historyStore;
  final SubSceneRenderer? _subSceneRenderer;
  final SubframeSceneRenderer? _subframeSceneRenderer;
  bool _wrote = false;
  int _drawCounter = 0;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;

  static final gpu.DeviceBuffer _quadBuffer = gpu.gpuContext
      .createDeviceBufferWithCopy(
        ByteData.sublistView(
          Float32List.fromList(<double>[
            -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
            -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
          ]),
        ),
      );
  static final gpu.BufferView _quadView = gpu.BufferView(
    _quadBuffer,
    offsetInBytes: 0,
    lengthInBytes: 6 * 2 * 4,
  );

  static final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  // Many devices cannot filter 32-bit float textures, and the ones the
  // engine hands out hold depth, which must not blend across an edge.
  static gpu.SamplerOptions _defaultSampler(gpu.Texture texture) =>
      passTextureFiltersLinearly(texture.format) ? _linearClamp : _nearestClamp;

  /// The linear HDR scene color. Available at every stage (at the
  /// display-referred stages it is the pre-tone-mapped color), so a custom
  /// pass can reach back to the HDR image.
  gpu.Texture get sceneColorHdr =>
      _context.blackboard.require<gpu.Texture>(kSceneColorBlackboardKey);

  /// The current display-referred image (after tone mapping). Throws if read
  /// at the [RenderStage.afterScene] / [RenderStage.beforeToneMapping]
  /// stages (it does not exist yet); use [sceneColorHdr] there.
  gpu.Texture get displayColor =>
      _context.blackboard.require<gpu.Texture>(kDisplayColorBlackboardKey);

  /// The linear (view-space) depth buffer: planar view-space depth (world
  /// units) in the red channel, with the octahedral-packed view-space normal in
  /// green/blue when [RenderInput.normals] was requested. Non-null when the pass
  /// declared [RenderInput.depth] (or [RenderInput.normals] or
  /// [RenderInput.velocity]); also present when ambient occlusion or
  /// reflections ran. Its format is `r32Float` when the prepass wrote no
  /// normals, and `r32g32b32a32Float` when it did.
  gpu.Texture? get sceneDepthLinear =>
      _context.blackboard.get<gpu.Texture>(kLinearDepthBlackboardKey);

  /// The screen-space object velocity buffer. Non-null on every frame for a
  /// pass that declared [RenderInput.velocity], cleared to no motion when
  /// nothing moved. Otherwise present only when TAA with object motion wrote
  /// it this frame.
  /// Channels: RG dynamic object UV delta (`current_uv - prev_uv`), B mask
  /// (`> 0.5` for moving objects). Combine with [cameraPrevInfo] via
  /// `shaders/motion_vectors.glsl`.
  gpu.Texture? get velocityTexture =>
      _context.blackboard.get<gpu.Texture>(kVelocityBlackboardKey);

  /// The unjittered view-projection matrix from the previous frame for this
  /// view, or null on the first frame.
  Matrix4? get previousViewProjection => _previousViewProjection;

  /// Packed `PostCameraPrevInfo` std140 uniform block for
  /// `shaders/motion_vectors.glsl`. On the first frame, falls back to the
  /// current view-projection so camera motion evaluates to zero.
  ByteData get cameraPrevInfo => packPostCameraPrevInfo(
    camera: camera,
    dimensions: dimensions,
    previousViewProjection:
        _previousViewProjection ?? camera.getViewTransform(dimensions),
    currentJitterNdc: _currentJitterNdc,
    previousJitterNdc: _previousJitterNdc,
    hasVelocityTexture: velocityTexture != null,
  );

  /// The shared shadow atlas (square tiles, window-space depth in the red
  /// channel, stored top-down): the directional cascades in a grid at its
  /// top-left corner (see [shadowInfo]), one tile per casting spot (see
  /// [spotShadows]), and the point lights' cube faces. Non-null when the pass
  /// declared [RenderInput.shadowMap] and a light cast this frame. Pair with
  /// [shadowInfo] for the cascades.
  gpu.Texture? get shadowMap =>
      _context.blackboard.get<gpu.Texture>(kShadowMapBlackboardKey);

  /// The spot shadows' place in [shadowMap] (their matrices and tiles), or
  /// null when no spot cast this frame. Spot tiles share the atlas with the
  /// directional cascades, so a pass that samples spot shadows declares
  /// [RenderInput.shadowMap] and reads the atlas from [shadowMap].
  SpotShadowInfo? get spotShadows =>
      _context.blackboard.get<SpotShadowInfo>(kSpotShadowInfoBlackboardKey);

  /// The packed `PostShadowInfo` std140 uniform block matching [shadowMap]:
  /// four `mat4` world->cascade-clip matrices, a `vec4` of the cascades'
  /// view-space split distances, a `vec4` light direction (xyz world travel
  /// direction, w = cascade count), a `vec4` light color (rgb, premultiplied
  /// by intensity), and a `vec4` cascade atlas placement: xy one cascade
  /// tile's extent in atlas UV and z the cascades per row, so cascade `i` with
  /// tile UV `uv` samples `(vec2(i % z, i / z) + vec2(uv.x, 1.0 - uv.y)) * xy`.
  /// Its w is the light's `DirectionalLight.shadowStrength`, which a pass
  /// fades its shadowing by.
  /// Bind it under a `PostShadowInfo` block via
  /// [applyShader]'s `uniforms`. Null when [shadowMap] is null.
  ByteData? get shadowInfo =>
      _context.blackboard.get<ByteData>(kShadowUniformBlackboardKey);

  /// A packed `PostCameraInfo` std140 uniform block for reconstructing world
  /// positions from [sceneDepthLinear], for any camera projection. Layout:
  ///
  /// * `vec4 projection`: xy the view-space extent per unit of NDC (the half-fov
  ///   tangents for perspective, the half width and height for orthographic),
  ///   z near, w far. The near is the plane the frame clips at, which a view
  ///   fits to its visible content.
  /// * `vec4 camera_right`, `vec4 camera_up`, `vec4 camera_forward`: the camera
  ///   basis in xyz, matching the depth prepass's view space (the eye at the
  ///   origin looking down +forward). `camera_right.w` and `camera_up.w` are the
  ///   NDC position of the view axis (zero unless off-center), and
  ///   `camera_forward.w` is 1 for an orthographic camera and 0 for perspective.
  /// * `vec4 camera_position`: the eye in xyz.
  ///
  /// `#include <view_projection.glsl>` and reconstruct with
  /// `ViewPositionFromUv(uv, depth, projection.xy, offset)`, where `offset` is
  /// `vec3(camera_right.w, camera_up.w, camera_forward.w)`, then
  /// `world = position + right * view.x + up * view.y + forward * view.z`. Bind
  /// it under a `PostCameraInfo` block via [applyShader]'s `uniforms`.
  ByteData get cameraInfo {
    final f = Float32List(20); // 5 vec4
    if (dimensions.height > 0) {
      final projection = ProjectionParams.of(camera.projection, dimensions);
      f[0] = projection.scaleX;
      f[1] = projection.scaleY;
      f[2] = depthRasterOf(camera).near ?? projection.near;
      f[3] = projection.far;
      f[7] = projection.offsetX;
      f[11] = projection.offsetY;
      f[15] = projection.orthographicFlag;
    }
    // The same view basis the depth prepass encodes against (eye at origin
    // looking down +forward), so a reconstructed view point maps to world.
    final forward = camera.forward.normalized();
    final right = forward.cross(camera.up)..normalize();
    final up = right.cross(forward)..normalize();
    f[4] = right.x;
    f[5] = right.y;
    f[6] = right.z;
    f[8] = up.x;
    f[9] = up.y;
    f[10] = up.z;
    f[12] = forward.x;
    f[13] = forward.y;
    f[14] = forward.z;
    f[16] = camera.position.x;
    f[17] = camera.position.y;
    f[18] = camera.position.z;
    return ByteData.sublistView(f);
  }

  // Whether this stage operates on the HDR scene color or the display image.
  Object get _chainKey => switch (stage) {
    RenderStage.beforeScene => throw StateError(
      'A RenderStage.beforeScene pass has no color chain: nothing of the '
      'view is drawn yet.',
    ),
    RenderStage.afterScene ||
    RenderStage.afterDepthOfField ||
    RenderStage.beforeToneMapping => kSceneColorBlackboardKey,
    RenderStage.afterToneMapping ||
    RenderStage.afterAntiAliasing => kDisplayColorBlackboardKey,
  };

  /// The current color for this stage's chain (HDR at the HDR stages, the
  /// display image at the display stages). [applyShader] binds this as
  /// `input_color` automatically when advancing the chain; this getter is for
  /// sampling it explicitly.
  gpu.Texture get currentColor =>
      _context.blackboard.require<gpu.Texture>(_chainKey);

  /// A raw pipeline texture by blackboard [key] (`ssao_texture`,
  /// `bloom_texture`, `selection_mask`, ...), for debug visualization
  /// overlays. Null when the frame did not produce it, or unless the host
  /// opted into render-graph debugging (`Scene.debugAllowRenderGraphCapture`);
  /// the named getters above remain the supported surface for real effects.
  gpu.Texture? debugBlackboardTexture(String key) {
    if (!RenderGraphDebug.enabled) return null;
    return _context.blackboard.get<gpu.Texture>(key);
  }

  /// Acquires a pooled transient render target for this frame, scaled from the
  /// view's [dimensions] by [scale] (default `1.0`).
  ///
  /// Calling with distinct [name]s returns distinct live targets within the
  /// same frame so a pass can chain multiple shader steps or write MRT
  /// attachments. Set [mipLevelCount] > `1` (clamped to the texture's maximum
  /// mip count) to render into mip levels or call [generateMipmaps]. [minSize]
  /// is the smallest width or height the target may take (default `1`); pass
  /// `2` for a glow pyramid that must not collapse a level to 1 px.
  gpu.Texture createTransientTarget(
    String name, {
    RenderTargetFormat format = RenderTargetFormat.rgba16Float,
    double scale = 1.0,
    int mipLevelCount = 1,
    int minSize = 1,
  }) {
    assert(scale.isFinite && scale > 0.0, 'scale must be positive and finite');
    assert(minSize >= 1, 'minSize must be at least 1');
    final width = scaledResolutionDimension(
      dimensions.width.toInt(),
      scale,
      minSize: minSize,
    );
    final height = scaledResolutionDimension(
      dimensions.height.toInt(),
      scale,
      minSize: minSize,
    );
    final maxMips = maxMipLevelCount(width, height);
    final clampedMips = mipLevelCount.clamp(1, maxMips);
    return _context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: resolveRenderTargetFormat(format),
        mipLevelCount: clampedMips,
        debugName: 'custom_target_${_passKey}_$name',
      ),
    );
  }

  /// Acquires a persistent per-view ping-pong history pair keyed by [name].
  ///
  /// Read last frame's output from [RenderHistoryTarget.previous] (guarded by
  /// [RenderHistoryTarget.valid]) and write this frame's result to
  /// [RenderHistoryTarget.current]. Resizing the view or changing [format],
  /// [scale], or [minSize] reallocates the pair and sets
  /// [RenderHistoryTarget.valid] to `false` for one frame. [minSize] is the
  /// smallest width or height the target may take (default `1`).
  RenderHistoryTarget getHistoryTarget(
    String name, {
    RenderTargetFormat format = RenderTargetFormat.rgba16Float,
    double scale = 1.0,
    int minSize = 1,
  }) {
    assert(scale.isFinite && scale > 0.0, 'scale must be positive and finite');
    assert(minSize >= 1, 'minSize must be at least 1');
    final store = _historyStore;
    if (store == null) {
      throw StateError(
        'Persistent history targets are unavailable in this render context.',
      );
    }
    final width = scaledResolutionDimension(
      dimensions.width.toInt(),
      scale,
      minSize: minSize,
    );
    final height = scaledResolutionDimension(
      dimensions.height.toInt(),
      scale,
      minSize: minSize,
    );
    return store.acquire(
      '${_passKey}_$name',
      width: width,
      height: height,
      format: resolveRenderTargetFormat(format),
    );
  }

  /// Generates mip levels `1..texture.mipLevelCount - 1` of [texture] using
  /// [filter] (default [MipmapFilter.box]). No-op when
  /// `texture.mipLevelCount <= 1`.
  void generateMipmaps(
    gpu.Texture texture, {
    MipmapFilter filter = MipmapFilter.box,
  }) {
    _context.flushCommandBuffer();
    generateTextureMipmaps(
      texture,
      _context.texturePool,
      _context.transientsBuffer,
      filter: filter,
      debugPrefix: 'custom_mip_${_passKey}_${_drawCounter++}',
    );
  }

  /// Draws a filtered set of the scene's geometry flat into a returned mask
  /// texture, each object filled with a color (coverage in alpha), with its
  /// own cleared depth so the objects self-occlude but are not occluded by
  /// the rest of the scene (an x-ray silhouette). The building block for
  /// masks, outlines, and highlights; sample the result in [applyShader].
  ///
  /// [filter] selects which nodes draw. [colorOf] gives a per-node color
  /// (linear RGBA); when null every object uses [color] (default opaque
  /// white). The mask is view-sized and valid for the rest of the frame.
  gpu.Texture drawObjects({
    NodeFilter filter = const NodeFilter.all(),
    Vector4? color,
    Vector4 Function(Object node)? colorOf,
    Vector4? clearColor,
  }) {
    final width = dimensions.width.toInt();
    final height = dimensions.height.toInt();
    final index = _drawCounter++;
    final mask = _context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: _destination?.format ?? gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'custom_mask_${_passKey}_$index',
      ),
    );
    final depth = _context.texturePool.acquire(
      TransientTextureDescriptor.depth(
        width: width,
        height: height,
        format: gpu.gpuContext.defaultDepthStencilFormat,
        debugName: 'custom_mask_depth_${_passKey}_$index',
      ),
    );
    final fill = color ?? Vector4(1, 1, 1, 1);
    renderObjectMask(
      target: mask,
      depth: depth,
      clearColor: clearColor ?? Vector4.zero(),
      cameraTransform: camera.getViewTransform(dimensions),
      cameraPosition: camera.position,
      renderScene: _renderScene,
      transientsBuffer: _context.transientsBuffer,
      layerMask: _viewLayerMask,
      filter: filter,
      colorOf: colorOf == null
          ? (_) => fill
          : (item) {
              final node = item.sourceNode;
              return node == null ? fill : colorOf(node);
            },
      primaryView: primaryView,
    );
    return mask;
  }

  /// Renders a full lit sub-scene pass (respecting the frame's environment,
  /// lights, shadows, and fog) into [target] (or a fresh HDR transient target
  /// when omitted) and returns the rendered texture.
  ///
  /// Filter geometry with [layerMask] (defaults to the active view's layer
  /// mask) and [excludeNodes], override [camera], pick a transparent or custom
  /// [clearColor] (default transparent black), choose [depthMode], toggle
  /// [includeSkybox] (default false), and render with 4x MSAA via
  /// [enableMsaa] (default false). [SubSceneDepthMode.loadSceneDepth] is
  /// ignored with [enableMsaa], since scene depth is single-sampled, and
  /// depth clears instead. Backends without offscreen MSAA render one sample.
  gpu.Texture drawLitScene({
    gpu.Texture? target,
    int? layerMask,
    Set<Node>? excludeNodes,
    Camera? camera,
    Vector4? clearColor,
    SubSceneDepthMode depthMode = SubSceneDepthMode.clear,
    bool includeSkybox = false,
    bool enableMsaa = false,
  }) {
    final renderer = _subSceneRenderer;
    if (renderer == null) {
      throw StateError('drawLitScene is unavailable in this render context.');
    }
    final resolvedTarget =
        target ??
        createTransientTarget(
          'lit_subscene_${_drawCounter++}',
          format: RenderTargetFormat.rgba16Float,
        );
    final targetSize = Size2D(
      resolvedTarget.width.toDouble(),
      resolvedTarget.height.toDouble(),
    );
    renderer(
      graphContext: _context,
      target: resolvedTarget,
      camera: camera ?? this.camera,
      dimensions: targetSize,
      layerMask: layerMask ?? _viewLayerMask,
      excludeNodes: excludeNodes,
      clearColor: clearColor ?? Vector4.zero(),
      depthMode: depthMode,
      includeSkybox: includeSkybox,
      enableMsaa: enableMsaa,
    );
    return resolvedTarget;
  }

  /// Renders the lit scene at one or more sub-frame times during this frame.
  ///
  /// For every entry in [times], the engine calls [prepare] with that sample's
  /// time and then draws a full lit scene pass at the pose the callback left
  /// the scene in. Use [prepare] to update node transforms, joint transforms
  /// for skinning, animation poses, and material parameters; the engine
  /// refreshes the scene's render items and skinning data itself, without
  /// ticking components or advancing animations. Each sample uses its time as
  /// the material time (`GetTime()` in material shaders), while lighting,
  /// shadows, the environment, and fog come from the current frame.
  ///
  /// After each sample is encoded, [onSample] receives its [LitSceneSample]:
  /// linear HDR color and linear view-space depth, for exact multi-exposure
  /// accumulation, motion blur, or temporal effects. The color and depth
  /// textures are transient targets reused by the next sample in the call, so
  /// copy or accumulate a sample inside [onSample] if you need to keep it; do
  /// not retain the texture handles past the callback.
  ///
  /// The scene is left in the state [prepare] left it in after the final
  /// sample. Restore the main frame's pose in [prepare] or after this call if
  /// later passes or the next frame expect it. The samples do not advance the
  /// main frame's motion history, and the main view's render items are
  /// restored after the call. [prepare] must not change scene structure
  /// (mount/unmount nodes or items) or call into `Scene.update`/`render`.
  ///
  /// Filter geometry with [layerMask] (defaults to the active view's layer
  /// mask) and [excludeNodes], or override [camera]. The default backdrop is
  /// transparent. Set [includeViewBackground] to inherit the active view's
  /// clear color and its per-view skybox. An explicit [clearColor] overrides
  /// the view's clear color. [includeSkybox] draws the active view's skybox
  /// (or `Scene.skybox` when the view does not override one) independently;
  /// 4x MSAA is [enableMsaa], also off by default. Depth is always produced
  /// at single-sample resolution. Samples
  /// rasterize with the camera's own near plane rather than the main view's
  /// fitted near plane, so geometry moved closer by [prepare] is not clipped
  /// by the main frame's fit.
  void drawLitSceneSubframes({
    required List<double> times,
    required void Function(double time) prepare,
    required void Function(LitSceneSample sample) onSample,
    Camera? camera,
    int? layerMask,
    Set<Node>? excludeNodes,
    Vector4? clearColor,
    bool includeViewBackground = false,
    bool includeSkybox = false,
    bool enableMsaa = false,
  }) {
    final renderer = _subframeSceneRenderer;
    if (renderer == null) {
      throw StateError(
        'drawLitSceneSubframes is unavailable in this render context.',
      );
    }
    if (times.isEmpty) return;
    final color = createTransientTarget(
      'lit_subframe_color',
      format: RenderTargetFormat.rgba16Float,
    );
    final depth = createTransientTarget(
      'lit_subframe_depth',
      format: RenderTargetFormat.r32Float,
    );
    renderer(
      graphContext: _context,
      times: times,
      prepare: prepare,
      onSample: onSample,
      colorTarget: color,
      depthTarget: depth,
      camera: camera ?? this.camera,
      dimensions: dimensions,
      layerMask: layerMask ?? _viewLayerMask,
      excludeNodes: excludeNodes,
      clearColor: clearColor,
      includeViewBackground: includeViewBackground,
      includeSkybox: includeSkybox,
      enableMsaa: enableMsaa,
    );
  }

  /// Runs [fragmentShader] as a full-screen pass.
  ///
  /// When both [target] and [targets] are omitted, advances this stage's color
  /// chain by binding the current color as `sampler2D input_color` (sampled at
  /// `v_uv`), rendering into the chain's next buffer, and publishing it for
  /// downstream passes.
  ///
  /// Pass [target] to render into an intermediate or history texture (such as
  /// one from [createTransientTarget] or [getHistoryTarget]), or pass
  /// [targets] (1 to 4 equal-sized textures) for multiple render targets
  /// (MRT). Writing to an explicit [target] or [targets] does not advance the
  /// stage's color chain and only binds `input_color` automatically when
  /// [bindInputColor] is true (otherwise pass `'input_color': currentColor` in
  /// [textures]). Set [mipLevel] to target a specific mip level, [clearColors]
  /// for per-attachment clear values, [clearTarget] to load existing pixels
  /// instead of clearing, and [blendState] to enable alpha/custom blending.
  ///
  /// A chain pass whose shader reads no `input_color` still advances the
  /// chain, replacing the color with what it draws. Passing
  /// `bindInputColor: true` instead requires the shader to read it.
  ///
  /// Bind extra inputs with [textures] (each a `sampler2D` by name, sampled
  /// with [samplers] or a default clamped sampler) and [uniforms] (each a
  /// std140 uniform block by name). The default sampler filters linearly,
  /// except for 32-bit float textures such as [sceneDepthLinear], which it
  /// reads with nearest filtering. Set [frameInfo] when the shader
  /// declares a `PostFrameInfo` block (resolution / texel_size / time), the
  /// same contract as a `PostEffect`.
  void applyShader(
    gpu.Shader fragmentShader, {
    Map<String, gpu.Texture> textures = const {},
    Map<String, gpu.SamplerOptions> samplers = const {},
    Map<String, ByteData> uniforms = const {},
    bool frameInfo = false,
    gpu.Texture? target,
    List<gpu.Texture>? targets,
    List<Vector4>? clearColors,
    int mipLevel = 0,
    MaterialBlendState? blendState,
    bool clearTarget = true,
    bool? bindInputColor,
  }) {
    if (target != null && targets != null) {
      throw ArgumentError(
        'Pass either target or targets to applyShader, not both.',
      );
    }
    final isChainPass = target == null && targets == null;
    final List<gpu.Texture> destinations;
    if (isChainPass) {
      destinations = [_destination!];
    } else if (target != null) {
      destinations = [target];
    } else {
      if (targets!.isEmpty || targets.length > 4) {
        throw RangeError.range(
          targets.length,
          1,
          4,
          'targets',
          'MRT supports between 1 and 4 color attachments.',
        );
      }
      final refW = targets.first.width;
      final refH = targets.first.height;
      for (var i = 1; i < targets.length; i++) {
        if (targets[i].width != refW || targets[i].height != refH) {
          throw ArgumentError(
            'All MRT targets must share dimensions '
            '(${refW}x$refH != ${targets[i].width}x${targets[i].height}).',
          );
        }
      }
      destinations = targets;
    }

    final shouldBindInputColor = bindInputColor ?? isChainPass;
    final gpu.Texture? inputColor = shouldBindInputColor
        ? _context.blackboard.require<gpu.Texture>(_chainKey)
        : null;

    final loadAction = clearTarget ? gpu.LoadAction.clear : gpu.LoadAction.load;
    final attachments = <gpu.ColorAttachment>[
      for (var i = 0; i < destinations.length; i++)
        gpu.ColorAttachment(
          texture: destinations[i],
          mipLevel: mipLevel,
          loadAction: loadAction,
          clearValue: clearColors != null && i < clearColors.length
              ? clearColors[i]
              : null,
        ),
    ];
    final renderTarget = attachments.length == 1
        ? gpu.RenderTarget.singleColor(attachments.first)
        : gpu.RenderTarget(colorAttachments: attachments);

    final commandBuffer = _context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(renderTarget);
    renderPass.bindPipeline(resolvePipeline(_vertexShader, fragmentShader));
    if (blendState != null) {
      for (var i = 0; i < attachments.length; i++) {
        renderPass.setColorBlendEnable(true, colorAttachmentIndex: i);
        applyMaterialBlendState(
          renderPass,
          blendState,
          colorAttachmentIndex: i,
        );
      }
    } else {
      for (var i = 0; i < attachments.length; i++) {
        renderPass.setColorBlendEnable(false, colorAttachmentIndex: i);
      }
    }
    bindVertexBufferCompat(renderPass, _quadView, 6);

    if (inputColor != null && !textures.containsKey('input_color')) {
      final slot = fragmentShader.cachedUniformSlot('input_color');
      final sampler = samplers['input_color'] ?? _linearClamp;
      if (bindInputColor == true) {
        renderPass.bindTexture(slot, inputColor, sampler: sampler);
      } else {
        // The automatic bind. A shader that reads no input_color reflects
        // none, and binding one throws.
        try {
          renderPass.bindTexture(slot, inputColor, sampler: sampler);
        } on Exception {
          // No such sampler.
        } on StateError {
          // No such sampler (web).
        }
      }
    }

    if (frameInfo) {
      final first = destinations.first;
      final w = math.max(1, first.width >> mipLevel).toDouble();
      final h = math.max(1, first.height >> mipLevel).toDouble();
      final info = Float32List(8)
        ..[0] = w
        ..[1] = h
        ..[2] = w == 0 ? 0.0 : 1.0 / w
        ..[3] = h == 0 ? 0.0 : 1.0 / h
        ..[4] = _time;
      renderPass.bindUniform(
        fragmentShader.cachedUniformSlot('PostFrameInfo'),
        _context.transientsBuffer.emplace(ByteData.sublistView(info)),
      );
    }

    if (textures.isNotEmpty || uniforms.isNotEmpty) {
      final bindings = ShaderUniformBindings();
      for (final entry in uniforms.entries) {
        bindings.setUniformBlock(entry.key, entry.value);
      }
      for (final entry in textures.entries) {
        bindings.setTexture(
          entry.key,
          entry.value,
          sampler: samplers[entry.key] ?? _defaultSampler(entry.value),
        );
      }
      bindings.bind(renderPass, fragmentShader, _context.transientsBuffer);
    }

    drawCompat(renderPass, 6);
    _context.finishCommandBuffer(commandBuffer);

    if (isChainPass) {
      _wrote = true;
    }
  }

  /// Dispatches a single compute shader pass in this render-graph stage.
  ///
  /// Throws [UnsupportedError] when `gpu.supportsCompute` is false. Prefer
  /// [dispatchComputeBatch] when running multiple sequential compute kernels so
  /// they share one command buffer and pass encoder.
  ///
  /// When [indirectBuffer] is set on a backend where
  /// `gpu.supportsIndirectDispatch` is false, pass [fallbackWorkgroupCount] and
  /// make the compute shader early-out when any component of `gl_WorkGroupID`
  /// is `>=` the stored count.
  void dispatchCompute(
    gpu.GpuComputePipeline pipeline, {
    int workgroupCountX = 1,
    int workgroupCountY = 1,
    int workgroupCountZ = 1,
    StorageBuffer? indirectBuffer,
    int indirectOffsetInBytes = 0,
    (int, int, int)? fallbackWorkgroupCount,
    Map<String, StorageBuffer> storageBuffers = const {},
    Map<String, ByteData> uniforms = const {},
    Map<String, gpu.Texture> textures = const {},
    Map<String, ({gpu.Texture texture, int mipLevel})> storageTextures =
        const {},
    Map<String, gpu.SamplerOptions> samplers = const {},
  }) => dispatchComputeBatch([
    ComputeDispatch(
      pipeline: pipeline,
      workgroupCountX: workgroupCountX,
      workgroupCountY: workgroupCountY,
      workgroupCountZ: workgroupCountZ,
      indirectBuffer: indirectBuffer,
      indirectOffsetInBytes: indirectOffsetInBytes,
      fallbackWorkgroupCount: fallbackWorkgroupCount,
      storageBuffers: storageBuffers,
      uniforms: uniforms,
      textures: textures,
      storageTextures: storageTextures,
      samplers: samplers,
    ),
  ]);

  /// Dispatches an ordered batch of compute kernels inside one command buffer
  /// and compute pass encoder. Each dispatch's writes are visible to subsequent
  /// dispatches and downstream render passes.
  void dispatchComputeBatch(List<ComputeDispatch> dispatches) {
    if (dispatches.isEmpty) return;
    // Validate every dispatch up front on all backends before opening a
    // command buffer or compute pass, so missing fallbacks fail early and
    // cannot abandon an open pass mid-batch.
    for (final job in dispatches) {
      if (job.indirectBuffer != null && job.fallbackWorkgroupCount == null) {
        throw ArgumentError(
          'ComputeDispatch.fallbackWorkgroupCount is required when '
          'indirectBuffer is set.',
        );
      }
    }
    final commandBuffer = _context.beginCommandBuffer();
    final pass = gpu.createComputePass(commandBuffer);
    for (final job in dispatches) {
      final shader = job.pipeline.shader;
      pass.clearBindings();
      pass.bindPipeline(job.pipeline);
      for (final entry in job.storageBuffers.entries) {
        final slot = gpu.getStorageBufferSlot(shader, entry.key);
        pass.bindStorageBuffer(slot, entry.value.asBufferView());
      }
      for (final entry in job.uniforms.entries) {
        final view = _context.transientsBuffer.emplace(entry.value);
        pass.bindUniform(shader.cachedUniformSlot(entry.key), view);
      }
      for (final entry in job.textures.entries) {
        pass.bindTexture(
          shader.cachedUniformSlot(entry.key),
          entry.value,
          sampler: job.samplers[entry.key] ?? _defaultSampler(entry.value),
        );
      }
      for (final entry in job.storageTextures.entries) {
        pass.bindStorageTexture(
          shader.cachedUniformSlot(entry.key),
          entry.value.texture,
          mipLevel: entry.value.mipLevel,
        );
      }
      if (job.indirectBuffer != null) {
        if (gpu.supportsIndirectDispatch) {
          pass.dispatchIndirect(
            job.indirectBuffer!.deviceBuffer,
            offsetInBytes: job.indirectOffsetInBytes,
          );
        } else {
          final (limX, limY, limZ) = gpu.computeLimits.maxWorkgroupCount;
          final (fx, fy, fz) = job.fallbackWorkgroupCount!;
          final cx = limX > 0 ? math.min(fx, limX) : fx;
          final cy = limY > 0 ? math.min(fy, limY) : fy;
          final cz = limZ > 0 ? math.min(fz, limZ) : fz;
          if (kDebugMode && (cx != fx || cy != fy || cz != fz)) {
            debugPrint(
              'flutter_scene: ComputeDispatch.fallbackWorkgroupCount '
              '($fx, $fy, $fz) exceeded maxWorkgroupCount '
              '($limX, $limY, $limZ) and was clamped to ($cx, $cy, $cz).',
            );
          }
          pass.dispatch(cx, cy, cz);
        }
      } else {
        pass.dispatch(
          job.workgroupCountX,
          job.workgroupCountY,
          job.workgroupCountZ,
        );
      }
    }
    pass.end();
    _context.finishCommandBuffer(commandBuffer);
  }
}

/// Wraps a user [CustomRenderPass] as a render-graph pass, building the
/// facade context and publishing the color chain when the pass wrote it.
class UserRenderGraphPass extends RenderGraphPass {
  UserRenderGraphPass({
    required CustomRenderPass pass,
    required Camera camera,
    required Size2D dimensions,
    required gpu.Texture? destination,
    required RenderScene renderScene,
    required int viewLayerMask,
    int passIndex = 0,
    required double time,
    bool primaryView = false,
    Matrix4? previousViewProjection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
    CustomHistoryStore? historyStore,
    SubSceneRenderer? subSceneRenderer,
    SubframeSceneRenderer? subframeSceneRenderer,
  }) : _pass = pass,
       _primaryView = primaryView,
       _camera = camera,
       _dimensions = dimensions,
       _destination = destination,
       _renderScene = renderScene,
       _viewLayerMask = viewLayerMask,
       _time = time,
       _previousViewProjection = previousViewProjection,
       _currentJitterNdc = currentJitterNdc,
       _previousJitterNdc = previousJitterNdc,
       _historyStore = historyStore,
       _subSceneRenderer = subSceneRenderer,
       _subframeSceneRenderer = subframeSceneRenderer;

  final CustomRenderPass _pass;
  final bool _primaryView;
  final Camera _camera;
  final Size2D _dimensions;
  final gpu.Texture? _destination;
  final RenderScene _renderScene;
  final int _viewLayerMask;
  final double _time;
  final Matrix4? _previousViewProjection;
  final Vector2? _currentJitterNdc;
  final Vector2? _previousJitterNdc;
  final CustomHistoryStore? _historyStore;
  final SubSceneRenderer? _subSceneRenderer;
  final SubframeSceneRenderer? _subframeSceneRenderer;

  @override
  String get name => _pass.name;

  @override
  void execute(RenderGraphContext context) {
    final passContext = RenderPassContext._(
      context,
      _pass.stage,
      _camera,
      _dimensions,
      _destination,
      _renderScene,
      _viewLayerMask,
      '${_pass.stage.name}_${_pass.internalId}',
      _time,
      primaryView: _primaryView,
      previousViewProjection: _previousViewProjection,
      currentJitterNdc: _currentJitterNdc,
      previousJitterNdc: _previousJitterNdc,
      historyStore: _historyStore,
      subSceneRenderer: _subSceneRenderer,
      subframeSceneRenderer: _subframeSceneRenderer,
    );
    _pass.execute(passContext);
    final destination = _destination;
    if (passContext._wrote && destination != null) {
      context.blackboard.set(passContext._chainKey, destination);
    }
  }
}
