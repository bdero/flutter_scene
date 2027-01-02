import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_pass_compat.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/light_former.dart';
import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/render/env_prefilter.dart';
import 'package:scene3d/src/render/skybox_encoder.dart';
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene3d/src/shaders.dart';
import 'package:scene3d/src/skybox.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/uniform_slots.dart';

// Fullscreen NDC quad (6 vec2s), shared by the face renders and the equirect
// assembly.
final gpu.DeviceBuffer _quad = gpu.gpuContext.createDeviceBufferWithCopy(
  ByteData.sublistView(
    Float32List.fromList(<double>[
      -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
      -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
    ]),
  ),
);
final gpu.BufferView _quadView = gpu.BufferView(
  _quad,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

// The six cube faces as (forward, up). The right vector is forward x up (the
// look-at convention), and the assembly fragment samples with the same bases.
// Order matters: it maps to face_px, face_nx, face_py, face_ny, face_pz,
// face_nz in flutter_scene_cube_to_equirect.frag.
final List<(Vector3, Vector3)> _faceBases = [
  (Vector3(1, 0, 0), Vector3(0, 1, 0)), // +X
  (Vector3(-1, 0, 0), Vector3(0, 1, 0)), // -X
  (Vector3(0, 1, 0), Vector3(0, 0, -1)), // +Y
  (Vector3(0, -1, 0), Vector3(0, 0, 1)), // -Y
  (Vector3(0, 0, 1), Vector3(0, 1, 0)), // +Z
  (Vector3(0, 0, -1), Vector3(0, 1, 0)), // -Z
];

const List<String> _faceSamplerNames = [
  'face_px',
  'face_nx',
  'face_py',
  'face_ny',
  'face_pz',
  'face_nz',
];

gpu.Texture _hdrRenderTarget(int width, int height, {int mipLevelCount = 1}) {
  return gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    width,
    height,
    format: gpu.PixelFormat.r16g16b16a16Float,
    mipLevelCount: mipLevelCount,
    enableRenderTargetUsage: true,
    enableShaderReadUsage: true,
  );
}

// Matches Texture.fullMipCount (floor(log2(min(w, h)))), the upper bound
// createTexture accepts for mipLevelCount.
int _maxEquirectMipLevels(int size) {
  var levels = 1;
  while ((1 << (levels + 1)) <= size) {
    levels++;
  }
  return levels;
}

// Allocates the assembled equirect with a full mip chain where the backend can
// render and sample mips, so the radiance cube prefilter can run filtered
// importance sampling over sharp HDR light sources.
gpu.Texture _createEquirectTarget(int equirectWidth) {
  final height = equirectWidth ~/ 2;
  final mipCount = EnvironmentMap.mipRadianceLayoutSupported
      ? _maxEquirectMipLevels(math.min(equirectWidth, height))
      : 1;
  return _hdrRenderTarget(equirectWidth, height, mipLevelCount: mipCount);
}

List<gpu.Texture>? _createEquirectMipStages(gpu.Texture equirect) {
  final mipCount = equirect.mipLevelCount;
  if (mipCount <= 1) return null;
  final stages = <gpu.Texture>[];
  var w = equirect.width;
  var h = equirect.height;
  for (var level = 0; level < mipCount; level++) {
    stages.add(_hdrRenderTarget(w, h));
    w = math.max(1, w >> 1);
    h = math.max(1, h >> 1);
  }
  return stages;
}

// The cube-seam overscan factor for an [n] x [n] face: the face is rendered
// with a slightly wider field of view (and sampled with the matching inset)
// so the outermost texel centers land exactly on the cube-edge directions,
// where adjacent faces then agree. Without it the edge texel centers sit half
// a texel inside the 45-degree boundary and a seam shows in the assembled
// equirect (most visibly in the dim sky away from the sun).
double _faceOverscan(int n) => (n - 1) / n;

