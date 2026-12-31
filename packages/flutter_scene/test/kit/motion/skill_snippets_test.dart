import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

// The Motion snippets of the flutter_scene-kit skill, run as written.
void main() {
  const deltaSeconds = 1 / 60;

  test('springs', () {
    final hero = Node(), cameraRig = Node();
    final squash = Spring.withResponse(
      response: 0.3,
      dampingRatio: 0.4,
      value: 1,
    );
    final follow = Spring3.withResponse(response: 0.6);

    // On landing, a kick the spring absorbs.
    squash.impulse(-6);

    // Per frame.
    final y = squash.update(deltaSeconds);
    hero.scale = vm.Vector3(2 - y, y, 2 - y);
    follow.target.setFrom(hero.position);
    cameraRig.position = follow.update(deltaSeconds);

    expect(hero.scale.y, lessThan(1));
    expect(hero.scale.x, greaterThan(1));
  });

  test('timelines', () {
    final letters = [Node(), Node(), Node()];
    final cameraRig = Node(), root = Node();
    var started = false;
    var bloomBoost = 1.0;
    void startGame() => started = true;

    final intro = Timeline()
      ..stagger(
        letters.length,
        0.05,
        (i, t) => letters[i].scale = vm.Vector3.all(t),
        duration: 0.5,
        ease: Ease.outBack,
      )
      ..tweenVector3(
        start: 0.2,
        duration: 1.2,
        from: vm.Vector3(0, 6, 12),
        to: vm.Vector3(0, 2, 6),
        ease: Ease.inOutCubic,
        onUpdate: (position) => cameraRig.position = position,
      )
      ..wait(0.3)
      ..then(startGame);

    final motion = TimelineComponent([intro]);
    root.addComponent(motion);
    intro.play();

    // One-shots are dropped once they complete.
    motion.play(
      Timeline()..tweenDouble(
        duration: 0.4,
        from: 3,
        to: 1,
        ease: Ease.outExpo,
        onUpdate: (glow) => bloomBoost = glow,
      ),
    );

    motion.update(0.01);
    expect(letters.last.scale.x, closeTo(0, 1e-6));
    expect(cameraRig.position, vm.Vector3(0, 6, 12));
    expect(bloomBoost, greaterThan(1));
    motion.update(1.6);
    expect(started, isFalse);
    motion.update(0.1);
    expect(started, isTrue);
    expect(letters.last.scale.x, closeTo(1, 1e-6));
    expect(cameraRig.position, vm.Vector3(0, 2, 6));
    expect(bloomBoost, 1);
  });

  test('curves and helpers', () {
    var zoom = 1.0, heading = 0.0;
    const targetZoom = 2.0, targetHeading = 1.0, speed = 14.0, distance = 25.0;

    final sway = Wiggle(seed: 3, frequency: 0.6, amplitude: 0.05);
    final roll = sway.update(deltaSeconds);

    // Halves the distance every 0.2 seconds at any frame rate.
    zoom = damp(zoom, targetZoom, 0.2, deltaSeconds);
    heading = dampAngle(heading, targetHeading, 0.1, deltaSeconds);

    final heat = remap(speed, 8, 20, 0, 1, clamp: true);
    final fog = smoothstep(10, 40, distance);

    expect(roll.abs(), lessThanOrEqualTo(0.05));
    expect((zoom > 1, heading > 0, heat, fog), (true, true, 0.5, 0.5));
  });
}
