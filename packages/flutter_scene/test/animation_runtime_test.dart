// Covers the engine animation runtime added for authored clips: compiled
// scalar/rotation/discrete curves, loop behaviors including ping-pong,
// timeline events, and property tracks driving node state. GPU-free.

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/animation.dart' as engine;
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

      // With no weight left the property is back at rest, not stuck on the
      // last blended value.
      clip.weight = 0;
      player.update(0);
      expect(value, closeTo(10, 1e-6));
    });

    test('clips over a total weight of one share a property', () {
      final root = Node(name: 'rig');
      double value = 0;
      Animation hold(String name, double level) => Animation(
        name: name,
        propertyTracks: [
          engine.PropertyTrack(
            targetPath: '',
            property: 'components.test.value',
            kind: engine.TrackValueKind.scalar,
            evaluator: engine.LanesEvaluator([
              engine.ScalarCurve.fromKeys(
                times: [0, 1],
                values: [level, level],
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
      player.propertyBinder = (node, property, kind) =>
          engine.AnimationPropertyHandle.numeric(
            readRest: (out) => out[0] = value,
            write: (v) => value = v[0],
          );
      final low = player.createAnimationClip(hold('low', 10), root)..play();
      final high = player.createAnimationClip(hold('high', 30), root)..play();

      // Two full-weight clips split the property evenly, with no share left
      // for the rest value of 0.
      player.update(0.1);
      expect(value, closeTo(20, 1e-6));

      // Under a total of one, the rest value fills what is left.
      low.weight = 0.25;
      high.weight = 0.25;
      player.update(0.1);
      expect(value, closeTo(10 * 0.25 + 30 * 0.25, 1e-6));
    });

    test('a mask keeps a clip off the properties of nodes it excludes', () {
      final root = Node(name: 'rig');
      final lamp = Node(name: 'lamp');
      final sign = Node(name: 'sign');
      root
        ..add(lamp)
        ..add(sign);
      engine.PropertyTrack hide(String target) => engine.PropertyTrack(
        targetPath: target,
        property: 'visible',
        kind: engine.TrackValueKind.discrete,
        evaluator: engine.DiscreteEvaluator(engine.DiscreteCurve([0], [false])),
      );
      final player = engine.AnimationPlayer();
      player
          .createAnimationClip(
            Animation(
              name: 'dark',
              propertyTracks: [hide('lamp'), hide('sign')],
              duration: 1,
            ),
            root,
            mask: AnimationMask(exclude: {'sign'}),
          )
          .play();
      player.update(0.5);
      expect(lamp.visible, isFalse);
      expect(sign.visible, isTrue);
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
      component.play('slide');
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

    test('a player that has played nothing leaves its nodes alone', () {
      final (root, bone, component) = mounted();
      // Nothing played, so code is free to move the node.
      bone.localTransform = Matrix4.translationValues(7, 0, 0);
      component.update(0.1);
      expect(bone.localTransform.getTranslation().x, closeTo(7, 1e-6));

      // A clip driven from code on the same subtree is not fought either.
      final clip = root.createAnimationClip(slide())..play();
      clip.seek(0.5);
      component.update(0.1);
      root.scenePrePass(0);
      expect(bone.localTransform.getTranslation().x, closeTo(0.5, 1e-6));
    });

    test('a clip faded out hands its nodes back at rest', () {
      final (_, bone, component) = mounted();
      component.play('slide');
      component.clip('slide')!.seek(1);
      component.update(0);
      expect(bone.localTransform.getTranslation().x, closeTo(1, 1e-6));

      // The update that takes the last weight away writes the rest pose, and
      // the ones after it write nothing.
      component.clip('slide')!.weight = 0;
      component.update(0);
      expect(bone.localTransform.getTranslation().x, closeTo(0, 1e-6));
      bone.localTransform = Matrix4.translationValues(7, 0, 0);
      component.update(0);
      expect(bone.localTransform.getTranslation().x, closeTo(7, 1e-6));
    });

    test('a playing clip keeps an on-demand view drawing', () {
      final (root, _, component) = mounted();
      // ignore: invalid_use_of_internal_member
      expect(root.hasActiveWork, isFalse);
      component.play('slide');
      // ignore: invalid_use_of_internal_member
      expect(root.hasActiveWork, isTrue);
      component.pause();
      // ignore: invalid_use_of_internal_member
      expect(root.hasActiveWork, isFalse);
    });

    test('a recaptured rest keeps an edit to an undriven component', () {
      final (_, bone, component) = mounted();
      final player = component.player;
      component.play('slide');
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

  group('timeline events', () {
    Animation move(String name, List<AnimationEventMarker> events) => Animation(
      name: name,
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

    (AnimationClip, List<String>) playing(
      List<AnimationEventMarker> events, {
      AnimationLoopBehavior loop = AnimationLoopBehavior.loop,
    }) {
      final root = Node(name: 'rig')..add(Node(name: 'bone'));
      final clip = root.createAnimationClip(move('move', events));
      final fired = <String>[];
      clip.addEventListener((marker) => fired.add(marker.name));
      clip.loopBehavior = loop;
      clip.play();
      return (clip, fired);
    }

    const start = AnimationEventMarker(0, 'start');
    const mid = AnimationEventMarker(0.5, 'mid');
    const late = AnimationEventMarker(0.75, 'late');
    const end = AnimationEventMarker(1, 'end');

    test('a marker at the start fires on play and on every loop', () {
      final (clip, fired) = playing(const [start, mid]);
      clip.advance(0.25);
      expect(fired, ['start']);
      clip.advance(0.5);
      expect(fired, ['start', 'mid']);
      // 0.75 wraps to 0.25, past the start again.
      clip.advance(0.5);
      expect(fired, ['start', 'mid', 'start']);
    });

    test('a marker the head stops on fires then, and only then', () {
      final (clip, fired) = playing(const [mid]);
      clip.advance(0.5);
      expect(fired, ['mid']);
      clip.advance(0.25);
      expect(fired, ['mid']);
    });

    test('a seek fires nothing, and a marker it lands on fires next', () {
      final (clip, fired) = playing(const [start, mid, late]);
      clip.advance(0.25);
      fired.clear();

      // Jumping over the middle marker crosses nothing.
      clip.seek(0.75);
      expect(fired, isEmpty);
      clip.advance(0.125);
      expect(fired, ['late']);
      clip.advance(0.0625);
      expect(fired, ['late']);
    });

    test('a paused or scrubbed clip fires nothing', () {
      final root = Node(name: 'rig')..add(Node(name: 'bone'));
      final player = AnimationPlayer();
      final clip = player.createAnimationClip(
        move('move', const [start, mid, end]),
        root,
      );
      final fired = <String>[];
      clip.addEventListener((marker) => fired.add(marker.name));

      // An editor scrub poses with seek and a zero step.
      for (final t in [0.0, 0.5, 1.0, 0.25]) {
        clip.seek(t);
        player.update(0);
      }
      clip.pause();
      player.update(1);
      expect(fired, isEmpty);
    });

    test('a step longer than the clip fires once for each pass', () {
      final (clip, fired) = playing(const [mid]);
      clip.advance(0.25);
      expect(fired, isEmpty);
      // 0.25 to 2.75, over the marker at 0.5, 1.5 and 2.5.
      clip.advance(2.5);
      expect(fired, ['mid', 'mid', 'mid']);
      expect(clip.playbackTime, closeTo(0.75, 1e-9));

      // A stalled frame is capped at the passes it reports.
      fired.clear();
      clip.advance(1000);
      expect(
        fired.length,
        lessThanOrEqualTo(AnimationClip.maxEventPassesPerAdvance + 2),
      );
    });

    test('markers fire in the order the head meets them, backward too', () {
      final (clip, fired) = playing(const [start, mid, late]);
      clip.advance(0.875);
      expect(fired, ['start', 'mid', 'late']);

      fired.clear();
      clip.playbackTimeScale = -1;
      clip.advance(0.5);
      expect(fired, ['late', 'mid']);
    });

    test('a ping-pong fires again on the way back, the turn once', () {
      final (clip, fired) = playing(const [
        mid,
        end,
      ], loop: AnimationLoopBehavior.pingPong);
      clip.advance(0.75);
      expect(fired, ['mid']);
      // Up to the end and back down to 0.25.
      clip.advance(1);
      expect(fired, ['mid', 'end', 'mid']);
    });

    test('a clip that plays once fires its last marker as it stops', () {
      final (clip, fired) = playing(const [
        end,
      ], loop: AnimationLoopBehavior.once);
      clip.advance(2);
      expect(fired, ['end']);
      expect(clip.playing, isFalse);
      clip.advance(1);
      expect(fired, ['end']);
    });

    test('a fading clip keeps reporting, with its weight', () async {
      final root = Node(name: 'rig')..add(Node(name: 'bone'));
      final component = AnimationPlayerComponent(
        animations: [
          move('walk', const [AnimationEventMarker(0.5, 'step')]),
          move('run', const [AnimationEventMarker(0.25, 'stride')]),
        ],
      );
      root.addComponent(component);
      // ignore: invalid_use_of_internal_member
      component.mount();
      final seen = <(String, String, double)>[];
      component.events.listen(
        (e) => seen.add((e.clipName, e.marker.name, e.weight)),
      );

      component.play('walk');
      component.update(0.375);
      // Cross to run over a second, so walk is still playing as it fades.
      component.play('run', fadeDuration: 1);
      component.update(0.25);
      await Future<void>.delayed(Duration.zero);

      expect(seen.map((e) => (e.$1, e.$2)), [
        ('walk', 'step'),
        ('run', 'stride'),
      ]);
      expect(seen[0].$3, closeTo(0.75, 1e-9));
      expect(seen[1].$3, closeTo(0.25, 1e-9));
    });

    test('a state machine reports its states\' markers', () async {
      final component = AnimationStateMachineComponent(
        states: [
          MachineStateRuntime(
            'idle',
            animation: move('idle', const [AnimationEventMarker(0.5, 'blink')]),
          ),
        ],
      );
      final root = Node(name: 'rig')..add(Node(name: 'bone'));
      root.addComponent(component);
      // ignore: invalid_use_of_internal_member
      component.mount();
      final seen = <String>[];
      component.events.listen(
        (e) => seen.add('${e.clipName}.${e.marker.name}'),
      );

      component.update(0.75);
      await Future<void>.delayed(Duration.zero);
      expect(seen, ['idle.blink']);
    });
  });
}