// Inverse view-projection for a face looking along [forward] from the origin.
// The horizontal/vertical scale [s] is the overscan factor (1.0 is an exact
// 90-degree FOV; slightly below 1.0 widens it by half a texel). The near/far
// range is irrelevant since only the reconstructed direction is used.
Matrix4 _faceInverseViewProjection(Vector3 forward, Vector3 up, double s) {
  final right = forward.cross(up)..normalize();
  final u = right.cross(forward)..normalize();
  final view = Matrix4(
    right.x,
    u.x,
    forward.x,
    0.0, //
    right.y,
    u.y,
    forward.y,
    0.0, //
    right.z,
    u.z,
    forward.z,
    0.0, //
    0.0,
    0.0,
    0.0,
    1.0,
  );
  const zn = 0.1, zf = 10.0;
  final a = zf / (zf - zn);
  final b = -(zf * zn) / (zf - zn);
  final proj = Matrix4(
    s,
    0.0,
    0.0,
    0.0, //
    0.0,
    s,
    0.0,
    0.0, //
    0.0,
    0.0,
    a,
    1.0, //
    0.0,
    0.0,
    b,
    0.0,
  );
  return (proj * view).clone()..invert();
}

/// Whether [source] can be baked into an environment: a shader sky, or a sky
/// showing an environment of its own.
bool isBakeableSky(SkySource source) =>
    source is ShaderSkySource ||
    (source is EnvironmentSkySource && source.environment != null);

// Draws [formers] over the sky already in [pass].
void _drawLightFormers(
  gpu.RenderPass pass,
  TransientWriter transients,
  gpu.Shader vertexShader,
  List<LightFormer> formers,
  void Function() bindFrame,
) {
  // Null when its chunk failed to load, which was reported then.
  final shader = baseShaderLibrary['LightFormerFragment'];
  if (shader == null) return;
  for (final former in formers) {
    if (former.width <= 0.0 || former.height <= 0.0) continue;
    final (right, up) = former.axes;
    final center = former.position;
    final color = former.color;
    final info = Float32List(16)
      ..[0] = center.x
      ..[1] = center.y
      ..[2] = center.z
      ..[3] = former.shape.index.toDouble()
      ..[4] = right.x
      ..[5] = right.y
      ..[6] = right.z
      ..[7] = former.width / 2
      ..[8] = up.x
      ..[9] = up.y
      ..[10] = up.z
      ..[11] = former.height / 2
      ..[12] = color.x * former.intensity
      ..[13] = color.y * former.intensity
      ..[14] = color.z * former.intensity
      ..[15] = former.softness.clamp(0.0, 1.0);
    pass.clearBindings();
    pass.bindPipeline(resolvePipeline(vertexShader, shader));
    pass.setColorBlendEnable(true);
    pass.setColorBlendEquation(
      gpu.ColorBlendEquation(
        colorBlendOperation: gpu.BlendOperation.add,
        sourceColorBlendFactor: gpu.BlendFactor.one,
        destinationColorBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
        alphaBlendOperation: gpu.BlendOperation.add,
        sourceAlphaBlendFactor: gpu.BlendFactor.one,
        destinationAlphaBlendFactor: gpu.BlendFactor.oneMinusSourceAlpha,
      ),
    );
    pass.setCullMode(gpu.CullMode.none);
    pass.setPrimitiveType(gpu.PrimitiveType.triangle);
    bindVertexBufferCompat(pass, _quadView, 6);
    bindFrame();
    pass.bindUniform(
      shader.cachedUniformSlot('LightFormerInfo'),
      transients.emplace(ByteData.sublistView(info)),
    );
    drawCompat(pass, 6);
  }
}

void _renderFace(
  SkySource source,
  List<LightFormer> lightFormers,
  EnvironmentMap noEnvironment,
  Vector3 forward,
  Vector3 up,
  gpu.Texture face,
  int faceResolution,
) {
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  final pass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: face, clearValue: Vector4.zero()),
    ),
  );
  // One-shot bake uniforms ride the shared uniform arena; the bake's own
  // submission (via rendererSubmissions) seals the blocks it wrote.
  final transients = uniformTransients;
  final vertexShader = baseShaderLibrary['SkyboxVertex']!;
  final shown = source is EnvironmentSkySource ? source.environment! : null;
  // The variant the bind below fills the slots of, which is not always
  // `fragmentShader` of a shader sky.
  final fragmentShader = shown == null
      ? (source as ShaderSkySource).shaderForEnvironment(noEnvironment)
      : baseShaderLibrary[shown.usesCubeRadianceLayout
            ? 'SkyboxEnvironmentCubeFragment'
            : 'SkyboxEnvironmentFragment']!;
  pass.bindPipeline(resolvePipeline(vertexShader, fragmentShader));
  pass.setColorBlendEnable(false);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _quadView, 6);
  final inverseViewProjection = _faceInverseViewProjection(
    forward,
    up,
    _faceOverscan(faceResolution),
  );
  void bindFrame() => bindSkyboxFrameInfo(
    pass,
    transients,
    vertexShader,
    inverseViewProjection,
    Vector3.zero(),
    null,
  );
  bindFrame();
  if (shown == null) {
    (source as ShaderSkySource).bind(pass, transients, noEnvironment);
  } else {
    bindEnvironmentSkySource(
      pass,
      transients,
      fragmentShader,
      (source as EnvironmentSkySource).blurriness,
      shown,
      1.0,
      shown,
      0.0,
    );
  }
  drawCompat(pass, 6);
  if (lightFormers.isNotEmpty) {
    _drawLightFormers(pass, transients, vertexShader, lightFormers, bindFrame);
  }
  rendererSubmissions.submit(commandBuffer);
}

