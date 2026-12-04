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
import 'package:scene_world_3d/src/material/engine_lighting.dart';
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
    'caches sun/no-sun templates and patches per-draw fields over dirty scratch',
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
      final sunTemplate = lighting.fragInfoTemplateWithSun;
      expect(sunTemplate, isNotNull);
      expect(lighting.fragInfoTemplateNoSun, isNull);
      expect(scratch[EngineLightingUniforms.fadeIndex], 1.0);
      expect(scratch[48], closeTo(3.0, 1e-6)); // sun color.r * intensity
      expect(scratch[36], 1.0); // parallax center.x
      expect(scratch[39], 1.0); // parallax active
      expect(scratch[40], 4.0); // parallax extents.x
      expect(scratch[168], 2.0); // modelScaleX
      expect(scratch[169], 3.0); // modelScaleY
      expect(scratch[170], 4.0); // modelScaleZ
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
      final noSunTemplate = lighting.fragInfoTemplateNoSun;
      expect(noSunTemplate, isNotNull);
      expect(identical(lighting.fragInfoTemplateWithSun, sunTemplate), isTrue);
      for (var i = 36; i <= 51; i++) {
        expect(scratch[i], 0.0, reason: 'slot $i must be zeroed');
      }
      expect(scratch[168], 1.0);

      // Mid-pass transmissionFilterBandCount updates without invalidating templates.
      lighting.transmissionFilterBandCount = 5;
      EngineLightingUniforms.packInto(scratch, lighting, envPlain);
      expect(scratch[33], 5.0);
      expect(identical(lighting.fragInfoTemplateWithSun, sunTemplate), isTrue);
      expect(identical(lighting.fragInfoTemplateNoSun, noSunTemplate), isTrue);
    },
    skip: gpuSkip,
  );

  test('multi-view Lighting instances keep independent templates', () {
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
    final t0 = view0.fragInfoTemplateNoSun;
    expect(scratch[18], 1.5);

    EngineLightingUniforms.packInto(scratch, view1, env);
    final t1 = view1.fragInfoTemplateNoSun;
    expect(scratch[18], 2.5);

    EngineLightingUniforms.packInto(scratch, view0, env);
    expect(scratch[18], 1.5);
    expect(identical(view0.fragInfoTemplateNoSun, t0), isTrue);
    expect(identical(view1.fragInfoTemplateNoSun, t1), isTrue);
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
}
