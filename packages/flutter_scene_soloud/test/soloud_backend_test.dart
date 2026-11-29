// Backend-registry wiring. Engine construction never touches the native
// SoLoud runtime (initialization happens lazily on load), so this runs
// without audio hardware.

import 'package:flutter_scene/fscene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('registerSoloudAudioBackend realizes an engine from its config', () {
    registerSoloudAudioBackend();
    final registry = defaultComponentRegistry();
    final document = SceneDocument();

    final spec = ComponentSpec(
      'audioEngine',
      properties: {
        'backend': const StringValue('soloud'),
        'config': MapValue({
          'maxActiveVoices': const IntValue(48),
          'pauseWhenBackgrounded': const BoolValue(false),
          'bufferSize': const IntValue(512),
          'renderAheadFrames': const IntValue(2048),
          'devicePeriodFrames': const DoubleValue(256),
          'lowLatency': const BoolValue(false),
          'masterLimiter': const BoolValue(true),
        }),
      },
    );

    final engine =
        registry.realize(spec, RealizeContext(document)) as SoloudAudioEngine;
    expect(engine.maxActiveVoices, 48);
    expect(engine.pauseWhenBackgrounded, isFalse);
    expect(engine.bufferSize, 512);
    expect(engine.renderAheadFrames, 2048);
    expect(engine.devicePeriodFrames, 256);
    expect(engine.lowLatency, isFalse);
    expect(engine.masterLimiter, isTrue);

    final serialized = registry.serialize(engine, SerializeContext(document))!;
    expect(serialized.type, 'audioEngine');
    expect((serialized.properties['backend']! as StringValue).value, 'soloud');
  });

  test('options a config leaves out keep their defaults', () {
    registerSoloudAudioBackend();
    final engine =
        defaultComponentRegistry().realize(
              ComponentSpec(
                'audioEngine',
                properties: {'backend': const StringValue('soloud')},
              ),
              RealizeContext(SceneDocument()),
            )
            as SoloudAudioEngine;

    expect(engine.maxActiveVoices, 32);
    expect(engine.pauseWhenBackgrounded, isTrue);
    expect(engine.bufferSize, isNull);
    expect(engine.renderAheadFrames, isNull);
    expect(engine.devicePeriodFrames, isNull);
    expect(engine.lowLatency, isNull);
    expect(engine.masterLimiter, isFalse);
  });
}