final gpu.SamplerOptions _equirectLinearWrap = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.repeat,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

void _blitEquirectLevel(
  gpu.CommandBuffer commandBuffer,
  gpu.Texture source,
  gpu.Texture target, {
  int mipLevel = 0,
}) {
  final pass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: target, mipLevel: mipLevel),
    ),
  );
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final copyShader = baseShaderLibrary['CopyFragment']!;
  pass.bindPipeline(resolvePipeline(vertexShader, copyShader));
  pass.setColorBlendEnable(false);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _quadView, 6);
  pass.bindTexture(
    copyShader.cachedUniformSlot('source_texture'),
    source,
    sampler: _equirectLinearWrap,
  );
  drawCompat(pass, 6);
}

void _assembleEquirect(
  List<gpu.Texture> faces,
  gpu.Texture equirect,
  int faceResolution, {
  List<gpu.Texture>? mipStages,
}) {
  final mipCount = equirect.mipLevelCount;
  final stages = mipCount > 1
      ? (mipStages ?? _createEquirectMipStages(equirect)!)
      : null;
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  final pass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(
        texture: stages != null ? stages[0] : equirect,
        clearValue: Vector4.zero(),
      ),
    ),
  );
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final fragmentShader = baseShaderLibrary['CubeToEquirectFragment']!;
  pass.bindPipeline(resolvePipeline(vertexShader, fragmentShader));
  pass.setColorBlendEnable(false);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _quadView, 6);
  for (var i = 0; i < 6; i++) {
    pass.bindTexture(
      fragmentShader.cachedUniformSlot(_faceSamplerNames[i]),
      faces[i],
      sampler: gpu.SamplerOptions(
        minFilter: gpu.MinMagFilter.linear,
        magFilter: gpu.MinMagFilter.linear,
        widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
        heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
      ),
    );
  }
  // The overscan inset that matches the face render's widened FOV, so a
  // sampled edge direction lands on the outermost texel center.
  final faceInfo = Float32List(4)..[0] = _faceOverscan(faceResolution);
  pass.bindUniform(
    fragmentShader.cachedUniformSlot('CubeFaceInfo'),
    uniformTransients.emplace(ByteData.sublistView(faceInfo)),
  );
  drawCompat(pass, 6);

  // Populate every mip level through single-mip staging textures so no pass
  // reads and writes equirect simultaneously or triggers implicit LOD > 0
  // against uninitialized levels.
  if (stages != null) {
    _blitEquirectLevel(commandBuffer, stages[0], equirect, mipLevel: 0);
    for (var level = 1; level < mipCount; level++) {
      _blitEquirectLevel(commandBuffer, stages[level - 1], stages[level]);
      _blitEquirectLevel(
        commandBuffer,
        stages[level],
        equirect,
        mipLevel: level,
      );
    }
  }
  rendererSubmissions.submit(commandBuffer);
}

gpu.Texture _createShTarget() {
  return gpu.gpuContext.createTexture(
    gpu.StorageMode.devicePrivate,
    9,
    1,
    format: gpu.PixelFormat.r16g16b16a16Float,
    enableRenderTargetUsage: true,
    enableShaderReadUsage: true,
  );
}

// Projects the equirect radiance onto 9 diffuse-irradiance SH coefficients
// (a 9x1 texture, coefficient i at texel i) entirely on the GPU.
void _projectSh(gpu.Texture equirect, gpu.Texture sh) {
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  final pass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: sh, clearValue: Vector4.zero()),
    ),
  );
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final fragmentShader = baseShaderLibrary['ShProjectFragment']!;
  pass.bindPipeline(resolvePipeline(vertexShader, fragmentShader));
  pass.setColorBlendEnable(false);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _quadView, 6);
  pass.bindTexture(
    fragmentShader.cachedUniformSlot('source_equirect'),
    equirect,
    sampler: gpu.SamplerOptions(
      minFilter: gpu.MinMagFilter.linear,
      magFilter: gpu.MinMagFilter.linear,
      widthAddressMode: gpu.SamplerAddressMode.repeat,
      heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
    ),
  );
  drawCompat(pass, 6);
  rendererSubmissions.submit(commandBuffer);
}

