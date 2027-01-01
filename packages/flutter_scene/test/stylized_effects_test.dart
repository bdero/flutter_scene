// The stylized post effects: what each packs for its shader, and that every
// one names a base bundle entry in the stylized chunk. Drawing them needs a
// GPU context and is covered by the smoke scene.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_chunks.dart';

void main() {
  test('every effect draws with an entry of the stylized chunk', () {
    final effects = <PostEffect>[
      PixelationEffect(),
      HalftoneEffect(),
      DotScreenEffect(),
      GlitchEffect(),
      EdgeDetectEffect(),
      AfterimageEffect(),
      ScanlinesEffect(),
      SceneTransitionEffect(),
    ];
    final entries = <String>{};
    for (final effect in effects) {
      expect(effect.shaderChunks, [ShaderChunk.stylized]);
      // ignore: avoid_dynamic_calls
      final entry = (effect as dynamic).debugEntryName as String;
      expect(engineShaderChunkOf('base', entry), ShaderChunk.stylized);
      entries.add(entry);
    }
    expect(entries, hasLength(effects.length));
  });

  test('the effects run after tone mapping unless told otherwise', () {
    expect(PixelationEffect().insertion, PostInsertion.afterTonemap);
    expect(
      PixelationEffect(insertion: PostInsertion.beforeTonemap).insertion,
      PostInsertion.beforeTonemap,
    );
    expect(ScanlinesEffect(enabled: false).enabled, isFalse);
  });

  test('only the afterimage keeps history', () {
    expect(AfterimageEffect().keepsHistory, isTrue);
    expect(PixelationEffect().keepsHistory, isFalse);
    expect(SceneTransitionEffect().keepsHistory, isFalse);
  });

  test('pixelation, halftone, dot screen and scanlines pack their values', () {
    expect(PixelationEffect(pixelSize: 7).debugPackInfo()[0], 7);

    final halftone = HalftoneEffect(
      dotSpacing: 9,
      angle: 0.5,
      colored: false,
      strength: 0.25,
    ).debugPackInfo();
    expect(halftone.sublist(0, 4), [9, 0.5, 0, 0.25]);
    expect(HalftoneEffect().debugPackInfo()[2], 1);

    final dots = DotScreenEffect(
      dotSpacing: 5,
      angle: 1,
      strength: 0.5,
    ).debugPackInfo();
    expect(dots.sublist(0, 3), [5, 1, 0.5]);

    final lines = ScanlinesEffect(
      lineSpacing: 3,
      intensity: 0.5,
      scrollSpeed: 2,
    ).debugPackInfo();
    expect(lines.sublist(0, 3), [3, 0.5, 2]);
  });

  test('glitch and afterimage pack their values', () {
    final glitch = GlitchEffect(
      strength: 0.75,
      bands: 12,
      rate: 6,
      colorSplit: 0.5,
    ).debugPackInfo();
    expect(glitch.sublist(0, 4), [0.75, 12, 6, 0.5]);
    expect(AfterimageEffect(persistence: 0.5).debugPackInfo()[0], 0.5);
  });

  test('edge detection premultiplies its colors for its insertion', () {
    const half = Rgba(1, 0.5, 0, 0.5);
    final display = EdgeDetectEffect(
      edgeColor: half,
      backgroundColor: Rgba.white,
      backgroundMix: 1,
      threshold: 0.2,
      softness: 0.1,
      thickness: 2,
    ).debugPackInfo();
    expect(display.sublist(0, 4), [0.5, 0.25, 0, 0.5]);
    expect(display.sublist(4, 8), [1, 1, 1, 1]);
    expect(display[8], closeTo(0.2, 1e-6));
    expect(display[9], closeTo(0.1, 1e-6));
    expect(display[10], 2);
    expect(display[11], 1);

    // Before tone mapping the color is decoded to linear first.
    final linear = EdgeDetectEffect(
      edgeColor: half,
      insertion: PostInsertion.beforeTonemap,
    ).debugPackInfo();
    expect(linear[0], 0.5);
    expect(
      linear[1],
      closeTo(math.pow((0.5 + 0.055) / 1.055, 2.4) * 0.5, 1e-4),
    );
    expect(linear[3], 0.5);
  });

  test('a transition packs its style, progress and start image', () {
    final transition = SceneTransitionEffect(
      style: SceneTransitionStyle.circle,
      progress: 0.25,
      softness: 0.05,
      angle: 1.5,
      reversed: true,
      cellSize: 16,
      fromColor: const Rgba(0, 0, 0, 1),
    );
    final info = transition.debugPackInfo();
    expect(info.sublist(0, 4), [0, 0, 0, 1]);
    expect(info[4], 0.25);
    expect(info[5], SceneTransitionStyle.circle.index);
    expect(info[6], closeTo(0.05, 1e-6));
    expect(info[7], 1.5);
    // No image to start from, so the shader mixes from the color.
    expect(info[8], 0);
    expect(info[9], 16);
    expect(info[10], 1);
  });

  test('the style indices match the transition shader', () {
    expect(SceneTransitionStyle.fade.index, 0);
    expect(SceneTransitionStyle.wipe.index, 1);
    expect(SceneTransitionStyle.circle.index, 2);
    expect(SceneTransitionStyle.dissolve.index, 3);
  });

  test('hold and release track whether a frame is kept', () {
    final transition = SceneTransitionEffect();
    expect(transition.isHolding, isFalse);
    transition.hold(then: () {});
    expect(transition.isHolding, isTrue);
    transition.release();
    expect(transition.isHolding, isFalse);
  });

  test('a custom effect keeps no history unless asked', () {
    expect(PostEffect().keepsHistory, isFalse);
    expect(PostEffect(keepsHistory: true).keepsHistory, isTrue);
    expect(PostEffect().shaderChunks, isEmpty);
  });
}
