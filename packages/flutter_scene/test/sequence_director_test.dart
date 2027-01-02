// Covers the sequence director: a sequence resource realized and played on
// the nodes its roles name, with blocks, nesting, markers, camera cuts and
// the handover to and from other animation. GPU-free.

import 'package:flutter_scene/fscene.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/animation.dart' as engine;
// ignore: implementation_imports
import 'package:scene_3d/src/animation/sequence.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

AnimationTrackSpec _move(
  String lane,
  List<(int, double)> keys, {
  String path = '',
}) => AnimationTrackSpec(
  targetPath: path,
  property: AnimationTrackProperties.translation,
  data: KeyframedTrackData(
    lanes: [
      ScalarCurveLane(
        lane,
        keys: [
          for (final (frame, value) in keys)
            ScalarKey(frame, value, interp: AnimationKeyInterp.linear),
        ],
      ),
    ],
  ),
);

class _Stage {
  _Stage(this.doc);

  final SceneDocument doc;
  late final Node root;
  late final RenderScene scene;
  late final SequenceDirectorComponent director;
  final List<SequenceEvent> events = [];

  Node node(String name) => root.getChildByName(name)!;

  double x(String name) => node(name).localTransform.getTranslation().x;
  double y(String name) => node(name).localTransform.getTranslation().y;

  void tick(double seconds) {
    scene.ensureAnimationResolver().update(seconds);
    root.scenePrePass(seconds);
  }

  /// The names of the events delivered so far, flushed first.
  Future<List<String>> fired() async {
    await Future<void>.delayed(Duration.zero);
    return [
      for (final event in events)
        event.kind == SequenceEventKind.marker
            ? event.name
            : '${event.kind.name}:${event.name}',
    ];
  }
}

// A document with a hero that has a body, a prop and two cameras under one
// root, a walk clip that lifts the body under its target one unit in a
// second, and a director holding the sequences [build] returns.
Future<_Stage> _stage(
  List<SequenceResource> Function(_Ids ids) build, {
  Map<String, PropertyValue> director = const {},
  List<ComponentSpec> rootComponents = const [],
}) async {
  final doc = SceneDocument();
  final root = doc.createNode(name: 'root', root: true);
  final body = doc.createNode(name: 'body');
  final hero = doc.createNode(name: 'hero')..children.add(body.id);
  final ids = _Ids(
    hero: hero.id,
    prop: doc.createNode(name: 'prop').id,
    cameraA: doc
        .createNode(name: 'camA', components: [ComponentSpec('camera')])
        .id,
    cameraB: doc
        .createNode(name: 'camB', components: [ComponentSpec('camera')])
        .id,
    walk: doc.newId(),
    high: doc.newId(),
    newId: doc.newId,
  );
  root.children.addAll([ids.hero, ids.prop, ids.cameraA, ids.cameraB]);
  doc
    ..addResource(
      AnimationClipResource(
        ids.walk,
        name: 'walk',
        duration: 60,
        tracks: [
          _move('y', [(0, 0), (60, 1)], path: 'body'),
        ],
      ),
    )
    ..addResource(
      AnimationClipResource(
        ids.high,
        name: 'high',
        duration: 60,
        tracks: [
          _move('y', [(0, 10), (60, 10)], path: 'body'),
        ],
      ),
    );
  final sequences = build(ids);
  for (final sequence in sequences) {
    expect(validateSequence(sequence, document: doc), isEmpty);
    doc.addResource(sequence);
  }
  root.components
    ..addAll(rootComponents)
    ..add(
      ComponentSpec(
        'sequenceDirector',
        properties: {
          'sequences': ListValue([
            for (final sequence in sequences) ResourceRefValue(sequence.id),
          ]),
          ...director,
        },
      ),
    );

  final stage = _Stage(doc);
  // Through the text form, as a loaded scene would arrive.
  stage.root = realizeScene(readFscene(writeFscene(doc)));
  stage.scene = RenderScene();
  // The realized scene hangs the document's roots under a node of its own.
  stage.director = stage
      .node('root')
      .getComponent<SequenceDirectorComponent>()!;
  stage.director.events.listen(stage.events.add);
  stage.root.debugMountInto(stage.scene);
  await Future<void>.delayed(Duration.zero);
  return stage;
}