// TODO(gles-surfaceless-draw): A synchronous bake still hangs on Android
// OpenGL ES before Flutter 3.53 when called while the app has no surface.
// Gone with the 3.53 floor; until then callers off a frame should await
// awaitGpuReady first.
/// Renders [source] into six cube faces, assembles an equirectangular radiance
/// image, and produces both the prefiltered roughness-band atlas (specular,
/// see [prefilterEquirectRadiance]) and the 9-texel diffuse SH coefficient
/// texture, all in one call. [noEnvironment] is passed to the sky fragment's
/// bind for any `useEnvironment` samplers (a sky baked into the environment
/// cannot sample the environment it is producing; a source with a fixed
/// `sampledEnvironment` override still samples that override). For a bake
/// spread across frames, use [SkyBakeJob].
({gpu.Texture atlas, gpu.Texture sh}) bakeSkyEnvironment(
  SkySource source,
  EnvironmentMap noEnvironment, {
  List<LightFormer> lightFormers = const [],
  int faceResolution = 128,
  int equirectWidth = 512,
}) {
  final faces = <gpu.Texture>[];
  for (final (forward, up) in _faceBases) {
    final face = _hdrRenderTarget(faceResolution, faceResolution);
    _renderFace(
      source,
      lightFormers,
      noEnvironment,
      forward,
      up,
      face,
      faceResolution,
    );
    faces.add(face);
  }
  final equirect = _createEquirectTarget(equirectWidth);
  _assembleEquirect(faces, equirect, faceResolution);
  final sh = _createShTarget();
  _projectSh(equirect, sh);
  return (
    atlas: EnvironmentMap.effectiveMipRadianceLayout
        ? prefilterEquirectRadianceToCube(
            equirect,
            sourceIsLinear: true,
            size: EnvironmentMap.radianceCubeSize,
          )
        : prefilterEquirectRadiance(
            equirect,
            sourceIsLinear: true,
            mipLayout: false,
          ),
    sh: sh,
  );
}

/// The six cube-face (forward, up) bases in the order the equirect assembly
/// samples them, for callers rendering their own faces (scene captures).
List<(Vector3, Vector3)> get cubeFaceBases => _faceBases;

/// The overscan factor for an [n] x [n] face render (see [_faceOverscan]).
/// A face camera's 90-degree field of view widens to `2 * atan(1 / factor)`
/// so its edge texel centers land on the cube-edge directions.
double cubeFaceOverscan(int n) => _faceOverscan(n);

/// Creates a square fp16 render target for one capture face.
gpu.Texture createHdrCaptureTarget(int size) => _hdrRenderTarget(size, size);

/// Persistent GPU textures owned by a live reflection probe so repeated
/// captures rebuild in place without per-cycle allocations.
class ProbeCaptureTargets {
  ProbeCaptureTargets({
    required this.faceResolution,
    required this.equirectWidth,
    required this.specularOnly,
    required this.cubeLayout,
    required this.faces,
    required this.equirect,
    required this.sh,
    required this.prefiltered,
  });

  final int faceResolution;
  final int equirectWidth;
  final bool specularOnly;
  final bool cubeLayout;
  final List<gpu.Texture> faces;
  final gpu.Texture equirect;
  final gpu.Texture? sh;
  final gpu.Texture prefiltered;

  bool matches({
    required int faceResolution,
    required int equirectWidth,
    required bool specularOnly,
    required bool cubeLayout,
  }) =>
      this.faceResolution == faceResolution &&
      this.equirectWidth == equirectWidth &&
      this.specularOnly == specularOnly &&
      this.cubeLayout == cubeLayout;

  void dispose() {
    for (final f in faces) {
      gpu.gpuHost.releaseTexture(f);
    }
    gpu.gpuHost.releaseTexture(equirect);
    if (sh != null) {
      gpu.gpuHost.releaseTexture(sh!);
    }
    gpu.gpuHost.releaseTexture(prefiltered);
  }
}

