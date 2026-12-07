// Tests that Material.receivesContactShadows clears the sun contact-shadow
// flag for its own draw only, on top of the cached FragInfo templates.
//
// ignore_for_file: implementation_imports

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/material/engine_lighting.dart';
import 'package:vector_math/vector_math.dart';

// ssao_lighting.w: the sun contact-shadow switch.
const _contactShadowsIndex = 167;

// Packing needs only a GPU context (the environment's placeholder textures),
// not the static resources `Scene()` waits for.
bool _gpuContextAvailable() {
  try {
    EnvironmentMap.empty();
    return true;
  } catch (_) {
    return false;
  }
}

void main() {
  final gpuSkip = (kIsWeb || _gpuContextAvailable())
      ? false
      : 'Requires a GPU device.';

  setUpAll(() async {
    if (kIsWeb) {
      await gpu.initializeGpuBackend();
    }
  });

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
    expect(scratch[_contactShadowsIndex], 1.0);

    EngineLightingUniforms.packInto(
      scratch,
      lighting,
      env,
      receivesContactShadows: false,
    );
    expect(scratch[_contactShadowsIndex], 0.0);

    // Same Lighting, so the template is reused: the opt-out must not leak.
    EngineLightingUniforms.packInto(scratch, lighting, env);
    expect(scratch[_contactShadowsIndex], 1.0);
  }, skip: gpuSkip);

  test('the opt-out never turns contact shadows on', () {
    final env = EnvironmentMap.empty();
    final lighting = Lighting(environmentMap: env);
    final scratch = Float32List(EngineLightingUniforms.fragInfoFloatCount);

    EngineLightingUniforms.packInto(scratch, lighting, env);
    expect(scratch[_contactShadowsIndex], 0.0);
    EngineLightingUniforms.packInto(
      scratch,
      lighting,
      env,
      receivesContactShadows: false,
    );
    expect(scratch[_contactShadowsIndex], 0.0);
  }, skip: gpuSkip);
}