class _Ids {
  _Ids({
    required this.hero,
    required this.prop,
    required this.cameraA,
    required this.cameraB,
    required this.walk,
    required this.high,
    required this.newId,
  });

  final LocalId hero;
  final LocalId prop;
  final LocalId cameraA;
  final LocalId cameraB;
  final LocalId walk;
  final LocalId high;
  final LocalId Function() newId;
}

// A sequence whose hero slides six units along x over two seconds.
SequenceResource _slide(
  _Ids ids, {
  String name = 'intro',
  int duration = 120,
  List<SequenceTrack> tracks = const [],
  List<SequenceMarker> markers = const [],
  List<MachineParameter> parameters = const [],
  bool bindHero = true,
}) => SequenceResource(
  ids.newId(),
  name: name,
  duration: duration,
  roles: [
    SequenceRole('hero', node: bindHero ? ids.hero : null),
    SequenceRole('camA', kind: SequenceRoleKinds.camera, node: ids.cameraA),
    SequenceRole('camB', kind: SequenceRoleKinds.camera, node: ids.cameraB),
  ],
  parameters: parameters,
  tracks: [
    SequenceCurveTrack(role: 'hero', spec: _move('x', [(0, 0), (120, 6)])),
    ...tracks,
  ],
  markers: markers,
);

SequenceBlockTrack _clips(List<SequenceBlock> blocks) => SequenceBlockTrack(
  role: 'hero',
  kind: SequenceBlockKinds.clip,
  blocks: blocks,
);

