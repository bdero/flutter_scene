@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/motion_blur.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/shader_chunks.dart';

import 'support/engine_root_io.dart';

void main() {
  enterEngineRoot();

  test('motion blur is off by default', () {
    final settings = PostProcessSettings().motionBlur;
    expect(settings.enabled, isFalse);
    expect(settings.objectMotion, isFalse);
  });

  test('packs the shutter, clamp, taps and aspect correction', () {
    final info = packMotionBlurInfo(
      MotionBlurSettings()
        ..shutter = 0.5
        ..maxBlur = 0.03
        ..sampleCount = 10,
      const Size2D(1280, 720),
    );
    expect(info[0], 0.5);
    expect(info[1], closeTo(0.03, 1e-6));
    expect(info[2], 10);
    expect(info[4], 1280);
    expect(info[5], 720);
    expect(info[7], closeTo(720 / 1280, 1e-6));
  });

  test('clamps the shutter and the tap count to the shader loop bound', () {
    final settings = MotionBlurSettings();
    expect(
      packMotionBlurInfo(settings..sampleCount = 64, const Size2D(8, 8))[2],
      16,
    );
    expect(
      packMotionBlurInfo(settings..sampleCount = 0, const Size2D(8, 8))[2],
      1,
    );
    expect(packMotionBlurInfo(settings..shutter = 3, const Size2D(8, 8))[0], 1);
  });

  test('the shader loop bound matches the Dart cap', () {
    final source = File(
      'shaders/flutter_scene_motion_blur.frag',
    ).readAsStringSync();
    expect(source, contains('const int kMaxSamples = $kMaxMotionBlurSamples;'));
  });

  test('the pass asks for velocity only with object motion', () {
    final settings = MotionBlurSettings();
    final pass = MotionBlurPass(settings);
    expect(pass.inputs, {RenderInput.depth});
    settings.objectMotion = true;
    expect(pass.inputs, {RenderInput.depth, RenderInput.velocity});
  });

  test('its shader is a chunk a page fetches on use', () {
    expect(
      engineShaderChunkOf('base', 'MotionBlurFragment'),
      ShaderChunk.motionBlur,
    );
    expect(ShaderChunk.effects, contains(ShaderChunk.motionBlur));
  });
}
