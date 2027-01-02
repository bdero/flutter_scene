// Tests EngineLightingUniforms.packInto cached FragInfo templates across
// per-draw patches, dirty scratch buffers, multi-view isolation, and mid-pass
// scene-color mutations.
//
// ignore_for_file: implementation_imports

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/engine_lighting.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

void main() {
  final gpuSkip = (kIsWeb || gpuAvailable()) ? false : 'Requires a GPU device.';

  setUpAll(() async {
    if (kIsWeb) {
      await gpu.initializeGpuBackend();
    }
  });

  test(
    'packs sun and no-sun draws and patches per-draw fields over dirty scratch',
    () {
      final envPlain = EnvironmentMap.empty();
      final envBox = EnvironmentMap.empty()
        ..parallaxBoxCenter = Vector3(1.0, 2.0, 3.0)
        ..parallaxBoxHalfExtents = Vector3(4.0, 5.0, 6.0);
      final sun = DirectionalLight(
        direction: Vector3(0.0, -1.0, 0.0),
        color: Vector3(1.0, 0.9, 0.8),
        intensity: 3.0,
        channelMask: 0x01,
      );
      final lighting = Lighting(
        environmentMap: envPlain,
        directionalLight: sun,
        environmentIntensity: 1.5,
        cameraPosition: Vector3(2.0, 3.0, 4.0),
        time: 2.25,
      );
      final scratch = Float32List(EngineLightingUniforms.fragInfoFloatCount)
        ..fillRange(0, EngineLightingUniforms.fragInfoFloatCount, 99.0);

      // First pack with sun + parallax box.
      EngineLightingUniforms.packInto(
        scratch,
        lighting,
        envBox,
        nodeChannelMask: 0x01,
        modelScaleX: 2.0,
        modelScaleY: 3.0,
        modelScaleZ: 4.0,
      );
      expect(scratch[EngineLightingUniforms.fadeIndex], 1.0);
      expect(scratch[48], closeTo(3.0, 1e-6)); // sun color.r * intensity
      expect(scratch[36], 1.0); // parallax center.x
      expect(scratch[39], 1.0); // parallax active
      expect(scratch[40], 4.0); // parallax extents.x
      expect(scratch[168], 2.0); // modelScaleX
      expect(scratch[169], 3.0); // modelScaleY
      expect(scratch[170], 4.0); // modelScaleZ
      expect(scratch[171], 1.0); // nodeChannelMask 0x01
      expect(scratch[18], 2.25); // time

      // Subsequent pack without parallax box and masked out of sun must zero
      // both parallax [36..43] and directional light [44..51] over dirty scratch.
      EngineLightingUniforms.packInto(
        scratch,
        lighting,
        envPlain,
        nodeChannelMask: 0x02,
        modelScaleX: 1.0,
        modelScaleY: 1.0,
        modelScaleZ: 1.0,
      );
      for (var i = 36; i <= 51; i++) {
        expect(scratch[i], 0.0, reason: 'slot $i must be zeroed');
      }
      expect(scratch[168], 1.0);
      expect(scratch[171], 2.0); // nodeChannelMask 0x02

      // 24-bit channel masks round-trip cleanly through float32 model_scale.w,
      // and higher/signed bits are masked to the low 24 bits.
      for (final (mask, expected) in const [
        (0, 0.0),
        (0xABCDEF, 0xABCDEF * 1.0),
        (0xFFFFFF, 0xFFFFFF * 1.0),
        (0x1ABCDEF, 0xABCDEF * 1.0),
        (-1, 0xFFFFFF * 1.0),
      ]) {
        EngineLightingUniforms.packInto(
          scratch,
          lighting,
          envPlain,
          nodeChannelMask: mask,
        );
        expect(scratch[171], expected);
      }

      // A mid-pass transmissionFilterBandCount change reaches the next pack.
      lighting.transmissionFilterBandCount = 5;
      EngineLightingUniforms.packInto(scratch, lighting, envPlain);
      expect(scratch[33], 5.0);
    },
    skip: gpuSkip,
  );

  test('interleaved Lighting instances pack their own views', () {
    final env = EnvironmentMap.empty();
    final view0 = Lighting(
      environmentMap: env,
      environmentIntensity: 1.0,
      viewportSize: const Size2D(800, 600),
      time: 1.5,
    );
    final view1 = Lighting(
      environmentMap: env,
      environmentIntensity: 2.5,
      viewportSize: const Size2D(400, 300),
      time: 2.5,
    );
    final scratch = Float32List(EngineLightingUniforms.fragInfoFloatCount);

    EngineLightingUniforms.packInto(scratch, view0, env);
    expect(scratch[18], 1.5);

    EngineLightingUniforms.packInto(scratch, view1, env);
    expect(scratch[18], 2.5);

    EngineLightingUniforms.packInto(scratch, view0, env);
    expect(scratch[18], 1.5);
  }, skip: gpuSkip);

  test(
    'mid-pass opaqueSceneColor and filteredSceneColor mutations patch live',
    () {
      final env = EnvironmentMap.empty();
      final opaqueTex = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        64,
        32,
      );
      final filteredTex = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        64,
        16,
      );
      addTearDown(() {
        gpu.gpuHost.releaseTexture(opaqueTex);
        gpu.gpuHost.releaseTexture(filteredTex);
      });
      final lighting = Lighting(
        environmentMap: env,
        directionalLight: DirectionalLight(),
      );
      final scratch = Float32List(EngineLightingUniforms.fragInfoFloatCount);

      EngineLightingUniforms.packInto(scratch, lighting, env);
      expect(scratch[16], 0.0);
      expect(scratch[32], 0.0);

      lighting.opaqueSceneColor = opaqueTex;
      lighting.filteredSceneColor = filteredTex;
      lighting.transmissionFilterBandCount = 3;
      EngineLightingUniforms.packInto(scratch, lighting, env);
      expect(scratch[16], 1.0);
      expect(scratch[32], 1.0);
      expect(scratch[33], 3.0);
      expect(scratch[34], closeTo(1.0 / 64.0, 1e-6));
      expect(scratch[35], closeTo(1.0 / 16.0, 1e-6));

      lighting.filteredSceneColor = null;
      lighting.transmissionFilterBandCount = 0;
      EngineLightingUniforms.packInto(scratch, lighting, env);
      expect(scratch[16], 1.0);
      expect(scratch[32], 0.0);
      expect(scratch[33], 0.0);
      expect(scratch[34], 0.0);
      expect(scratch[35], 0.0);
    },
    skip: gpuSkip,
  );

  // ssao_lighting.w, the sun contact-shadow switch.
  const contactShadowsIndex = 167;

  test('an opted-out draw clears the contact-shadow flag without touching the '
      'template the next draw copies', () {
    final env = EnvironmentMap.empty();
    final lighting = Lighting(
      environmentMap: env,
      directionalLight: DirectionalLight(direction: Vector3(0.0, -1.0, 0.0)),
      ssaoContactShadows: true,
    );
    final scratch = Float32List(EngineLightingUniforms.fragInfoFloatCount);

    EngineLightingUniforms.packInto(scratch, lighting, env);
    expect(scratch[contactShadowsIndex], 1.0);

    EngineLightingUniforms.packInto(
      scratch,
      lighting,
      env,
      receivesContactShadows: false,
    );
    expect(scratch[contactShadowsIndex], 0.0);

    // Same Lighting, so the template is reused and the opt-out must not leak.
    EngineLightingUniforms.packInto(scratch, lighting, env);
    expect(scratch[contactShadowsIndex], 1.0);
  }, skip: gpuSkip);

  test('the opt-out never turns contact shadows on', () {
    final env = EnvironmentMap.empty();
    final lighting = Lighting(environmentMap: env);
    final scratch = Float32List(EngineLightingUniforms.fragInfoFloatCount);

    EngineLightingUniforms.packInto(scratch, lighting, env);
    expect(scratch[contactShadowsIndex], 0.0);
    EngineLightingUniforms.packInto(
      scratch,
      lighting,
      env,
      receivesContactShadows: false,
    );
    expect(scratch[contactShadowsIndex], 0.0);
  }, skip: gpuSkip);
}
