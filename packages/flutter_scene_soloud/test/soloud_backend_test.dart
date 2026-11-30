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
    expect(engine.bufferSize, 2048);
    expect(engine.renderAheadFrames, 2048);
    expect(engine.devicePeriodFrames, 512);
    expect(engine.lowLatency, isNull);
    expect(engine.masterLimiter, isFalse);
  });

  test('the render-ahead ring is sized from the mix buffer', () {
    // One buffer deep, with a device period of a quarter of the buffer
    // between 128 and 512 frames.
    for (final (buffer, period) in [
      (4096, 512),
      (2048, 512),
      (1024, 256),
      (512, 128),
      (256, 128),
      (64, 64),
    ]) {
      final engine = SoloudAudioEngine(bufferSize: buffer);
      expect(engine.renderAheadFrames, buffer, reason: 'buffer $buffer');
      expect(engine.devicePeriodFrames, period, reason: 'buffer $buffer');
    }
  });

  test('ring sizes given by the app are kept', () {
    final sized = SoloudAudioEngine(
      renderAheadFrames: 1024,
      devicePeriodFrames: 128,
    );
    expect(sized.bufferSize, 2048);
    expect(sized.renderAheadFrames, 1024);
    expect(sized.devicePeriodFrames, 128);

    expect(SoloudAudioEngine(renderAheadFrames: 0).renderAheadFrames, 0);
  });
}