/// Allocates a persistent [ProbeCaptureTargets] set for a reflection probe.
ProbeCaptureTargets createProbeCaptureTargets({
  required int faceResolution,
  int equirectWidth = 512,
  bool specularOnly = false,
}) {
  final cubeLayout = EnvironmentMap.effectiveMipRadianceLayout;
  final faces = <gpu.Texture>[
    for (var i = 0; i < cubeFaceBases.length; i++)
      createHdrCaptureTarget(faceResolution),
  ];
  final equirect = _createEquirectTarget(equirectWidth);
  final sh = specularOnly ? null : _createShTarget();
  final prefiltered = cubeLayout
      ? createRadianceCubeTexture(size: EnvironmentMap.radianceCubeSize)
      : createPrefilterAtlasTexture(mipLayout: false);
  return ProbeCaptureTargets(
    faceResolution: faceResolution,
    equirectWidth: equirectWidth,
    specularOnly: specularOnly,
    cubeLayout: cubeLayout,
    faces: faces,
    equirect: equirect,
    sh: sh,
    prefiltered: prefiltered,
  );
}

/// Assembles six rendered cube faces (ordered and oriented per
/// [cubeFaceBases], rendered with the [cubeFaceOverscan] widening) into a
/// complete [EnvironmentMap]: equirect assembly, GPU diffuse-SH projection,
/// and the prefiltered radiance bake, all on the GPU.
EnvironmentMap buildEnvironmentFromFaces(
  List<gpu.Texture> faces,
  int faceResolution, {
  int equirectWidth = 512,
  bool specularOnly = false,
  gpu.Texture? fallbackDiffuseSh,
  ProbeCaptureTargets? reuseTargets,
}) {
  final equirect =
      reuseTargets?.equirect ?? _createEquirectTarget(equirectWidth);
  _assembleEquirect(faces, equirect, faceResolution);
  final gpu.Texture sh;
  if (specularOnly) {
    sh = fallbackDiffuseSh ?? EnvironmentMap.empty().diffuseShTexture;
  } else {
    sh = reuseTargets?.sh ?? _createShTarget();
    _projectSh(equirect, sh);
  }
  final cubeLayout =
      reuseTargets?.cubeLayout ?? EnvironmentMap.effectiveMipRadianceLayout;
  final atlas = cubeLayout
      ? prefilterEquirectRadianceToCube(
          equirect,
          sourceIsLinear: true,
          size: EnvironmentMap.radianceCubeSize,
          target: reuseTargets?.prefiltered,
        )
      : prefilterEquirectRadiance(
          equirect,
          sourceIsLinear: true,
          mipLayout: false,
          target: reuseTargets?.prefiltered,
        );
  return EnvironmentMap.fromGpuTextures(
    prefilteredRadiance: atlas,
    diffuseShTexture: sh,
  );
}

/// How many [SkyBakeJob.advance] calls one bake cycle takes.
int skyBakeStepCount({required bool cube}) =>
    SkyBakeJob._firstBandStep +
    (cube ? skyBakeCubePrefilterSteps.length : kPrefilterBandCount) +
    1;

// Mirrors kPrefilterSamples in flutter_scene_prefilter_radiance_cube.frag.
const int _kPrefilterSamples = 256;

/// The relative GPU cost of prefiltering one cube face of [band], its texel
/// count times the GGX samples per texel. The mirror band is one fetch.
@visibleForTesting
int cubePrefilterPassCost(int band) =>
    (1 << 2 * (kPrefilterBandCount - band)) *
    (band == 0 ? 1 : _kPrefilterSamples);

/// The (face, band) passes each cube layout prefilter step runs, in band
/// order. A step holds at most the cost of one band 1 face, the costliest
/// pass, and at most six passes, bounding each pass's fixed overhead too. The
/// heavy bands take a frame per face and the light ones share one.
final List<List<({int face, int band})>> skyBakeCubePrefilterSteps = () {
  final budget = cubePrefilterPassCost(1);
  final steps = <List<({int face, int band})>>[];
  var cost = budget;
  for (var band = 0; band < kPrefilterBandCount; band++) {
    final passCost = cubePrefilterPassCost(band);
    for (var face = 0; face < 6; face++) {
      if (cost + passCost > budget || steps.last.length == 6) {
        steps.add([]);
        cost = 0;
      }
      steps.last.add((face: face, band: band));
      cost += passCost;
    }
  }
  return steps;
}();

