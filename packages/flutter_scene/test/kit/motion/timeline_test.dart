import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show Node;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  late List<String> log;
  void Function(double) tween(String name) =>
      (t) => log.add('$name ${t.toStringAsFixed(2)}');
  void Function() call(String name) =>
      () => log.add(name);
  List<String> take() {
    final taken = log;
    log = [];
    return taken;
  }

  setUp(() => log = []);

  test('runs nothing until played', () {
    final timeline = Timeline()..at(0, call('a'));
    timeline.update(1);
    expect(log, isEmpty);
    expect(timeline.time, 0);
  });

  test('poses late tweens first, then advances', () {
    final timeline = Timeline()
      ..tween(start: 0, duration: 1, onUpdate: tween('a'))
      ..tween(start: 0.5, duration: 1, onUpdate: tween('b'))
      ..play();
    timeline.update(0.25);
    expect(take(), ['b 0.00', 'a 0.25']);
    timeline.update(0.5);
    expect(take(), ['a 0.75', 'b 0.25']);
    timeline.update(0.5);
    expect(take(), ['a 1.00', 'b 0.75']);
    timeline.update(5);
    expect(take(), ['b 1.00']);
    expect(timeline.isComplete, isTrue);
    expect(timeline.time, 1.5);
    timeline.update(1);
    expect(take(), isEmpty);
  });

  test('one long delta ends everything once, in time order', () {
    var done = 0;
    final timeline = Timeline(onComplete: () => done++)
      ..at(0.7, call('late'))
      ..tween(start: 0.4, duration: 0.6, onUpdate: tween('b'))
      ..at(0, call('first'))
      ..tween(start: 0, duration: 0.5, onUpdate: tween('a'))
      ..play();
    timeline.update(100);
    expect(take(), ['b 0.00', 'first', 'a 1.00', 'late', 'b 1.00']);
    expect(done, 1);
  });

  test('a tween ending with a callback goes first, rounding aside', () {
    final timeline = Timeline()
      ..at(0.3, call('hit'))
      ..tween(start: 0.1, duration: 0.2, onUpdate: tween('a'))
      ..play();
    timeline.update(1);
    expect(take(), ['a 0.00', 'a 1.00', 'hit']);
  });

  test('zero-length tweens apply their end', () {
    final timeline = Timeline()
      ..tween(start: 0, duration: 0, onUpdate: tween('a'))
      ..tween(start: 0.5, duration: 0, onUpdate: tween('b'))
      ..play();
    timeline.update(0);
    expect(take(), ['b 0.00', 'a 1.00']);
    timeline.update(0.5);
    expect(take(), ['b 1.00']);
  });

  test('pieces with no start append, and labels name moments', () {
    final timeline = Timeline()
      ..tween(duration: 0.5, onUpdate: tween('a'))
      ..wait(0.25)
      ..label('hit')
      ..then(call('hit'))
      ..tween(duration: 1, onUpdate: tween('b'))
      ..tween(start: 0, duration: 0.1, onUpdate: tween('c'))
      ..label('early', at: 0.2);
    expect(timeline.timeOf('hit'), 0.75);
    expect(timeline.timeOf('early'), 0.2);
    expect(timeline.duration, 1.75);
    expect(() => timeline.timeOf('nope'), throwsArgumentError);
    timeline
      ..play()
      ..update(0.8);
    expect(take(), ['b 0.00', 'c 1.00', 'a 1.00', 'hit', 'b 0.05']);
  });

  test('stagger offsets each index', () {
    final timeline = Timeline()
      ..stagger(3, 0.1, (i, t) => tween('$i')(t), start: 1, duration: 0.5);
    expect(timeline.duration, closeTo(1.7, 1e-9));
    timeline.seek(1.25);
    expect(take(), ['0 0.50', '1 0.30', '2 0.10']);
  });

  test('typed tweens hit both ends exactly', () {
    final numbers = <double>[];
    final vectors = <Vector3>[];
    final colors = <Vector4>[];
    final from = Vector3(1, 2, 3);
    final timeline = Timeline()
      ..tweenDouble(
        start: 0,
        duration: 1,
        from: 0.1,
        to: 0.7,
        onUpdate: numbers.add,
      )
      ..tweenVector3(
        start: 0,
        duration: 1,
        from: from,
        to: Vector3(3, 2, 1),
        ease: Ease.inQuad,
        onUpdate: (v) => vectors.add(v.clone()),
      )
      ..tweenColor(
        start: 0,
        duration: 1,
        from: Vector4(1, 0, 0, 1),
        to: Vector4(0, 0, 1, 0),
        onUpdate: (c) => colors.add(c.clone()),
      );
    from.setZero();
    timeline
      ..seek(0)
      ..play()
      ..update(0.5)
      ..update(0.5);
    expect((numbers.first, numbers.last), (0.1, 0.7));
    expect(vectors.first, Vector3(1, 2, 3));
    expect(vectors[vectors.length - 2], Vector3(1.5, 2, 2.5));
    expect(vectors.last, Vector3(3, 2, 1));
    expect(colors[colors.length - 2], Vector4(0.5, 0, 0.5, 0.5));
    expect(colors.last, Vector4(0, 0, 1, 0));
  });

  test('seek lands on the same state from either side', () {
    var x = -1.0;
    final timeline = Timeline()
      ..tweenDouble(duration: 1, from: 0, to: 10, onUpdate: (v) => x = v)
      ..tweenDouble(duration: 1, from: 10, to: 4, onUpdate: (v) => x = v)
      ..at(0.5, call('half'))
      ..at(1.5, call('later'));
    for (final (time, expected) in [
      (0.0, 0.0),
      (1.5, 7.0),
      (0.25, 2.5),
      (2.0, 4.0),
      (1.0, 10.0),
      (-3.0, 0.0),
      (9.0, 4.0),
    ]) {
      timeline.seek(time);
      expect(x, closeTo(expected, 1e-9), reason: 'at $time');
    }
    expect(log, isEmpty);

    // Playback resumes with the callbacks at the time and after.
    timeline
      ..seek(0.5)
      ..play()
      ..update(0.1);
    expect(take(), ['half']);
    timeline
      ..seek(0.6)
      ..update(2);
    expect(take(), ['later']);
  });

  test('a seek to a tween end does not apply it again', () {
    final timeline = Timeline()
      ..tween(duration: 0.5, onUpdate: tween('a'))
      ..tween(duration: 0.5, onUpdate: tween('b'))
      ..seek(0.5);
    expect(take(), ['a 1.00', 'b 0.00']);
    timeline
      ..play()
      ..update(0.25);
    expect(take(), ['b 0.50']);
  });

  test('pause, resume, stop, replay and time scale', () {
    final timeline = Timeline(timeScale: 2)
      ..at(0, call('go'))
      ..tween(start: 0, duration: 1, onUpdate: tween('a'))
      ..play()
      ..update(0.25);
    expect(take(), ['go', 'a 0.50']);
    timeline
      ..pause()
      ..update(1);
    expect(take(), isEmpty);
    timeline
      ..timeScale = 0
      ..play()
      ..update(1);
    expect(timeline.time, 0.5);
    take();
    timeline.stop();
    expect(take(), ['a 0.00']);
    expect((timeline.time, timeline.isPlaying), (0, false));
    timeline
      ..timeScale = 1
      ..play()
      ..update(2);
    expect(take(), ['go', 'a 1.00']);
    // Playing a complete timeline starts it over.
    timeline
      ..play()
      ..update(0.5);
    expect(take(), ['go', 'a 0.50']);
    timeline
      ..replay()
      ..update(0.25);
    expect(take(), ['go', 'a 0.25']);
  });

  test('loops carry the leftover and pose late tweens again', () {
    var completions = 0;
    final timeline = Timeline(loop: true, onComplete: () => completions++)
      ..at(0, call('beat'))
      ..tween(start: 0.5, duration: 0.5, onUpdate: tween('a'))
      ..play()
      ..update(0.75);
    expect(take(), ['a 0.00', 'beat', 'a 0.50']);
    timeline.update(0.5);
    expect(take(), ['a 1.00', 'a 0.00', 'beat']);
    expect(timeline.time, 0.25);
    timeline.update(2);
    expect(take().where((entry) => entry == 'beat'), hasLength(2));
    expect(timeline.time, 0.25);
    expect((completions, timeline.isComplete), (0, false));
  });

  test('an empty timeline completes, looping or not', () {
    for (final loop in [false, true]) {
      final timeline = Timeline(loop: loop)
        ..play()
        ..update(0.1);
      expect(timeline.isComplete, isTrue);
    }
  });

  test('nested timelines interleave, scaled, and can be reused', () {
    final hit = Timeline(timeScale: 2, onComplete: call('done'))
      ..tween(duration: 1, onUpdate: tween('hit'))
      ..at(0.5, call('spark'));
    final timeline = Timeline()
      ..at(0.3, call('mid'))
      ..add(hit, start: 0)
      ..add(hit);
    expect(timeline.duration, 1);
    timeline
      ..play()
      ..update(2);
    expect(take(), [
      'hit 0.00',
      'spark',
      'mid',
      'hit 1.00',
      'done',
      'spark',
      'hit 1.00',
      'done',
    ]);
    expect(() => timeline.add(Timeline(loop: true)), throwsArgumentError);
    final doubled = Timeline()..tween(duration: 1, onUpdate: tween('a'));
    doubled.add(doubled);
    expect(doubled.duration, 2);
  });

  test('callbacks may steer their own timeline', () {
    late final Timeline timeline;
    timeline = Timeline()
      ..tween(start: 0, duration: 1, onUpdate: tween('a'))
      ..at(0.5, () => timeline.pause())
      ..at(0.6, call('after'));
    timeline
      ..play()
      ..update(0.9);
    expect(timeline.time, 0.5);
    expect(take(), ['a 0.50']);
    timeline
      ..play()
      ..update(0.2);
    expect(take(), ['after', 'a 0.70']);

    var laps = 0;
    late final Timeline again;
    again = Timeline(
      onComplete: () {
        if (++laps < 3) again.replay();
      },
    )..tween(duration: 1, onUpdate: tween('b'));
    again.play();
    for (var i = 0; i < 5; i++) {
      again.update(1);
    }
    expect(laps, 3);
    take();

    late final Timeline jumping;
    jumping = Timeline()
      ..at(0.1, () => jumping.seek(0.8))
      ..at(0.5, call('skipped'))
      ..at(0.9, call('kept'));
    jumping
      ..play()
      ..update(0.95);
    expect(jumping.time, 0.8);
    jumping.update(0.15);
    expect(take(), ['kept']);
  });

  test('refuses pieces while underway or at bad times', () {
    final timeline = Timeline()
      ..wait(1)
      ..play();
    expect(() => timeline.at(0, call('a')), throwsStateError);
    timeline.stop();
    timeline.at(0, call('a'));
    expect(() => timeline.at(-1, call('b')), throwsArgumentError);
    expect(
      () => timeline.tween(duration: double.infinity, onUpdate: (_) {}),
      throwsArgumentError,
    );
  });

  group('TimelineComponent', () {
    test('advances its timelines and drops finished one-shots', () {
      final kept = Timeline()..tween(duration: 1, onUpdate: tween('kept'));
      final component = TimelineComponent([kept]);
      Node().addComponent(component);
      expect(component.requiresContinuousTick, isFalse);
      final shot = Timeline()..tween(duration: 0.5, onUpdate: tween('shot'));
      component.play(shot);
      kept.play();
      expect(component.requiresContinuousTick, isTrue);
      component.update(0.25);
      expect(take(), ['kept 0.25', 'shot 0.50']);
      component.update(1);
      expect(take(), ['kept 1.00', 'shot 1.00']);
      expect(component.requiresContinuousTick, isFalse);

      kept.play();
      shot.play();
      component.update(0.5);
      expect(take(), ['kept 0.50']);
    });

    test('survives removal and addition during an update', () {
      final component = TimelineComponent();
      final third = Timeline()..tween(duration: 1, onUpdate: tween('third'));
      final added = Timeline()..tween(duration: 1, onUpdate: tween('added'));
      final first = Timeline()..at(1, call('first'));
      final second = Timeline()
        ..at(0.1, () {
          component
            ..remove(first)
            ..play(added);
        })
        ..wait(1);
      for (final timeline in [first, second, third]) {
        component.play(timeline);
      }
      component.update(0.5);
      expect(take(), ['third 0.50']);
      component.update(0.25);
      expect(take(), ['third 0.75', 'added 0.25']);
    });

    test('follows the node into and out of a scene', () async {
      final timeline = Timeline()..tween(duration: 1, onUpdate: (_) {});
      final component = TimelineComponent([timeline]);
      Node().addComponent(component);
      timeline.play();
      component.mount();
      await Future<void>.delayed(Duration.zero);
      component.tick(0.25);
      expect(timeline.time, 0.25);
      component.unmount();
      component.tick(0.25);
      expect(timeline.time, 0.25);
    });
  });
}
