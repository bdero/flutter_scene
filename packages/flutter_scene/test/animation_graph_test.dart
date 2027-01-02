// The animation graph: what each node gives its clips, how a state machine
// moves between states, and what a description of it says. GPU-free.

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/animation/graph/blend_space.dart' show BlendPlane;
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/animation_poses.dart';

void main() {
  late Node root;
  late Node bone;

  setUp(() => (root, bone) = slideRig());

  AnimationGraphComponent play(AnimationGraph graph) {
    final component = AnimationGraphComponent(graph);
    root.addComponent(component);
    // ignore: invalid_use_of_internal_member
    component.mount();
    return component;
  }

  double x() => bone.position.x;

  AnimationClip clipNamed(AnimationGraphComponent component, String name) =>
      component.player.getClipByName(name)!;

  test('a graph of one clip poses as the clip does', () {
    final graph = AnimationGraph(
      root: AnimationClipNode(slideClip('walk', 0, 4)),
    );
    final component = play(graph);
    component.update(0.25);
    expect(x(), closeTo(1, 1e-6));
    component.update(1);
    expect(x(), closeTo(1, 1e-6));
  });

  test('a graph that stops hands its nodes back at rest', () {
    bone.position = Vector3(3, 0, 0);
    final component = play(
      AnimationGraph(root: AnimationClipNode(holdClip('a', 8))),
    );
    component.update(0.1);
    expect(x(), closeTo(8, 1e-6));
    component.stop();
    component.update(0.1);
    expect(x(), closeTo(3, 1e-6));
    bone.position = Vector3(5, 0, 0);
    component.update(0.1);
    expect(x(), closeTo(5, 1e-6));
  });

  group('blend spaces', () {
    test('a line blends the two either side', () {
      final graph = AnimationGraph();
      final speed = graph.number('speed');
      graph.root = AnimationBlendSpace1D(speed, {
        // Out of order on purpose.
        4: AnimationClipNode(holdClip('run', 40)),
        0: AnimationClipNode(holdClip('idle', 0)),
        1: AnimationClipNode(holdClip('walk', 10)),
      });
      final component = play(graph);
      for (final (value, expected) in [
        (-1.0, 0.0),
        (0.5, 5.0),
        (1.0, 10.0),
        (2.5, 25.0),
        (9.0, 40.0),
      ]) {
        speed.value = value;
        component.update(0.01);
        expect(x(), closeTo(expected, 1e-5), reason: 'at $value');
      }
    });

    test('in step, every clip goes round in the blended time', () {
      final graph = AnimationGraph();
      final speed = graph.number('speed', value: 0.25);
      graph.root = AnimationBlendSpace1D(speed, {
        0: AnimationClipNode(slideClip('walk', 0, 1)),
        1: AnimationClipNode(slideClip('run', 0, 1, length: 0.5)),
      });
      final component = play(graph);
      // 1 s and 0.5 s at 3 to 1 go round in 0.875 s.
      component.update(0.875 / 2);
      expect(clipNamed(component, 'walk').playbackTime, closeTo(0.5, 1e-9));
      expect(clipNamed(component, 'run').playbackTime, closeTo(0.25, 1e-9));
      speed.value = 0.9;
      for (var i = 0; i < 200; i++) {
        component.update(0.013);
      }
      expect(
        clipNamed(component, 'walk').playbackTime,
        closeTo(clipNamed(component, 'run').playbackTime * 2, 1e-6),
      );
    });

    test('smoothing eases into a change, and not into the start', () {
      final graph = AnimationGraph();
      final amount = graph.number('amount', value: 1);
      graph.root = AnimationBlendNode(
        AnimationClipNode(holdClip('a', 0)),
        AnimationClipNode(holdClip('b', 1)),
        amount,
        smoothing: 0.5,
      );
      final component = play(graph);
      component.update(0.1);
      expect(x(), closeTo(1, 1e-6));
      amount.value = 0;
      component.update(0.5);
      expect(x(), closeTo(0.367879, 1e-5));
    });

    test('only the heavier of a walk and a run reports a step', () async {
      const step = [AnimationEventMarker(0.1, 'step')];
      final graph = AnimationGraph();
      final speed = graph.number('speed', value: 0.3);
      graph.root = AnimationBlendSpace1D(speed, {
        0: AnimationClipNode(holdClip('walk', 0, events: step)),
        1: AnimationClipNode(holdClip('run', 1, events: step)),
      });
      final component = play(graph);
      final heard = <String>[];
      component.events.listen((event) => heard.add(event.clipName));
      component.update(0.5);
      speed.value = 0.8;
      component.update(1);
      await Future<void>.delayed(Duration.zero);
      expect(heard, ['walk', 'run']);
    });

    test('a plane weighs the corners of the triangle around a point', () {
      final graph = AnimationGraph();
      final sideways = graph.number('sideways');
      final ahead = graph.number('ahead');
      graph.root = AnimationBlendSpace2D(sideways, ahead, {
        (0, 0): AnimationClipNode(holdClip('idle', 0)),
        (1, 0): AnimationClipNode(holdClip('right', 10)),
        (0, 1): AnimationClipNode(holdClip('ahead', 100)),
      });
      final component = play(graph);
      sideways.value = 0.25;
      ahead.value = 0.5;
      component.update(0.01);
      expect(x(), closeTo(0.25 * 10 + 0.5 * 100, 1e-4));
      // Past the far edge, the nearest point on it.
      sideways.value = 1;
      ahead.value = 1;
      component.update(0.01);
      expect(x(), closeTo((10 + 100) / 2, 1e-4));
    });

    test('a grid is covered once, with no jump between triangles', () {
      final points = [
        for (var i = -2; i <= 2; i++)
          for (var j = -2; j <= 2; j++) Vector2(i / 2, j * 3),
      ];
      final plane = BlendPlane(points);
      expect(plane.triangles, hasLength(32));
      final weights = List.filled(points.length, 0.0);
      var last = List.filled(points.length, 0.0);
      for (var step = 0; step <= 400; step++) {
        final at = Vector2(-1.2 + step * 0.006, 7 - step * 0.033);
        plane.weigh(at, weights);
        expect(weights.fold(0.0, (a, b) => a + b), closeTo(1, 1e-9));
        expect(weights.every((w) => w >= 0), isTrue);
        final inside = at.x.abs() <= 1 && at.y.abs() <= 6;
        if (inside) {
          final back = Vector2.zero();
          for (var i = 0; i < points.length; i++) {
            back.add(points[i] * weights[i]);
          }
          expect(back.x, closeTo(at.x, 1e-5));
          expect(back.y, closeTo(at.y, 1e-5));
        }
        if (step > 0) {
          for (var i = 0; i < points.length; i++) {
            expect((weights[i] - last[i]).abs(), lessThan(0.06));
          }
        }
        last = [...weights];
      }
    });

    test('points on a line, and one on its own, still blend', () {
      final line = BlendPlane([Vector2(2, 2), Vector2(0, 0), Vector2(1, 1)]);
      expect(line.triangles, isEmpty);
      final weights = List.filled(3, 0.0);
      line.weigh(Vector2(1.5, 1.5), weights);
      expect(weights[0], closeTo(0.5, 1e-6));
      expect(weights[1], 0);
      expect(weights[2], closeTo(0.5, 1e-6));
      final one = [0.0];
      BlendPlane([Vector2(3, 3)]).weigh(Vector2.zero(), one);
      expect(one, [1]);
    });
  });

  group('layers and one shots', () {
    test('a layer goes over its base by its weight and mask', () {
      final hand = Node(name: 'hand');
      bone.add(hand);
      final graph = AnimationGraph();
      final amount = graph.number('amount', value: 0.5);
      graph.root = AnimationLayersNode(AnimationClipNode(holdClip('walk', 2)), [
        AnimationLayer(AnimationClipNode(holdClip('wave', 10)), weight: amount),
        AnimationLayer(
          AnimationClipNode(holdClip('grip', 7, bone: 'hand')),
          mask: AnimationMask(exclude: {'hand'}),
        ),
      ]);
      final component = play(graph);
      component.update(0.1);
      expect(x(), closeTo(6, 1e-6));
      expect(hand.position.x, 0);
      amount.value = 1;
      component.update(0.1);
      expect(x(), closeTo(10, 1e-6));
    });

    test('an added node moves what is below it', () {
      final graph = AnimationGraph();
      final amount = graph.number('amount', value: 1);
      graph.root = AnimationAddNode(
        AnimationClipNode(holdClip('walk', 2)),
        AnimationClipNode(slideClip('breath', 50, 54), loop: false),
        weight: amount,
      );
      final component = play(graph);
      component.update(0.5);
      expect(x(), closeTo(2 + 2, 1e-5));
      amount.value = 0.25;
      component.update(0.25);
      expect(x(), closeTo(2 + 3 * 0.25, 1e-5));
    });

    test('a shot comes in, plays once and hands the pose back', () {
      final graph = AnimationGraph();
      final hit = graph.trigger('hit');
      var finished = 0;
      graph.root = AnimationOneShotNode(
        AnimationClipNode(holdClip('walk', 0)),
        AnimationClipNode(holdClip('hit', 8), loop: false),
        trigger: hit,
        fadeIn: 0.25,
        fadeOut: 0.25,
        onFinished: () => finished++,
      );
      final component = play(graph);
      component.update(0.125);
      expect(x(), 0);
      hit.fire();
      final seen = <double>[];
      for (var i = 0; i < 9; i++) {
        component.update(0.125);
        seen.add(x());
      }
      expect(seen, [
        for (final w in [4, 8, 8, 8, 8, 8, 4, 0, 0]) closeTo(w, 1e-6),
      ]);
      expect(finished, 1);

      // Fired again on its way, it starts over without dropping out.
      hit.fire();
      component
        ..update(0.125)
        ..update(0.25);
      hit.fire();
      component.update(0.125);
      expect(x(), closeTo(8, 1e-6));
      component.update(0.125);
      expect(x(), closeTo(8, 1e-6));
      expect(finished, 1);
    });
  });

  group('a state machine', () {
    AnimationGraphTransition go(
      String? from,
      String to, {
      List<AnimationCondition> when = const [],
      double duration = 0,
      int priority = 0,
      bool interruptible = true,
      bool sync = false,
    }) => AnimationGraphTransition(
      from: from,
      to: to,
      when: when,
      duration: duration,
      priority: priority,
      interruptible: interruptible,
      sync: sync,
    );

    test('cross-fades to a tree and reports the states it enters', () async {
      final graph = AnimationGraph();
      final speed = graph.number('speed', value: 0.5);
      final jump = graph.trigger('jump');
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState(
            'move',
            AnimationBlendSpace1D(speed, {
              0: AnimationClipNode(holdClip('idle', 0)),
              1: AnimationClipNode(holdClip('walk', 4)),
            }),
          ),
          AnimationGraphState('jump', AnimationClipNode(holdClip('leap', 10))),
        ],
        transitions: [
          go('move', 'jump', when: [jump.fired], duration: 0.5),
        ],
      );
      final component = play(graph);
      final entered = <String>[];
      component.stateChanges.listen((change) => entered.add(change.to));
      component.update(0.1);
      expect(x(), closeTo(2, 1e-6));
      jump.fire();
      component.update(0.25);
      // Current from the start of the fade, and halfway across.
      expect(component.state, 'jump');
      expect(x(), closeTo(6, 1e-6));
      component.update(0.25);
      expect(x(), closeTo(10, 1e-6));
      await Future<void>.delayed(Duration.zero);
      expect(entered, ['jump']);
    });

    test('a fade interrupted goes on from the mix, always adding to one', () {
      final graph = AnimationGraph();
      final next = graph.trigger('next');
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState('a', AnimationClipNode(holdClip('a', 0))),
          AnimationGraphState('b', AnimationClipNode(holdClip('b', 8))),
          AnimationGraphState('c', AnimationClipNode(holdClip('c', 16))),
        ],
        transitions: [
          go('a', 'b', when: [next.fired], duration: 1),
          go('b', 'c', when: [next.fired], duration: 1),
          go('c', 'a', when: [next.fired], duration: 1),
        ],
      );
      final component = play(graph);
      component.update(0.1);
      next.fire();
      component.update(0.5);
      expect(x(), closeTo(4, 1e-6));
      next.fire();
      component.update(0.5);
      // a to b is done by now, so half of b and half of c.
      expect(x(), closeTo(12, 1e-6));
      next.fire();
      component.update(0.25);
      // a comes back while c is 75% over b: a quarter of a, the rest shared.
      expect(x(), closeTo(0.75 * (0.25 * 8 + 0.75 * 16), 1e-6));
    });

    test('a state entered again on its way out plays both', () {
      final graph = AnimationGraph();
      final next = graph.trigger('next');
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState(
            'hit',
            AnimationClipNode(slideClip('hit', 0, 8), loop: false),
          ),
          AnimationGraphState('idle', AnimationClipNode(holdClip('idle', 0))),
        ],
        transitions: [
          go('hit', 'idle', when: [next.fired], duration: 1),
          go('idle', 'hit', when: [next.fired], duration: 1),
        ],
      );
      final component = play(graph);
      component.update(0.5);
      next.fire();
      component.update(0.25);
      final before = x();
      expect(before, closeTo(6 * 0.75, 1e-6));
      next.fire();
      component.update(0.001);
      // The one on its way out carries on, so nothing jumps to the start.
      expect(x(), closeTo(before, 0.05));
    });

    test('a trigger nothing takes is gone, unless told to hold', () {
      final graph = AnimationGraph();
      final grounded = graph.boolean('grounded');
      final jump = graph.trigger('jump');
      graph.root = AnimationStateMachineNode(
        states: [AnimationGraphState('a'), AnimationGraphState('b')],
        transitions: [
          go('a', 'b', when: [jump.fired, grounded.isTrue]),
        ],
      );
      final component = play(graph);
      jump.fire();
      component.update(0.1);
      grounded.value = true;
      component.update(0.1);
      expect(component.state, 'a');

      grounded.value = false;
      jump.fire(hold: 0.3);
      component
        ..update(0.1)
        ..update(0.1);
      grounded.value = true;
      component.update(0.1);
      expect(component.state, 'b');
    });

    test('progress conditions count passes and cross phases', () {
      final graph = AnimationGraph();
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState('a', AnimationClipNode(holdClip('a', 0))),
          AnimationGraphState('b', AnimationClipNode(holdClip('b', 0))),
          AnimationGraphState('c', AnimationClipNode(holdClip('c', 0))),
        ],
        transitions: [
          go('a', 'b', when: [AnimationCondition.after(1.5)]),
          go('b', 'c', when: [AnimationCondition.atPhase(0.5)]),
          go('c', 'a', when: [AnimationCondition.finished]),
        ],
      );
      final component = play(graph);
      final states = <String?>[];
      for (var i = 0; i < 15; i++) {
        component.update(0.25);
        states.add(component.state);
      }
      expect(states.join(), 'aaaaaabbccccaaa');
    });

    test('priority orders the ways out, and a guarded fade is not cut', () {
      final graph = AnimationGraph();
      final go1 = graph.boolean('go');
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState('a', AnimationClipNode(holdClip('a', 0))),
          AnimationGraphState('b', AnimationClipNode(holdClip('b', 1))),
          AnimationGraphState('c', AnimationClipNode(holdClip('c', 2))),
        ],
        transitions: [
          go('a', 'b', when: [go1.isTrue], priority: 1),
          go(
            null,
            'c',
            when: [go1.isTrue],
            duration: 0.5,
            interruptible: false,
          ),
          go('c', 'a', when: [go1.isTrue]),
        ],
      );
      final component = play(graph);
      component.update(0.1);
      go1.value = true;
      component.update(0.25);
      expect(component.state, 'c');
      component.update(0.2);
      expect(component.state, 'c');
      component
        ..update(0.1)
        ..update(0.1);
      expect(component.state, isNot('c'));
    });

    test('a synced transition keeps the phase', () {
      final graph = AnimationGraph();
      final run = graph.boolean('run');
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState('walk', AnimationClipNode(holdClip('walk', 0))),
          AnimationGraphState(
            'run',
            AnimationClipNode(holdClip('run', 0, length: 0.5)),
          ),
        ],
        transitions: [
          go('walk', 'run', when: [run.isTrue], sync: true, duration: 1),
        ],
      );
      final component = play(graph);
      component.update(0.6);
      run.value = true;
      component.update(0);
      expect(clipNamed(component, 'run').playbackTime, closeTo(0.3, 1e-9));
    });

    test('a machine in a state starts over each time it is entered', () {
      final graph = AnimationGraph();
      final armed = graph.boolean('armed');
      final fire = graph.trigger('fire');
      graph.root = AnimationStateMachineNode(
        name: 'body',
        states: [
          AnimationGraphState('calm'),
          AnimationGraphState(
            'armed',
            AnimationStateMachineNode(
              name: 'weapon',
              states: [
                AnimationGraphState('aim'),
                AnimationGraphState('shoot'),
              ],
              transitions: [
                go('aim', 'shoot', when: [fire.fired]),
              ],
            ),
          ),
        ],
        transitions: [
          go('calm', 'armed', when: [armed.isTrue]),
          go('armed', 'calm', when: [armed.isFalse]),
        ],
      );
      final component = play(graph);
      armed.value = true;
      component.update(0.1);
      fire.fire();
      component.update(0.1);
      expect(component.state, 'armed');
      expect(component.stateOf('weapon'), 'shoot');
      armed.value = false;
      component.update(0.1);
      expect(component.stateOf('weapon'), isNull);
      armed.value = true;
      component.update(0.1);
      expect(component.stateOf('weapon'), 'aim');
      component.goTo('shoot', machine: 'weapon');
      expect(component.stateOf('weapon'), 'shoot');
    });

    test('describes itself, with what holds it where it is', () {
      final graph = AnimationGraph();
      final grounded = graph.boolean('grounded', value: true);
      final jump = graph.trigger('jump');
      graph.root = AnimationStateMachineNode(
        states: [
          AnimationGraphState('move', AnimationClipNode(holdClip('walk', 0))),
          AnimationGraphState('jump', AnimationClipNode(holdClip('leap', 0))),
        ],
        transitions: [
          go('move', 'jump', when: [jump.fired, grounded.isTrue]),
          go('jump', 'move', when: [AnimationCondition.after(0.8)]),
        ],
      );
      final component = play(graph);
      component.update(0.25);
      expect(component.describe(), {
        'running': true,
        'parameters': {'grounded': true, 'jump': false},
        'root': {
          'kind': 'machine',
          'state': 'move',
          'playing': [
            {
              'state': 'move',
              'weight': 1.0,
              'seconds': 0.25,
              'passes': 0.25,
              'node': {
                'kind': 'clip',
                'clip': 'walk',
                'weight': 1.0,
                'phase': 0.25,
              },
            },
          ],
          'last': {'from': null, 'why': 'start', 'secondsAgo': 0.25},
          'next': [
            {
              'to': 'jump',
              'when': {'jump fired': false, 'grounded': true},
            },
          ],
        },
      });
      jump.fire();
      component.update(0.1);
      final root = component.describe()['root']! as Map;
      expect((root['last'] as Map)['why'], 'jump fired, grounded');
      grounded.value = false;
    });
  });

  test('a parameter name is used once', () {
    final graph = AnimationGraph()..number('speed');
    expect(() => graph.boolean('speed'), throwsArgumentError);
    expect(graph.parameter('speed'), isA<AnimationNumber>());
  });
}