void main() {
  group('keys', () {
    test('a curve track drives the node its role is bound to', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      final director = stage.director;
      expect(director.sequences.single.name, 'intro');
      expect(director.sequences.single.roles, ['hero', 'camA', 'camB']);
      expect(director.sequences.single.duration, 2);
      expect(director.current, isNull);

      director.play('intro');
      expect(director.playing, isTrue);
      stage.tick(0);
      expect(stage.x('hero'), closeTo(0, 1e-6));
      stage.tick(0.5);
      expect(stage.x('hero'), closeTo(1.5, 1e-5));
      expect(director.time, closeTo(0.5, 1e-9));
      expect(director.frame, closeTo(30, 1e-9));
      stage.tick(1.0);
      expect(stage.x('hero'), closeTo(4.5, 1e-5));
      expect(stage.x('prop'), 0);
    });

    test('seek poses the scene at any instant without playing', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      final director = stage.director
        ..play('intro')
        ..pause();
      director.seek(1.0);
      stage.tick(0.25);
      expect(stage.x('hero'), closeTo(3, 1e-5));
      expect(director.time, 1.0);
      director.seekFrame(30);
      stage.tick(0.25);
      expect(stage.x('hero'), closeTo(1.5, 1e-5));
      // Past either end is the end.
      director.seek(99);
      stage.tick(0);
      expect(stage.x('hero'), closeTo(6, 1e-5));
      director.seek(-1);
      stage.tick(0);
      expect(stage.x('hero'), closeTo(0, 1e-5));
    });

    test('speed scales the playhead', () async {
      final stage = await _stage(
        (ids) => [_slide(ids)],
        director: {'speed': const DoubleValue(2)},
      );
      stage.director.play('intro');
      stage.tick(0.5);
      expect(stage.director.time, closeTo(1.0, 1e-9));
      expect(stage.x('hero'), closeTo(3, 1e-5));
    });

    test('autoplay starts the named sequence on mount', () async {
      final stage = await _stage(
        (ids) => [_slide(ids)],
        director: {'autoplay': const StringValue('intro')},
      );
      expect(stage.director.current?.name, 'intro');
      stage.tick(1.0);
      expect(stage.x('hero'), closeTo(3, 1e-5));
    });
  });

  group('roles', () {
    test('a role can be bound to another node for one play', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      stage.director.play('intro', roles: {'hero': stage.node('prop')});
      stage.tick(1.0);
      expect(stage.x('prop'), closeTo(3, 1e-5));
      expect(stage.x('hero'), 0);

      // The next play goes back to the document's binding.
      stage.director.play('intro');
      stage.tick(1.0);
      expect(stage.x('hero'), closeTo(3, 1e-5));
      expect(stage.x('prop'), closeTo(0, 1e-6));
    });

    test('bindRole lasts until it is cleared', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      stage.director
        ..bindRole('hero', stage.node('prop'))
        ..play('intro');
      stage.tick(1.0);
      expect(stage.x('prop'), closeTo(3, 1e-5));
      stage.director
        ..bindRole('hero', null)
        ..play('intro');
      stage.tick(1.0);
      expect(stage.x('hero'), closeTo(3, 1e-5));
    });

    test(
      'a role with no node is reported and leaves the rest playing',
      () async {
        final stage = await _stage((ids) => [_slide(ids, bindHero: false)]);
        stage.director.play('intro');
        expect(
          stage.director.bindingDiagnostics['intro'],
          contains('role "hero" is not bound to a node'),
        );
        stage.tick(1.0);
        expect(stage.x('hero'), 0);
        expect(stage.director.time, closeTo(1.0, 1e-9));

        stage.director.play('intro', roles: {'hero': stage.node('hero')});
        expect(stage.director.bindingDiagnostics, isEmpty);
      },
    );
  });

  group('blocks', () {
    test('a clip block plays its clip on its own local time', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            tracks: [
              _clips([
                SequenceBlock(
                  id: 'b',
                  start: const SequenceTime(30),
                  duration: 60,
                  resource: ids.walk,
                ),
              ]),
            ],
          ),
        ],
      );
      final director = stage.director
        ..play('intro')
        ..pause();
      Future<double> at(double seconds) async {
        director.seek(seconds);
        stage.tick(0);
        return stage.y('body');
      }

      // Before the block the clip contributes nothing.
      expect(await at(0.25), closeTo(0, 1e-6));
      expect(await at(0.5), closeTo(0, 1e-6));
      expect(await at(1.0), closeTo(0.5, 1e-5));
      expect(await at(1.25), closeTo(0.75, 1e-5));
      // After it the node is back at rest, and the keys still play.
      expect(await at(1.75), closeTo(0, 1e-6));
      expect(stage.x('hero'), closeTo(5.25, 1e-5));
    });

    test('offset, scale and remap choose the part of the source', () async {
      SequenceBlock block(_Ids ids, String id, int start) => SequenceBlock(
        id: id,
        start: SequenceTime(start),
        duration: 30,
        resource: ids.walk,
      );
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            name: 'offset',
            tracks: [
              _clips([block(ids, 'a', 0).copyWith(sourceOffset: 30)]),
            ],
          ),
          _slide(
            ids,
            name: 'scale',
            tracks: [
              _clips([block(ids, 'a', 0).copyWith(timeScale: 2)]),
            ],
          ),
          _slide(
            ids,
            name: 'remap',
            tracks: [
              _clips([
                block(ids, 'a', 0).copyWith(
                  remap: [
                    ScalarKey(0, 1, interp: AnimationKeyInterp.linear),
                    ScalarKey(30, 0, interp: AnimationKeyInterp.linear),
                  ],
                ),
              ]),
            ],
          ),
        ],
      );
      Future<double> at(String name, double seconds) async {
        stage.director
          ..play(name)
          ..pause()
          ..seek(seconds);
        stage.tick(0);
        return stage.y('body');
      }

      expect(await at('offset', 0), closeTo(0.5, 1e-5));
      expect(await at('offset', 0.25), closeTo(0.75, 1e-5));
      expect(await at('scale', 0.25), closeTo(0.5, 1e-5));
      // The remap plays the clip backward, a second of it in half a second.
      expect(await at('remap', 0), closeTo(1, 1e-5));
      expect(await at('remap', 0.25), closeTo(0.5, 1e-5));
    });

    test('a block longer than its clip follows its loop mode', () async {
      final stage = await _stage(
        (ids) => [
          for (final loop in SequenceBlockLoop.values)
            _slide(
              ids,
              name: loop.name,
              duration: 180,
              tracks: [
                _clips([
                  SequenceBlock(
                    id: 'b',
                    start: const SequenceTime(0),
                    duration: 180,
                    resource: ids.walk,
                    loop: loop,
                  ),
                ]),
              ],
            ),
        ],
      );
      Future<double> at(SequenceBlockLoop loop, double seconds) async {
        stage.director
          ..play(loop.name)
          ..pause()
          ..seek(seconds);
        stage.tick(0);
        return stage.y('body');
      }

      for (final loop in SequenceBlockLoop.values) {
        expect(await at(loop, 0.75), closeTo(0.75, 1e-5), reason: loop.name);
      }
      expect(await at(SequenceBlockLoop.once, 1.25), closeTo(0, 1e-6));
      expect(await at(SequenceBlockLoop.hold, 1.25), closeTo(1, 1e-5));
      expect(await at(SequenceBlockLoop.loop, 1.25), closeTo(0.25, 1e-5));
      expect(await at(SequenceBlockLoop.pingPong, 1.25), closeTo(0.75, 1e-5));
      expect(await at(SequenceBlockLoop.pingPong, 2.25), closeTo(0.25, 1e-5));
      // A loop's pass ends on the clip's last pose.
      expect(await at(SequenceBlockLoop.loop, 1.0), closeTo(1, 1e-5));
    });

    test('weight, a weight curve and fades scale a block', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            name: 'weight',
            tracks: [
              _clips([
                SequenceBlock(
                  id: 'b',
                  start: const SequenceTime(0),
                  duration: 60,
                  resource: ids.high,
                  weight: 0.5,
                ),
              ]),
            ],
          ),
          _slide(
            ids,
            name: 'curve',
            tracks: [
              _clips([
                SequenceBlock(
                  id: 'b',
                  start: const SequenceTime(0),
                  duration: 60,
                  resource: ids.high,
                  weightCurve: [
                    ScalarKey(0, 0, interp: AnimationKeyInterp.linear),
                    ScalarKey(60, 1, interp: AnimationKeyInterp.linear),
                  ],
                ),
              ]),
            ],
          ),
          _slide(
            ids,
            name: 'fades',
            tracks: [
              _clips([
                SequenceBlock(
                  id: 'b',
                  start: const SequenceTime(0),
                  duration: 60,
                  resource: ids.high,
                  fadeIn: 20,
                  fadeOut: 30,
                ),
              ]),
            ],
          ),
        ],
      );
      Future<double> at(String name, double seconds) async {
        stage.director
          ..play(name)
          ..pause()
          ..seek(seconds);
        stage.tick(0);
        return stage.y('body');
      }

      // The clip holds y at 10, and what weight it lacks goes to rest, 0.
      expect(await at('weight', 0.5), closeTo(5, 1e-4));
      expect(await at('curve', 0.25), closeTo(2.5, 1e-4));
      expect(await at('curve', 0.75), closeTo(7.5, 1e-4));
      expect(await at('fades', 10 / 60), closeTo(5, 1e-4));
      expect(await at('fades', 0.4), closeTo(10, 1e-4));
      expect(await at('fades', 45 / 60), closeTo(5, 1e-4));
    });

    test('blocks that overlap crossfade by their weights', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            tracks: [
              _clips([
                SequenceBlock(
                  id: 'walk',
                  start: const SequenceTime(0),
                  duration: 60,
                  resource: ids.walk,
                  loop: SequenceBlockLoop.hold,
                  sourceOffset: 60,
                  fadeOut: 30,
                ),
                SequenceBlock(
                  id: 'high',
                  start: const SequenceTime(30),
                  duration: 60,
                  resource: ids.high,
                  fadeIn: 30,
                ),
              ]),
            ],
          ),
        ],
      );
      final director = stage.director
        ..play('intro')
        ..pause();
      Future<double> at(double seconds) async {
        director.seek(seconds);
        stage.tick(0);
        return stage.y('body');
      }

      // The walk block holds y at 1 and the other at 10.
      expect(await at(0.25), closeTo(1, 1e-4));
      expect(await at(0.75), closeTo(5.5, 1e-4));
      expect(await at(1.25), closeTo(10, 1e-4));
    });

    test(
      'a block that ends with the sequence holds its last instant',
      () async {
        final stage = await _stage(
          (ids) => [
            _slide(
              ids,
              duration: 60,
              tracks: [
                _clips([
                  SequenceBlock(
                    id: 'b',
                    start: const SequenceTime(0),
                    duration: 60,
                    resource: ids.walk,
                  ),
                ]),
              ],
            ),
          ],
        );
        stage.director.play('intro');
        stage.tick(5);
        expect(stage.director.time, 1);
        expect(stage.director.playing, isFalse);
        expect(stage.y('body'), closeTo(1, 1e-5));
        // And goes on holding it.
        stage.tick(1);
        expect(stage.y('body'), closeTo(1, 1e-5));
      },
    );

    test('a sequence placed in a sequence plays on the same cast', () async {
      final stage = await _stage((ids) {
        final inner = SequenceResource(
          ids.newId(),
          name: 'hop',
          duration: 60,
          roles: [SequenceRole('hero')],
          tracks: [
            SequenceCurveTrack(
              role: 'hero',
              spec: _move('y', [(0, 0), (60, 2)], path: 'body'),
            ),
          ],
        );
        return [
          inner,
          _slide(
            ids,
            tracks: [
              SequenceBlockTrack(
                role: 'hero',
                kind: SequenceBlockKinds.sequence,
                blocks: [
                  SequenceBlock(
                    id: 'n',
                    start: const SequenceTime(60),
                    duration: 30,
                    resource: inner.id,
                    timeScale: 2,
                  ),
                ],
              ),
            ],
          ),
        ];
      });
      final director = stage.director
        ..play('intro')
        ..pause();
      director.seek(0.5);
      stage.tick(0);
      expect(stage.y('body'), closeTo(0, 1e-6));
      // A quarter second in, at twice the speed, is half way up.
      director.seek(1.25);
      stage.tick(0);
      expect(stage.y('body'), closeTo(1, 1e-5));
      expect(stage.x('hero'), closeTo(3.75, 1e-5));
      director.seek(1.75);
      stage.tick(0);
      expect(stage.y('body'), closeTo(0, 1e-6));
      // The inner sequence has no binding of its own for the role.
      expect(director.bindingDiagnostics, isEmpty);
    });
  });

  group('markers', () {
    test(
      'an event fires when the playhead crosses it, with its payload',
      () async {
        final stage = await _stage(
          (ids) => [
            _slide(
              ids,
              markers: [
                SequenceMarker('start', const SequenceTime(0)),
                SequenceMarker('mid', const SequenceTime(60), payload: 'boom'),
              ],
            ),
          ],
        );
        stage.director.play('intro');
        stage.tick(0.5);
        expect(await stage.fired(), ['start']);
        stage.tick(0.6);
        expect(await stage.fired(), ['start', 'mid']);
        expect(stage.events.last.payload, 'boom');
        expect(stage.events.last.time, 1.0);
        expect(stage.events.last.sequence, 'intro');
        stage.tick(0.2);
        expect(await stage.fired(), ['start', 'mid']);
      },
    );

    test('a seek fires nothing, and a marker it lands on fires next', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            markers: [
              SequenceMarker('early', const SequenceTime(30)),
              SequenceMarker('mid', const SequenceTime(60)),
            ],
          ),
        ],
      );
      stage.director
        ..play('intro')
        ..seek(1.0);
      expect(await stage.fired(), isEmpty);
      stage.tick(0.1);
      expect(await stage.fired(), ['mid']);
    });

    test('a hold stops the playhead until resume, and fires once', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            markers: [
              SequenceMarker(
                'wait',
                const SequenceTime(60),
                kind: SequenceMarkerKind.hold,
              ),
              SequenceMarker('after', const SequenceTime(90)),
            ],
          ),
        ],
      );
      final director = stage.director..play('intro');
      stage.tick(1.5);
      expect(director.time, 1.0);
      expect(director.heldAt, 'wait');
      expect(director.playing, isFalse);
      expect(director.requiresContinuousTick, isFalse);
      expect(stage.x('hero'), closeTo(3, 1e-5));
      stage.tick(1.0);
      expect(director.time, 1.0);
      expect(await stage.fired(), ['hold:wait']);

      director.resume();
      expect(director.heldAt, isNull);
      expect(director.requiresContinuousTick, isTrue);
      stage.tick(0.25);
      expect(director.time, closeTo(1.25, 1e-9));
      stage.tick(0.5);
      expect(await stage.fired(), ['hold:wait', 'after']);
    });

    test('a branch moves the playhead while its conditions hold', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            parameters: [
              MachineParameter(
                'again',
                'bool',
                defaultValue: const BoolValue(true),
              ),
            ],
            markers: [
              SequenceMarker('top', const SequenceTime(30)),
              SequenceMarker(
                'back',
                const SequenceTime(60),
                kind: SequenceMarkerKind.branch,
                target: 'top',
                conditions: [
                  MachineCondition('again', 'eq', const BoolValue(true)),
                ],
              ),
              SequenceMarker('out', const SequenceTime(90)),
            ],
          ),
        ],
      );
      final director = stage.director..play('intro');
      // To 1.0, back to 0.5, and a quarter second on.
      stage.tick(1.25);
      expect(director.time, closeTo(0.75, 1e-9));
      expect(await stage.fired(), ['top', 'top']);
      stage.tick(0.5);
      expect(director.time, closeTo(0.75, 1e-9));

      director.setBool('again', false);
      stage.tick(0.5);
      expect(director.time, closeTo(1.25, 1e-9));
      stage.tick(0.5);
      expect((await stage.fired()).last, 'out');
    });

    test('a trigger is spent by the branch that takes it', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            parameters: [MachineParameter('skip', 'trigger')],
            markers: [
              SequenceMarker(
                'gate',
                const SequenceTime(30),
                kind: SequenceMarkerKind.branch,
                target: 'late',
                conditions: [
                  MachineCondition('skip', 'eq', const BoolValue(true)),
                ],
              ),
              SequenceMarker('late', const SequenceTime(90)),
            ],
          ),
        ],
      );
      final director = stage.director..play('intro');
      director.fire('skip');
      stage.tick(0.75);
      expect(director.time, closeTo(1.75, 1e-9));

      director.seek(0);
      stage.tick(0.75);
      expect(director.time, closeTo(0.75, 1e-9));
    });

    test('two markers that branch to each other stop for the frame', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            markers: [
              SequenceMarker(
                'a',
                const SequenceTime(30),
                kind: SequenceMarkerKind.branch,
                target: 'b',
              ),
              SequenceMarker(
                'b',
                const SequenceTime(60),
                kind: SequenceMarkerKind.branch,
                target: 'a',
              ),
            ],
          ),
        ],
      );
      stage.director.play('intro');
      stage.tick(1.0);
      expect(stage.director.time, anyOf(0.5, 1.0));
    });

    test('a skip fires what it passes as each marker asks', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            markers: [
              SequenceMarker('all', const SequenceTime(10)),
              SequenceMarker(
                'last',
                const SequenceTime(20),
                skip: SequenceSkipPolicy.fireLast,
                payload: 'first',
              ),
              SequenceMarker(
                'never',
                const SequenceTime(30),
                skip: SequenceSkipPolicy.none,
              ),
              SequenceMarker(
                'wait',
                const SequenceTime(40),
                kind: SequenceMarkerKind.hold,
              ),
              SequenceMarker('all2', const SequenceTime(50)),
            ],
          ),
        ],
      );
      final director = stage.director..play('intro');
      director.skipToEnd();
      expect(director.time, 2.0);
      expect(director.heldAt, isNull);
      expect(await stage.fired(), ['all', 'last', 'all2', 'finished:']);
      stage.tick(0);
      expect(stage.x('hero'), closeTo(6, 1e-5));
    });
  });

  group('the end', () {
    test('hold stays on the last frame and reports it finished', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      final director = stage.director..play('intro');
      stage.tick(3);
      expect(director.time, 2.0);
      expect(director.playing, isFalse);
      expect(director.current, isNotNull);
      expect(stage.x('hero'), closeTo(6, 1e-5));
      expect(await stage.fired(), ['finished:']);
      stage.tick(1);
      expect(stage.x('hero'), closeTo(6, 1e-5));
      expect(await stage.fired(), ['finished:']);
    });

    test('release lets go, and the node returns to rest', () async {
      final stage = await _stage(
        (ids) => [_slide(ids)],
        director: {'endBehavior': const StringValue('release')},
      );
      final director = stage.director..play('intro');
      stage.tick(1);
      expect(stage.x('hero'), closeTo(3, 1e-5));
      stage.tick(3);
      expect(director.current, isNull);
      expect(stage.x('hero'), closeTo(0, 1e-6));
      expect(await stage.fired(), ['finished:']);
      // Nothing is left bound.
      stage.tick(0.1);
      stage.tick(0.1);
      expect(director.requiresContinuousTick, isFalse);
      stage.node('hero').localTransform = Matrix4.translation(Vector3(7, 0, 0));
      stage.tick(0.1);
      expect(stage.x('hero'), 7);
    });

    test('loop starts over without finishing', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            markers: [SequenceMarker('start', const SequenceTime(0))],
          ),
        ],
        director: {'endBehavior': const StringValue('loop')},
      );
      final director = stage.director..play('intro');
      stage.tick(2.5);
      expect(director.time, closeTo(0.5, 1e-9));
      expect(director.playing, isTrue);
      expect(stage.x('hero'), closeTo(1.5, 1e-5));
      expect(await stage.fired(), ['start', 'start']);
    });

    test('stop lets go at once', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      final director = stage.director..play('intro');
      stage.tick(1);
      director.stop();
      expect(director.current, isNull);
      stage.tick(0.1);
      expect(stage.x('hero'), closeTo(0, 1e-6));
    });
  });

  group('cameras', () {
    test('a camera block makes its role the view for its span', () async {
      final stage = await _stage(
        (ids) => [
          _slide(
            ids,
            tracks: [
              SequenceBlockTrack(
                role: 'camA',
                kind: SequenceBlockKinds.camera,
                blocks: [
                  SequenceBlock(
                    id: 'a',
                    start: const SequenceTime(30),
                    duration: 30,
                  ),
                ],
              ),
              SequenceBlockTrack(
                role: 'camB',
                kind: SequenceBlockKinds.camera,
                blocks: [
                  SequenceBlock(
                    id: 'b',
                    start: const SequenceTime(60),
                    duration: 30,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
      final a = stage.node('camA').getComponent<CameraComponent>()!;
      final b = stage.node('camB').getComponent<CameraComponent>()!;
      final before = stage.scene.cameraOverride;
      final director = stage.director
        ..play('intro')
        ..pause();
      Future<Camera?> at(double seconds) async {
        director.seek(seconds);
        stage.tick(0);
        return stage.scene.cameraOverride;
      }

      expect(await at(0.25), same(before));
      expect(await at(0.75), same(a.toCamera()));
      expect(a.active, isTrue);
      expect(await at(1.25), same(b.toCamera()));
      // After the last block the view goes back to what it was.
      expect(await at(1.75), same(before));
      expect(await at(0.75), same(a.toCamera()));
      director.stop();
      expect(stage.scene.cameraOverride, same(before));
    });
  });

  group('components', () {
    test('a component block is posed by the sequence', () async {
      final root = Node(name: 'root');
      final actor = Node(name: 'actor');
      root.add(actor);
      final shot = _Shot();
      actor.addComponent(shot);
      final director = SequenceDirectorComponent(
        sequences: [
          Sequence(
            name: 'shot',
            duration: 2,
            actors: [SequenceActor('actor', node: actor)],
            lanes: [
              SequenceLane(
                role: 'actor',
                kind: SequenceLaneKind.component,
                spans: [
                  SequenceSpan(
                    id: 's',
                    start: 0.5,
                    duration: 1,
                    sourceOffset: 10,
                    fadeIn: 0.5,
                    component: 'shot',
                  ),
                ],
              ),
            ],
            componentResolver: (node, type) =>
                type == 'shot' ? node.getComponent<_Shot>() : null,
          ),
        ],
      );
      root.addComponent(director);
      final scene = RenderScene();
      root.debugMountInto(scene);
      await Future<void>.delayed(Duration.zero);
      void tick(double seconds) {
        scene.ensureAnimationResolver().update(seconds);
        root.scenePrePass(seconds);
      }

      director.play('shot');
      tick(0.25);
      expect(shot.calls, isEmpty);
      tick(0.5);
      expect(shot.calls.single.$1, closeTo(10.25, 1e-9));
      expect(shot.calls.single.$2, closeTo(0.5, 1e-9));
      tick(0.5);
      expect(shot.calls.last.$1, closeTo(10.75, 1e-9));
      expect(shot.calls.last.$2, closeTo(1, 1e-9));
      tick(0.5);
      expect(shot.calls, hasLength(2));
    });
  });

  group('beside other animation', () {
    test('a director takes a node over and hands it back', () async {
      late LocalId lift;
      final stage = await _stage((ids) {
        lift = ids.high;
        return [
          _slide(
            ids,
            tracks: [
              SequenceCurveTrack(
                role: 'hero',
                spec: _move('y', [(0, 2), (120, 2)], path: 'body'),
              ),
            ],
          ),
        ];
      });
      // A player on a lower layer holds the hero's body at y 10.
      final player = AnimationPlayerComponent(
        animations: [
          Animation(
            name: 'idle',
            channels: [
              engine.AnimationChannel(
                bindTarget: engine.BindKey(
                  nodeName: 'body',
                  property: engine.AnimationProperty.translation,
                ),
                resolver: engine.PropertyResolver.makeTranslationTimeline(
                  [0, 1],
                  [Vector3(0, 10, 0), Vector3(0, 10, 0)],
                ),
              ),
            ],
          ),
        ],
      );
      expect(lift, isNotNull);
      stage.root.addComponent(player);
      await Future<void>.delayed(Duration.zero);
      player.play('idle');
      stage.tick(0.1);
      expect(stage.y('body'), closeTo(10, 1e-4));

      final director = stage.director..play('intro', fadeDuration: 1);
      stage.tick(0.5);
      // Half way through the fade the two are mixed evenly.
      expect(stage.y('body'), closeTo(6, 1e-3));
      stage.tick(0.5);
      expect(stage.y('body'), closeTo(2, 1e-3));
      expect(stage.x('hero'), closeTo(3, 1e-3));

      director.stop(fadeDuration: 0.5);
      stage.tick(0.25);
      expect(stage.y('body'), closeTo(6, 1e-3));
      expect(director.current, isNotNull);
      stage.tick(0.25);
      expect(director.current, isNull);
      expect(stage.y('body'), closeTo(10, 1e-3));
      stage.tick(0.1);
      expect(stage.y('body'), closeTo(10, 1e-3));
    });
  });

  group('the document', () {
    test('a director writes back the sequences it was built from', () async {
      final stage = await _stage(
        (ids) => [_slide(ids), _slide(ids, name: 'outro')],
        director: {
          'autoplay': const StringValue('outro'),
          'layer': const IntValue(7),
        },
      );
      final ids = [
        for (final resource in stage.doc.resources.values)
          if (resource is SequenceResource) resource.id,
      ];
      expect(stage.director.sourceSequenceIds, ids);
      expect(stage.director.layer, 7);
      expect(stage.director.animationLayer, 7);
      expect(stage.director.current?.name, 'outro');
      expect(
        [for (final s in stage.director.sequences) s.name],
        ['intro', 'outro'],
      );
    });

    test('a disabled director can still be posed, as an editor does', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      final director = stage.director..enabled = false;
      expect(director.poseAt('intro', 1.0), isTrue);
      expect(stage.x('hero'), closeTo(3, 1e-5));
      expect(director.playing, isFalse);
      expect(director.poseAt('intro', 0.5), isTrue);
      expect(stage.x('hero'), closeTo(1.5, 1e-5));
      expect(director.poseAt('nope', 0), isFalse);
      // A tick does not move a disabled director.
      stage.tick(1);
      expect(stage.x('hero'), closeTo(1.5, 1e-5));
      director.endPose();
      expect(stage.x('hero'), closeTo(0, 1e-6));
      expect(director.current, isNull);
    });

    test('playing a name the director does not hold changes nothing', () async {
      final stage = await _stage((ids) => [_slide(ids)]);
      stage.director.play('nope');
      expect(stage.director.current, isNull);
      stage.tick(1);
      expect(stage.x('hero'), 0);
    });
  });
}

class _Shot extends Component implements SequenceTimeDriven {
  final List<(double, double)> calls = [];

  @override
  void evaluateSequenceTime(double seconds, double weight) =>
      calls.add((seconds, weight));
}
