// Covers the engine animation runtime added for authored clips: compiled
// scalar/rotation/discrete curves, loop behaviors including ping-pong,
// timeline events, and property tracks driving node state. GPU-free.

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/animation.dart' as engine;
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

engine.ScalarCurve _autoCurve(List<(double, double)> keys) =>
    engine.ScalarCurve.fromKeys(
      times: [for (final k in keys) k.$1],
      values: [for (final k in keys) k.$2],
      modes: List.filled(keys.length, engine.CurveKeyMode.bezier),
      autoModes: List.filled(keys.length, true),
    );

void main() {
  group('ScalarCurve', () {
    test('hits every key value exactly', () {
      final curve = _autoCurve([(0, 0), (1, 2), (2, 0.5)]);
      expect(curve.evaluate(0), 0);
      expect(curve.evaluate(1), closeTo(2, 1e-6));
      expect(curve.evaluate(2), closeTo(0.5, 1e-6));
    });

    test('auto-clamped tangents never overshoot neighbor values', () {
      final curve = _autoCurve([(0, 0), (1, 1), (2, 1), (3, 0)]);
      for (var t = 0.0; t <= 3.0; t += 0.01) {
        final v = curve.evaluate(t);
        expect(v, greaterThanOrEqualTo(-1e-6));
        expect(v, lessThanOrEqualTo(1 + 1e-6));
      }
    });

    test('auto-clamped interior segments are monotone', () {
      final curve = _autoCurve([(0, 0), (1, 1), (2, 4)]);
      var previous = curve.evaluate(0);
      for (var t = 0.01; t <= 2.0; t += 0.01) {
        final v = curve.evaluate(t);
        expect(v, greaterThanOrEqualTo(previous - 1e-6));
        previous = v;
      }
    });

    test('constant segments hold until the next key', () {
      final curve = engine.ScalarCurve.fromKeys(
        times: [0, 1],
        values: [3, 7],
        modes: const [engine.CurveKeyMode.constant, engine.CurveKeyMode.linear],
        autoModes: const [false, false],
      );
      expect(curve.evaluate(0.99), 3);
      expect(curve.evaluate(1), 7);
    });

    test('linear segments interpolate exactly', () {
      final curve = engine.ScalarCurve.fromKeys(
        times: [0, 2],
        values: [1, 5],
        modes: const [engine.CurveKeyMode.linear, engine.CurveKeyMode.linear],
        autoModes: const [false, false],
      );
      expect(curve.evaluate(1), closeTo(3, 1e-9));
    });

    test('flat bezier handles ease symmetrically', () {
      final curve = engine.ScalarCurve(
        [0, 1],
        [0, 1],
        const [engine.CurveKeyMode.bezier, engine.CurveKeyMode.bezier],
        Float32List.fromList([
          // key 0: in (unused), out handle a third along, flat.
          0, 0, 1 / 3, 0,
          // key 1: in handle a third back, flat; out unused.
          -1 / 3, 0, 0, 0,
        ]),
      );
      expect(curve.evaluate(0.5), closeTo(0.5, 1e-4));
      // Flat handles mean a slow start (below linear before the midpoint).
      expect(curve.evaluate(0.25), lessThan(0.25));
      expect(curve.evaluate(0.75), greaterThan(0.75));
    });
  });

  group('RotationCurve', () {
    test('linear segments slerp', () {
      final a = Quaternion.identity();
      final b = Quaternion.axisAngle(Vector3(0, 1, 0), 1.0);
      final curve = engine.RotationCurve([0, 1], [a, b], const [
        engine.CurveKeyMode.linear,
        engine.CurveKeyMode.linear,
      ], Float32List(8));
      final out = Quaternion.identity();
      expect(curve.evaluate(0.5, out), isTrue);
      final half = a.slerp(b, 0.5);
      expect(out.x, closeTo(half.x, 1e-6));
      expect(out.w, closeTo(half.w, 1e-6));
    });

    test('constant segments hold', () {
      final a = Quaternion.identity();
      final b = Quaternion.axisAngle(Vector3(0, 1, 0), 1.0);
      final curve = engine.RotationCurve([0, 1], [a, b], const [
        engine.CurveKeyMode.constant,
        engine.CurveKeyMode.linear,
      ], Float32List(8));
      final out = Quaternion.identity();
      curve.evaluate(0.99, out);
      expect(out.w, closeTo(1, 1e-6));
    });
  });

  group('DiscreteCurve', () {
    test('steps and returns null before the first key', () {
      final curve = engine.DiscreteCurve([1, 2], ['a', 'b']);
      expect(curve.evaluate(0.5), isNull);
      expect(curve.evaluate(1), 'a');
      expect(curve.evaluate(1.9), 'a');
      expect(curve.evaluate(2.5), 'b');
    });
  });

  group('clip playback', () {
    Node makeRig() {
      final root = Node(name: 'rig');
      root.add(Node(name: 'bone'));
      return root;
    }

    Animation makeMove({List<AnimationEventMarker> events = const []}) =>
        Animation(
          name: 'move',
          events: events,
          channels: [
            engine.AnimationChannel(
              bindTarget: engine.BindKey(
                nodeName: 'bone',
                property: engine.AnimationProperty.translation,
              ),
              resolver: engine.PropertyResolver.makeTranslationTimeline(
                [0, 1],
                [Vector3.zero(), Vector3(1, 0, 0)],
              ),
            ),
          ],
        );

    test('ping-pong reflects at the boundaries', () {
      final root = makeRig();
      final clip = root.createAnimationClip(makeMove());
      clip.loopBehavior = AnimationLoopBehavior.pingPong;
      clip.play();
      clip.advance(0.75);
      expect(clip.playbackTime, closeTo(0.75, 1e-9));
      clip.advance(0.5);
      // Reflected: 1.25 -> 0.75, now heading backward.
      expect(clip.playbackTime, closeTo(0.75, 1e-9));
      clip.advance(0.5);
      expect(clip.playbackTime, closeTo(0.25, 1e-9));
    });

    test('events fire when crossed, once, and across loop wraps', () {
      final root = makeRig();
      final fired = <String>[];
      final clip = root.createAnimationClip(
        makeMove(events: const [AnimationEventMarker(0.5, 'footstep')]),
      );
      clip.addEventListener((marker) => fired.add(marker.name));
      clip.loop = true;
      clip.play();
      clip.advance(0.4);
      expect(fired, isEmpty);
      clip.advance(0.2);
      expect(fired, ['footstep']);
      clip.advance(0.2);
      expect(fired, ['footstep']);
      // 0.8 -> wraps to 0.6: passes the end and the 0.5 marker again.
      clip.advance(0.8);
      expect(fired, ['footstep', 'footstep']);
    });

    test('unresolved channels are reported, resolved ones bind', () {
      final root = makeRig();
      final animation = Animation(
        name: 'partial',
        channels: [
          engine.AnimationChannel(
            bindTarget: engine.BindKey(
              nodeName: 'bone',
              property: engine.AnimationProperty.translation,
            ),
            resolver: engine.PropertyResolver.makeTranslationTimeline(
              [0],
              [Vector3.zero()],
            ),
          ),
          engine.AnimationChannel(
            bindTarget: engine.BindKey(
              nodeName: 'missing',
              property: engine.AnimationProperty.translation,
            ),
            resolver: engine.PropertyResolver.makeTranslationTimeline(
              [0],
              [Vector3.zero()],
            ),
          ),
        ],
      );
      final clip = root.createAnimationClip(animation);
      expect(clip.unresolvedTracks, hasLength(1));
      expect(clip.unresolvedTracks.single, contains('missing'));
    });
  });

  group('property tracks', () {
    test('a discrete visible track drives node visibility', () {
      final root = Node(name: 'rig');
      final lamp = Node(name: 'lamp');
      root.add(lamp);
      final animation = Animation(
        name: 'blink',
        propertyTracks: [
          engine.PropertyTrack(
            targetPath: 'lamp',
            property: 'visible',
            kind: engine.TrackValueKind.discrete,
            evaluator: engine.DiscreteEvaluator(
              engine.DiscreteCurve([0, 0.5], [true, false]),
            ),
          ),
        ],
        duration: 1,
      );
      final player = engine.AnimationPlayer();
      final clip = player.createAnimationClip(animation, root);
      clip.loop = true;
      clip.play();
      player.update(0.25);
      expect(lamp.visible, isTrue);
      player.update(0.5);
      expect(lamp.visible, isFalse);
    });

    test('numeric lanes blend as weighted deltas from the rest value', () {
      final root = Node(name: 'rig');
      double value = 10;
      final animation = Animation(
        name: 'dim',
        propertyTracks: [
          engine.PropertyTrack(
            targetPath: '',
            property: 'components.test.value',
            kind: engine.TrackValueKind.scalar,
            evaluator: engine.LanesEvaluator([
              engine.ScalarCurve.fromKeys(
                times: [0, 1],
                values: [10, 20],
                modes: const [
                  engine.CurveKeyMode.linear,
                  engine.CurveKeyMode.linear,
                ],
                autoModes: const [false, false],
              ),
            ]),
          ),
        ],
      );
      final player = engine.AnimationPlayer();
      player.propertyBinder = (node, property, kind) {
        if (property != 'components.test.value') return null;
        return engine.AnimationPropertyHandle.numeric(
          readRest: (out) => out[0] = value,
          write: (v) => value = v[0],
        );
      };
      final clip = player.createAnimationClip(animation, root);
      clip.play();
      player.update(0.5);
      expect(value, closeTo(15, 1e-6));
      clip.weight = 0.5;
      player.update(0.25); // now at t = 0.75, keyed 17.5, half weight from 10.
      expect(value, closeTo(10 + (17.5 - 10) * 0.5, 1e-6));
    });
  });

  group('rest pose', () {
    Animation slide() => Animation(
      name: 'slide',
      channels: [
        engine.AnimationChannel(
          bindTarget: engine.BindKey(
            nodeName: 'bone',
            property: engine.AnimationProperty.translation,
          ),
          resolver: engine.PropertyResolver.makeTranslationTimeline(
            [0, 1],
            [Vector3.zero(), Vector3(1, 0, 0)],
          ),
        ),
      ],
    );

    (Node, Node, AnimationPlayerComponent) mounted() {
      final root = Node(name: 'rig');
      final bone = Node(name: 'bone');
      root.add(bone);
      final component = AnimationPlayerComponent(animations: [slide()]);
      root.addComponent(component);
      // ignore: invalid_use_of_internal_member
      component.mount();
      return (root, bone, component);
    }

    test('replacing the animation set releases nodes it no longer drives', () {
      final (_, bone, component) = mounted();
      component.clip('slide')!.seek(1);
      component.update(0);
      expect(bone.localTransform.getTranslation().x, closeTo(1, 1e-6));

      component.setAnimations([]);
      // Back at rest, and no longer driven.
      expect(bone.localTransform.getTranslation().x, closeTo(0, 1e-6));
      bone.localTransform = Matrix4.translationValues(7, 0, 0);
      component.update(0);
      expect(bone.localTransform.getTranslation().x, closeTo(7, 1e-6));
    });

    test('a recaptured rest keeps an edit to an undriven component', () {
      final (_, bone, component) = mounted();
      final player = component.player;
      component.clip('slide')!.seek(1);
      component.update(0);

      // Edit the rest pose the way an editor does mid-preview.
      player.restoreRestPose();
      bone.localTransform = Matrix4.compose(
        Vector3.zero(),
        Quaternion.identity(),
        Vector3.all(2),
      );
      player.recaptureRestPose();
      component.update(0);
      expect(bone.localTransform.getTranslation().x, closeTo(1, 1e-6));
      expect(bone.localTransform.getMaxScaleOnAxis(), closeTo(2, 1e-6));
    });
  });

  group('state machine transitions', () {
    (AnimationStateMachineComponent, List<String>) machine({
      required List<String> states,
      required List<MachineTransitionRuntime> transitions,
      Map<String, bool> bools = const {},
      Set<String> triggers = const {},
    }) {
      final component = AnimationStateMachineComponent(
        states: [for (final name in states) MachineStateRuntime(name)],
        transitions: transitions,
        boolParameters: bools,
        triggerParameters: triggers,
      );
      final entered = <String>[];
      component.stateChanges.listen((change) => entered.add(change.to));
      Node(name: 'rig').addComponent(component);
      // ignore: invalid_use_of_internal_member
      component.mount();
      return (component, entered);
    }

    MachineTransitionRuntime go(
      String from,
      String to, {
      List<MachineConditionRuntime> when = const [],
    }) => MachineTransitionRuntime(
      from: from,
      to: to,
      duration: 0,
      conditions: when,
    );

    test('a chain whose conditions hold resolves in one update', () async {
      final (component, entered) = machine(
        states: ['a', 'b', 'c'],
        bools: {'go': false},
        transitions: [
          go('a', 'b', when: const [MachineConditionRuntime('go', 'eq', true)]),
          go('b', 'c'),
        ],
      );
      component.update(0.016);
      expect(component.state, 'a');

      component.setBool('go', true);
      component.update(0.016);
      expect(component.state, 'c');
      await Future<void>.delayed(Duration.zero);
      // Every state on the way is entered and reported, in order.
      expect(entered, ['a', 'b', 'c']);
    });

    test('two states that point at each other take one step an update', () {
      final (component, _) = machine(
        states: ['a', 'b'],
        transitions: [go('a', 'b'), go('b', 'a')],
      );
      component.update(0.016);
      expect(component.state, 'b');
      component.update(0.016);
      expect(component.state, 'a');
    });

    test('a trigger fires one transition of a chain, then clears', () {
      final (component, _) = machine(
        states: ['a', 'b', 'c'],
        triggers: {'jump'},
        transitions: [
          go(
            'a',
            'b',
            when: const [MachineConditionRuntime('jump', 'eq', true)],
          ),
          go(
            'b',
            'c',
            when: const [MachineConditionRuntime('jump', 'eq', true)],
          ),
        ],
      );
      component.fire('jump');
      component.update(0.016);
      expect(component.state, 'b');
      component.update(0.016);
      expect(component.state, 'b');
    });

    test('a long chain stops at the cap and carries on next update', () {
      const cap = AnimationStateMachineComponent.maxTransitionsPerUpdate;
      final names = [for (var i = 0; i < cap + 3; i++) 's$i'];
      final (component, _) = machine(
        states: names,
        transitions: [
          for (var i = 0; i + 1 < names.length; i++) go(names[i], names[i + 1]),
        ],
      );
      component.update(0.016);
      expect(component.state, 's$cap');
      component.update(0.016);
      expect(component.state, names.last);
    });
  });
}