/// An incremental sky bake: one GPU pass per [advance] call, so a refreshing
/// sky-driven environment costs a bounded slice per frame instead of a spike.
///
/// A cycle is `6 + 1 + prefilter + 1` steps: the six cube faces, the
/// equirect assembly, the prefilter (the bulk of the bake's cost), and finally
/// the SH projection. The cube layout's prefilter runs the
/// [skyBakeCubePrefilterSteps], the atlas layout's one roughness band per
/// step. The outputs are double-buffered: a cycle writes into the atlas/SH pair the
/// scene is *not* currently sampling, and the finished pair is returned by
/// the last [advance] for the caller to publish, so a partially-baked
/// environment is never visible. Capture targets (faces, equirect) are
/// allocated once and reused across cycles.
///
/// Because the faces are captured across frames, a sky changing mid-cycle
/// bakes slightly different moments into different directions; this matches
/// how realtime engine captures behave and reads fine for slowly changing
/// skies.
class SkyBakeJob {
  List<gpu.Texture>? _faces;
  gpu.Texture? _equirect;
  List<gpu.Texture>? _equirectMipStages;
  final List<gpu.Texture?> _atlases = [null, null];
  final List<gpu.Texture?> _shs = [null, null];
  int _writeIndex = 0;
  int _faceResolution = 0;
  int _equirectWidth = 0;
  // Cube radiance where supported (pole-free), the equirect band atlas on
  // backends that cannot render cube mips. Constant per backend.
  bool _useCube = false;

  // The next step to run, or -1 when idle. Steps: [0..5] faces, [6] equirect,
  // then the prefilter steps, then SH (the final step).
  int _step = -1;
  static const int _equirectStep = 6;
  static const int _firstBandStep = 7;
  int get _shStep => skyBakeStepCount(cube: _useCube) - 1;

  /// Whether a cycle is in progress.
  bool get inFlight => _step >= 0;

  /// Abandons the cycle in progress, if any.
  void cancel() => _step = -1;

  /// Begins a new cycle writing into the back atlas/SH pair, (re)allocating
  /// capture targets when the requested sizes changed.
  void start({required int faceResolution, required int equirectWidth}) {
    assert(!inFlight);
    if (_faces == null ||
        faceResolution != _faceResolution ||
        equirectWidth != _equirectWidth) {
      _faceResolution = faceResolution;
      _equirectWidth = equirectWidth;
      _faces = [
        for (var i = 0; i < 6; i++)
          _hdrRenderTarget(faceResolution, faceResolution),
      ];
      _equirect = _createEquirectTarget(equirectWidth);
      _equirectMipStages = _createEquirectMipStages(_equirect!);
    }
    _useCube = EnvironmentMap.effectiveMipRadianceLayout;
    _writeIndex = 1 - _writeIndex;
    _atlases[_writeIndex] ??= _useCube
        ? createRadianceCubeTexture(size: EnvironmentMap.radianceCubeSize)
        : createPrefilterAtlasTexture(mipLayout: false);
    _shs[_writeIndex] ??= _createShTarget();
    _step = 0;
  }

  /// Runs the next step of the cycle. Returns the finished atlas/SH pair on
  /// the final step, null otherwise.
  ({gpu.Texture atlas, gpu.Texture sh})? advance(
    SkySource source,
    EnvironmentMap noEnvironment, {
    List<LightFormer> lightFormers = const [],
  }) {
    assert(inFlight);
    final step = _step;
    if (step < _equirectStep) {
      final (forward, up) = _faceBases[step];
      _renderFace(
        source,
        lightFormers,
        noEnvironment,
        forward,
        up,
        _faces![step],
        _faceResolution,
      );
    } else if (step == _equirectStep) {
      _assembleEquirect(
        _faces!,
        _equirect!,
        _faceResolution,
        mipStages: _equirectMipStages,
      );
    } else if (step < _shStep) {
      final index = step - _firstBandStep;
      if (_useCube) {
        for (final (:face, :band) in skyBakeCubePrefilterSteps[index]) {
          prefilterEquirectRadianceCubeFace(
            _equirect!,
            _atlases[_writeIndex]!,
            face,
            band,
            sourceIsLinear: true,
          );
        }
      } else {
        final band = index;
        prefilterEquirectRadianceBand(
          _equirect!,
          _atlases[_writeIndex]!,
          band,
          sourceIsLinear: true,
        );
      }
    } else {
      _projectSh(_equirect!, _shs[_writeIndex]!);
      _step = -1;
      return (atlas: _atlases[_writeIndex]!, sh: _shs[_writeIndex]!);
    }
    _step = step + 1;
    return null;
  }
}
