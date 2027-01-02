@TestOn('vm')
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_gpu_shaders/environment.dart' show findImpellerC;
import 'package:flutter_scene/scene.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/custom_render_pass.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

void main() {
  final gpuSkip = gpuAvailable() ? false : 'no GPU context in this environment';

  group('RenderTargetFormat and mipmapped descriptors', () {
    test('resolveRenderTargetFormat maps every enum value safely', () {
      expect(
        resolveRenderTargetFormat(RenderTargetFormat.rgba16Float),
        gpu.PixelFormat.r16g16b16a16Float,
      );
      expect(
        resolveRenderTargetFormat(RenderTargetFormat.rgba8),
        gpu.PixelFormat.r8g8b8a8UNormInt,
      );
      expect(
        resolveRenderTargetFormat(RenderTargetFormat.r32Float),
        gpu.PixelFormat.r32Float,
      );
      for (final format in [
        RenderTargetFormat.r16Float,
        RenderTargetFormat.r16g16Float,
        RenderTargetFormat.r11g11b10Float,
      ]) {
        final resolved = resolveRenderTargetFormat(format);
        expect(gpu.PixelFormat.values, contains(resolved));
      }
    });

    test('every RenderTargetFormat resolves to a renderable format', () {
      for (final format in RenderTargetFormat.values) {
        expect(
          resolveRenderTargetFormat(format).isSampleOnly,
          isFalse,
          reason: format.name,
        );
      }
    });

    test('a transient target allocates in every RenderTargetFormat', () {
      final pool = TransientTexturePool()..beginFrame();
      for (final format in RenderTargetFormat.values) {
        final resolved = resolveRenderTargetFormat(format);
        expect(
          pool
              .acquire(
                TransientTextureDescriptor.color(
                  width: 8,
                  height: 8,
                  format: resolved,
                  debugName: format.name,
                ),
              )
              .format,
          resolved,
          reason: format.name,
        );
      }
    }, skip: gpuSkip);

    test('maxMipLevelCount computes full pyramid counts', () {
      expect(maxMipLevelCount(1, 1), 1);
      expect(maxMipLevelCount(2, 2), 2);
      expect(maxMipLevelCount(64, 32), 7);
      expect(maxMipLevelCount(256, 256), 9);
    });

    test('TransientTextureDescriptor distinguishes mipLevelCount', () {
      const a = TransientTextureDescriptor.color(
        width: 128,
        height: 128,
        format: gpu.PixelFormat.r16g16b16a16Float,
        mipLevelCount: 1,
        debugName: 'target',
      );
      const b = TransientTextureDescriptor.color(
        width: 128,
        height: 128,
        format: gpu.PixelFormat.r16g16b16a16Float,
        mipLevelCount: 4,
        debugName: 'target',
      );
      expect(a, isNot(equals(b)));
      expect(a.hashCode, isNot(equals(b.hashCode)));
    });
  });

  group('RenderInput.velocity and PostCameraPrevInfo', () {
    test('packPostCameraPrevInfo packs std140 mat4 + 3 vec4 layout', () {
      final camera = PerspectiveCamera(
        position: Vector3(0, 1, 5),
        target: Vector3(0, 0, 0),
      );
      const size = ui.Size(640, 480);
      final prevVp = camera.getViewTransform(size.toSize2D());
      final bytes = packPostCameraPrevInfo(
        camera: camera,
        dimensions: size.toSize2D(),
        previousViewProjection: prevVp,
        currentJitterNdc: Vector2(0.001, -0.002),
        previousJitterNdc: Vector2(-0.001, 0.002),
        hasVelocityTexture: true,
      );
      expect(bytes.lengthInBytes, 28 * 4);
      final floats = bytes.buffer.asFloat32List(
        bytes.offsetInBytes,
        bytes.lengthInBytes ~/ 4,
      );
      // Projection scaleX / scaleY positive, far > near.
      expect(floats[16], greaterThan(0.0));
      expect(floats[17], greaterThan(0.0));
      expect(floats[18], greaterThan(floats[19]));
      // Jitter params preserved.
      expect(floats[20], closeTo(0.001, 1e-6));
      expect(floats[21], closeTo(-0.002, 1e-6));
      expect(floats[22], closeTo(-0.001, 1e-6));
      expect(floats[23], closeTo(0.002, 1e-6));
      // Perspective flag 0, velocity flag 1.
      expect(floats[26], 0.0);
      expect(floats[27], 1.0);
    });

    test(
      'RenderInput includes velocity, SubSceneDepthMode, and MipmapFilter',
      () {
        expect(RenderInput.values, contains(RenderInput.velocity));
        expect(
          SubSceneDepthMode.values,
          containsAll([
            SubSceneDepthMode.clear,
            SubSceneDepthMode.loadSceneDepth,
            SubSceneDepthMode.none,
          ]),
        );
        expect(
          MipmapFilter.values,
          containsAll([
            MipmapFilter.box,
            MipmapFilter.tent13,
            MipmapFilter.tent13Karis,
          ]),
        );
      },
    );
  });

  group('applyShader default sampler', () {
    test('32-bit float textures are not filtered linearly', () {
      expect(passTextureFiltersLinearly(gpu.PixelFormat.r32Float), isFalse);
      expect(
        passTextureFiltersLinearly(gpu.PixelFormat.r32g32b32a32Float),
        isFalse,
      );
      expect(
        passTextureFiltersLinearly(gpu.PixelFormat.r16g16b16a16Float),
        isTrue,
      );
      expect(
        passTextureFiltersLinearly(gpu.PixelFormat.r8g8b8a8UNormInt),
        isTrue,
      );
    });
  });

  group('RenderTexture mipmap configuration', () {
    test('generateMipmaps defaults to false and sets linear mipFilter', () {
      final plain = RenderTexture(width: 64, height: 64);
      expect(plain.generateMipmaps, isFalse);
      expect(plain.sampledSampler.mipFilter, gpu.MipFilter.nearest);

      final mipped = RenderTexture(
        width: 64,
        height: 64,
        generateMipmaps: true,
      );
      expect(mipped.generateMipmaps, isTrue);
      expect(mipped.sampledSampler.mipFilter, gpu.MipFilter.linear);

      final overrideNearest = RenderTexture(
        width: 64,
        height: 64,
        generateMipmaps: true,
        sampling: const RenderTextureSampling(mipFilter: gpu.MipFilter.nearest),
      );
      expect(overrideNearest.sampledSampler.mipFilter, gpu.MipFilter.nearest);
    });
  });

  group('motion_vectors.glsl shader compilation', () {
    test(
      'compiles cleanly across Metal, Vulkan, and GLES3 via impellerc',
      () async {
        final impellerc = (await findImpellerC()).toFilePath();
        final tempDir = Directory.systemTemp.createTempSync('motion_vec_test_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final fragFile = File('${tempDir.path}/motion_test.frag');
        fragFile.writeAsStringSync('''
#version 460 core
precision highp float;

#include <motion_vectors.glsl>

uniform PostCameraPrevInfo {
  mat4 current_to_previous_view_projection;
  vec4 projection_params;
  vec4 jitter_params;
  vec4 projection_offset;
} prev_info;

uniform sampler2D depth_tex;
uniform sampler2D velocity_tex;

in vec2 v_uv;
layout(location = 0) out vec4 frag_color;
layout(location = 1) out vec4 frag_motion;

void main() {
  float d = textureLod(depth_tex, v_uv, 0.0).r;
  vec2 motion = SampleMotionVector(
      v_uv,
      d,
      velocity_tex,
      prev_info.current_to_previous_view_projection,
      prev_info.projection_params,
      prev_info.jitter_params,
      prev_info.projection_offset);
  vec2 prev_uv = ReprojectUv(v_uv, motion);
  float valid = IsValidReprojectionUv(prev_uv) ? 1.0 : 0.0;
  frag_color = vec4(prev_uv, valid, 1.0);
  frag_motion = vec4(motion, d, 1.0);
}
''');

        final shaderIncludeDir = Directory('shaders').absolute.path;
        for (final target in [
          ['--metal-desktop'],
          ['--vulkan'],
          ['--opengl-es', '--gles-language-version=300'],
        ]) {
          final outSl = '${tempDir.path}/out_${target.first}.sl';
          final outSpirv = '${tempDir.path}/out_${target.first}.spv';
          final result = Process.runSync(impellerc, [
            ...target,
            '--input=${fragFile.path}',
            '--input-type=frag',
            '--sl=$outSl',
            '--spirv=$outSpirv',
            '--include=$shaderIncludeDir',
          ]);
          expect(
            result.exitCode,
            0,
            reason:
                'impellerc failed for ${target.join(' ')}: ${result.stderr}',
          );
        }
      },
    );
  });
}
