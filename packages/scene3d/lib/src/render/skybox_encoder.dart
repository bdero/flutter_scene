import 'dart:typed_data';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/render/viewport_camera.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_pass_compat.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/material/engine_lighting.dart';
import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene3d/src/shaders.dart';
import 'package:scene3d/src/skybox.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/planar_reflection.dart';
import 'package:scene3d/src/render/uniform_slots.dart';

// Two triangles of NDC positions covering the whole render target (6 vec2s).
final gpu.DeviceBuffer _fullscreenQuad = gpu.gpuContext
    .createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
final gpu.BufferView _fullscreenQuadView = gpu.BufferView(
  _fullscreenQuad,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

/// Draws [skybox] into [renderPass] as the scene background.
///
/// Issued before the scene geometry, into the same HDR color target: the sky
/// covers the screen, writes no depth (so opaque geometry, depth-tested
/// against the cleared far value, draws over it). Environment and shader
/// skies draw opaque; an [ImageSkySource] blends premultiplied source-over
/// over the cleared color, so its transparent pixels show the view's clear
/// color. Exposure and tone mapping are applied later by the resolve pass, so
/// the sky is emitted as linear HDR radiance with premultiplied alpha.
///
/// The render pass is left with the skybox's fixed-function state (no depth
/// write, `lessEqual` depth compare, no cull, source-over blend only for an
/// image source); the scene encoder re-asserts the opaque-phase state when it
/// is constructed afterward.
void encodeSkybox(
  gpu.RenderPass renderPass,
  TransientWriter transientsBuffer,
  Skybox skybox,
  EnvironmentMap environment,
  double environmentIntensity,
  Matrix3? environmentTransform,
  Camera camera,
  Size2D dimensions, {
  EnvironmentMap? environmentMapB,
  double environmentBlend = 0.0,
}) {
  final source = skybox.source;
  if (source is ImageSkySource && source.image.sampledTexture == null) {
    return;
  }
  final vertexShader = baseShaderLibrary['SkyboxVertex']!;
  final gpu.Shader fragmentShader;
  if (source is EnvironmentSkySource) {
    // The variant declaring the sampler type of the bound radiance layout.
    fragmentShader = environment.usesCubeRadianceLayout
        ? baseShaderLibrary['SkyboxEnvironmentCubeFragment']!
        : baseShaderLibrary['SkyboxEnvironmentFragment']!;
  } else if (source is ShaderSkySource) {
    fragmentShader = source.shaderForEnvironment(environment);
  } else if (source is ImageSkySource) {
    fragmentShader = baseShaderLibrary['SkyboxImageFragment']!;
  } else {
    return;
  }

  // Share the scene encoder's pipeline cache so a hot-reloaded sky fragment is
  // rebuilt (the cache is evicted by shader identity on reload).
  renderPass.clearBindings();
  renderPass.bindPipeline(resolvePipeline(vertexShader, fragmentShader));
  renderPass.setColorBlendEnable(source is ImageSkySource);
  if (source is ImageSkySource) {
    // Premultiplied source-over lets transparent image pixels show the clear
    // color behind the skybox.
    renderPass.setColorBlendEquation(gpu.ColorBlendEquation());
  }
  // Draw at the far plane behind everything: pass where nothing has been
  // drawn (depth still at the cleared far value) and never write depth, so
  // opaque geometry draws in front.
  renderPass.setDepthWriteEnable(false);
  renderPass.setDepthCompareOperation(depthRasterOf(camera).nearerOrEqual);
  renderPass.setCullMode(gpu.CullMode.none);
  renderPass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(renderPass, _fullscreenQuadView, 6);

  // Reconstruct the world view ray from inverse projection and camera
  // rotation, then apply the environment transform.
  _bindFrameInfo(
    renderPass,
    transientsBuffer,
    vertexShader,
    environmentTransform,
    camera,
    dimensions,
  );

  // Fragment bindings depend on the source.
  if (source is EnvironmentSkySource) {
    _bindEnvironmentSource(
      renderPass,
      transientsBuffer,
      fragmentShader,
      source,
      environment,
      environmentIntensity * skybox.intensity,
      // Only a static secondary environment cross-fades the visible sky; with
      // no cross-fade the primary is bound to the `_b` samplers (a no-op, since
      // the blend factor is 0).
      environmentMapB ?? environment,
      environmentBlend,
    );
  } else if (source is ShaderSkySource) {
    source.bind(renderPass, transientsBuffer, environment);
  } else if (source is ImageSkySource) {
    _bindImageSource(
      renderPass,
      transientsBuffer,
      fragmentShader,
      source,
      skybox.intensity,
    );
  }

  drawCompat(renderPass, 6);
}

// Binds SkyboxFrameInfo (inverse view-projection, environment rotation as a
// mat4, camera position) on the sky vertex shader.
void _bindFrameInfo(
  gpu.RenderPass renderPass,
  TransientWriter transientsBuffer,
  gpu.Shader vertexShader,
  Matrix3? environmentTransform,
  Camera camera,
  Size2D dimensions,
) {
  final inverseViewProjection = skyboxInverseViewProjection(camera, dimensions);
  bindSkyboxFrameInfo(
    renderPass,
    transientsBuffer,
    vertexShader,
    inverseViewProjection,
    camera.position,
    environmentTransform,
    farClipDepth: depthRasterOf(camera).farClipDepth,
  );
}

/// Builds the skybox transform without camera translation.
///
/// A skybox depends only on camera orientation. Removing translation before
/// inversion avoids subtracting two large float32 world positions in the
/// vertex shader.
@visibleForTesting
Matrix4 skyboxInverseViewProjection(Camera camera, Size2D dimensions) {
  final viewRotation = camera.getViewMatrix().clone()
    ..setTranslationRaw(0.0, 0.0, 0.0);
  // The sky is at infinity, so a mirror's oblique near plane clips none of it.
  // That plane gives each far corner a different w, which bends the
  // interpolated view rays.
  var skyProjection = camera.projection;
  while (skyProjection is ObliqueNearClipProjection) {
    skyProjection = skyProjection.base;
  }
  final projection = skyProjection.getProjectionMatrix(
    dimensions.width / dimensions.height,
  );
  final viewProjection = projection * viewRotation;
  return viewProjection..invert();
}

/// Binds the sky vertex shader's `SkyboxFrameInfo` from an explicit
/// [inverseViewProjection] and [cameraPosition]. Shared by the per-frame sky
/// draw (via the camera) and the offscreen bake (one call per cube face).
void bindSkyboxFrameInfo(
  gpu.RenderPass renderPass,
  TransientWriter transientsBuffer,
  gpu.Shader vertexShader,
  Matrix4 inverseViewProjection,
  Vector3 cameraPosition,
  Matrix3? environmentTransform, {
  // The clip depth the sky draws at, the far plane of the pass's depth
  // mapping (see DepthRaster.farClipDepth).
  double farClipDepth = 1.0,
}) {
  final transform = (environmentTransform ?? Matrix3.identity()).storage;
  final frameInfo = Float32List(36);
  frameInfo.setRange(0, 16, inverseViewProjection.storage);
  // environment_transform: a mat4 carrying the 3x3 rotation; std140 mat4
  // columns are 16 bytes (4 floats) each, starting at float 16.
  for (var col = 0; col < 3; col++) {
    frameInfo[16 + col * 4] = transform[col * 3];
    frameInfo[16 + col * 4 + 1] = transform[col * 3 + 1];
    frameInfo[16 + col * 4 + 2] = transform[col * 3 + 2];
  }
  frameInfo[31] = 1.0; // mat4 column 3 = (0, 0, 0, 1)
  frameInfo[32] = cameraPosition.x;
  frameInfo[33] = cameraPosition.y;
  frameInfo[34] = cameraPosition.z;
  frameInfo[35] = farClipDepth;
  renderPass.bindUniform(
    vertexShader.cachedUniformSlot('SkyboxFrameInfo'),
    transientsBuffer.emplace(ByteData.sublistView(frameInfo)),
  );
}

// Binds the built-in environment sky fragment: SkyboxInfo (blurriness +
// combined intensity + the IBL cross-fade blend) and the prefiltered-radiance
// atlases (primary plus the secondary cross-fade pair).
void _bindEnvironmentSource(
  gpu.RenderPass renderPass,
  TransientWriter transientsBuffer,
  gpu.Shader fragmentShader,
  EnvironmentSkySource source,
  EnvironmentMap environment,
  double intensity,
  EnvironmentMap environmentB,
  double blend,
) {
  // std140: blurriness/intensity/has_background/source_is_linear fill the first
  // vec4; radiance_blend starts the second, so the block rounds up to 8 floats.
  final skyboxInfo = Float32List(8);
  skyboxInfo[0] = source.blurriness;
  skyboxInfo[1] = intensity;
  skyboxInfo[2] = environment.hasBackgroundTexture ? 1.0 : 0.0;
  skyboxInfo[3] = environment.backgroundIsLinear ? 1.0 : 0.0;
  skyboxInfo[4] = blend.clamp(0.0, 1.0);
  renderPass.bindUniform(
    fragmentShader.cachedUniformSlot('SkyboxInfo'),
    transientsBuffer.emplace(ByteData.sublistView(skyboxInfo)),
  );

  // The prefiltered radiance, bound through the shared helper so the sky
  // and reflections sample identically (including the layout flag).
  EngineLightingUniforms.bindPrefilteredRadiance(
    renderPass,
    fragmentShader,
    environment,
    cubeShader: environment.usesCubeRadianceLayout,
  );
  // The secondary cross-fade environment (the `_b` specular pair). The visible
  // sky mixes toward it by radiance_blend, matching the lit IBL cross-fade.
  EngineLightingUniforms.bindSecondaryRadiance(
    renderPass,
    fragmentShader,
    environmentB,
    primary: environment,
  );
  // The full-res source equirect for a sharp background (a dummy when the
  // environment has none; the SkyboxInfo flag gates its use).
  renderPass.bindTexture(
    fragmentShader.cachedUniformSlot('environment_background'),
    environment.backgroundTexture,
    sampler: gpu.SamplerOptions(
      minFilter: gpu.MinMagFilter.linear,
      magFilter: gpu.MinMagFilter.linear,
      widthAddressMode: gpu.SamplerAddressMode.repeat,
      heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
    ),
  );
}

// Binds the screen-space image source: SkyboxImageInfo (intensity and linear
// flag) plus the image texture with its own sampler, clamped to the edges.
void _bindImageSource(
  gpu.RenderPass renderPass,
  TransientWriter transientsBuffer,
  gpu.Shader fragmentShader,
  ImageSkySource source,
  double intensity,
) {
  final info = Float32List(4);
  info[0] = intensity;
  info[1] = source.isLinear ? 1.0 : 0.0;
  renderPass.bindUniform(
    fragmentShader.cachedUniformSlot('SkyboxImageInfo'),
    transientsBuffer.emplace(ByteData.sublistView(info)),
  );
  final texture = source.image.sampledTexture!;
  final sampler = source.image.sampledSampler;
  renderPass.bindTexture(
    fragmentShader.cachedUniformSlot('source_texture'),
    texture,
    sampler: gpu.SamplerOptions(
      minFilter: sampler.minFilter,
      magFilter: sampler.magFilter,
      mipFilter: sampler.mipFilter,
      widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
      heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
      maxAnisotropy: sampler.maxAnisotropy,
    ),
  );
}
