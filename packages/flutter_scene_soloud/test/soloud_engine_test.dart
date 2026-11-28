// SoloudAudioEngine before it loads, when it has not touched the native
// SoLoud engine yet, so this runs without an audio device.

import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('system is null until the engine has loaded', () {
    expect(SoloudAudioEngine().system, isNull);
  });

  test('a bus created before the engine loaded has no native bus yet', () {
    final engine = SoloudAudioEngine();
    final sfx = engine.createBus('sfx')..volume = 0.5;

    expect((sfx as SoloudAudioBus).bus, isNull);
    expect(sfx.volume, 0.5);
    expect(sfx.parent, same(engine.masterBus));
    expect((engine.masterBus as SoloudAudioBus).bus, isNull);
  });
}
