// Covers the animation clip resource model end to end: the v5 animations
// pool migration (clips into resources plus a synthesized root player),
// the keyframed clip JSON round trip, and a realized player component
// driving a sibling component's property through a clip. GPU-free.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene/fscene.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/animation.dart' as engine;
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/realize/skin_animation.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

const _root = LocalId(3, 1);
const _bone = LocalId(3, 2);
const _clip = LocalId(3, 3);
const _times = LocalId(3, 4);
const _keys = LocalId(3, 5);

Map<String, dynamic> _trsIdentity() => {
  'trs': {
    't': [0.0, 0.0, 0.0],
    'r': [0.0, 0.0, 0.0, 1.0],
    's': [1.0, 1.0, 1.0],
  },
};

void main() {
  _sampledPropertyTrackTests();
  group('v5 migration', () {
    test(
      'moves the animations pool into clip resources with a root player',
      () {
        final json = {
          'fscene': 5,
          'documentId': DocumentId.generate().toToken(),
          'stage': <String, dynamic>{},
          'nodes': {
            'n:${_root.toToken()}': {
              'name': 'root',
              'transform': _trsIdentity(),
              'children': ['n:${_bone.toToken()}'],
            },
            'n:${_bone.toToken()}': {
              'name': 'bone',
              'transform': _trsIdentity(),
            },
          },
          'roots': ['n:${_root.toToken()}'],
          'animations': {
            'anim:${_clip.toToken()}': {
              'name': 'walk',
              'channels': [
                {
                  'target': 'n:${_bone.toToken()}',
                  'property': 'translation',
                  'timeline': 'chunk:${_times.toToken()}',
                  'keyframes': 'chunk:${_keys.toToken()}',
                },
              ],
            },
          },
          'payloads': {
            'chunk:${_times.toToken()}': {'encoding': 'floats'},
            'chunk:${_keys.toToken()}': {'encoding': 'floats'},
          },
        };

        final doc = readFscene(jsonEncode(json));
        expect(doc.formatVersion, currentFsceneVersion);

        final clip = doc.resources.values
            .whereType<AnimationClipResource>()
            .single;
        expect(clip.name, 'walk');
        final track = clip.tracks.single;
        expect(track.target, _bone);
        expect(track.targetPath, 'bone');
        expect(track.property, AnimationTrackProperties.translation);
        final data = track.data as SampledTrackData;
        expect(data.timeline, _times);
        expect(data.keyframes, _keys);
        expect(data.interpolation, AnimationInterpolation.linear);

        // A synthesized player on the root lists the clip, autoplay off.
        final player = doc.nodes[_root]!.components.singleWhere(
          (c) => c.type == 'animationPlayer',
        );
        final refs = (player.properties['clips']! as ListValue).values;
        expect((refs.single as ResourceRefValue).id, clip.id);
        expect(player.properties['autoplay'], isNull);
      },
    );
  });

  test('v5 migration turns pointer channels into path tracks', () {
    final json = {
      'fscene': 5,
      'documentId': DocumentId.generate().toToken(),
      'stage': <String, dynamic>{},
      'nodes': {
        'n:${_root.toToken()}': {'name': 'root', 'transform': _trsIdentity()},
      },
      'roots': ['n:${_root.toToken()}'],
      'animations': {
        'anim:${_clip.toToken()}': {
          'name': 'blink',
          'pathChannels': [
            {
              'target': 'n:${_root.toToken()}',
              'path': 'visible',
              'timeline': 'chunk:${_times.toToken()}',
              'keyframes': 'chunk:${_keys.toToken()}',
              'step': true,
            },
            {
              'target': 'n:${_root.toToken()}',
              'targetName': 'root',
              'path': 'light/intensity',
              'timeline': 'chunk:${_times.toToken()}',
              'keyframes': 'chunk:${_keys.toToken()}',
            },
          ],
        },
      },
      'payloads': {
        'chunk:${_times.toToken()}': {'encoding': 'floats'},
        'chunk:${_keys.toToken()}': {'encoding': 'floats'},
      },
    };

    final clip = readFscene(
      jsonEncode(json),
    ).resources.values.whereType<AnimationClipResource>().single;
    expect(clip.tracks.map((t) => t.property), [
      AnimationTrackProperties.path('visible'),
      AnimationTrackProperties.path('light/intensity'),
    ]);
    expect(clip.tracks.map((t) => t.target), [_root, _root]);
    expect(clip.tracks.map((t) => (t.data as SampledTrackData).interpolation), [
      AnimationInterpolation.step,
      AnimationInterpolation.linear,
    ]);
  });

  group('clip JSON round trip', () {
    test('keyframed lanes, events, duration, and loop survive', () {
      final doc = SceneDocument();
      doc.createNode(name: 'root', root: true);
      doc.addResource(
        AnimationClipResource(
          doc.newId(),
          name: 'pulse',
          frameRate: const FrameRate(30000, 1001),
          duration: 150,
          loop: AnimationLoopMode.pingPong,
          events: [AnimationEventKey(60, 'peak', payload: 'ding')],
          tracks: [
            AnimationTrackSpec(
              targetPath: 'lamp',
              property: 'components.pointLight.intensity',
              muted: true,
              data: KeyframedTrackData(
                lanes: [
                  ScalarCurveLane(
                    '',
                    keys: [
                      ScalarKey(0, 1),
                      ScalarKey(
                        60,
                        3,
                        interp: AnimationKeyInterp.bezier,
                        inTangent: const KeyTangent(-15, 0),
                        outTangent: const KeyTangent(7.5, 0.5),
                      ),
                      ScalarKey(120, 1, interp: AnimationKeyInterp.constant),
                    ],
                  ),
                ],
              ),
            ),
            AnimationTrackSpec(
              targetPath: 'lamp',
              property: AnimationTrackProperties.rotation,
              data: KeyframedTrackData(
                lanes: [
                  RotationCurveLane(
                    keys: [
                      RotationKey(0, Quaternion.identity()),
                      RotationKey(
                        60,
                        Quaternion.axisAngle(Vector3(0, 1, 0), 1.5),
                        interp: AnimationKeyInterp.linear,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            AnimationTrackSpec(
              targetPath: 'lamp',
              property: 'visible',
              data: KeyframedTrackData(
                lanes: [
                  DiscreteCurveLane(
                    keys: [
                      DiscreteKey(0, const BoolValue(true)),
                      DiscreteKey(90, const BoolValue(false)),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      );

      final restored = readFscene(writeFscene(doc));
      final clip = restored.resources.values
          .whereType<AnimationClipResource>()
          .single;
      expect(clip.name, 'pulse');
      expect(clip.frameRate, const FrameRate(30000, 1001));
      expect(clip.duration, 150);
      expect(clip.events.single.frame, 60);
      expect(clip.loop, AnimationLoopMode.pingPong);
      expect(clip.events.single.name, 'peak');
      expect(clip.events.single.payload, 'ding');
      expect(clip.tracks, hasLength(3));

      final scalar = clip.tracks[0];
      expect(scalar.muted, isTrue);
      final lane =
          (scalar.data as KeyframedTrackData).lanes.single as ScalarCurveLane;
      expect(lane.keys, hasLength(3));
      expect(lane.keys[0].interp, AnimationKeyInterp.autoClamped);
      expect(lane.keys[1].interp, AnimationKeyInterp.bezier);
      expect(lane.keys.map((k) => k.frame), [0, 60, 120]);
      expect(lane.keys[1].inTangent!.df, -15);
      expect(lane.keys[1].outTangent!.df, 7.5);
      expect(lane.keys[1].outTangent!.dv, 0.5);
      expect(lane.keys[2].interp, AnimationKeyInterp.constant);

      final rotation =
          (clip.tracks[1].data as KeyframedTrackData).lanes.single
              as RotationCurveLane;
      expect(rotation.keys[1].interp, AnimationKeyInterp.linear);
      expect(rotation.keys[1].q.w, closeTo(0.7317, 1e-3));

      final discrete =
          (clip.tracks[2].data as KeyframedTrackData).lanes.single
              as DiscreteCurveLane;
      expect((discrete.keys[1].value as BoolValue).value, isFalse);
    });

    test('frames are whole numbers on a stated rate', () {
      final doc = SceneDocument();
      doc.createNode(name: 'root', root: true);
      doc.addResource(
        AnimationClipResource(
          doc.newId(),
          name: 'blink',
          tracks: [
            AnimationTrackSpec(
              targetPath: 'lamp',
              property: 'components.pointLight.intensity',
              data: KeyframedTrackData(
                lanes: [
                  ScalarCurveLane('', keys: [ScalarKey(12, 1)]),
                ],
              ),
            ),
          ],
        ),
      );
      // The rate is written even at the default, so a reader of the file
      // knows what a frame is worth.
      Map<String, dynamic> written() =>
          jsonDecode(writeFscene(doc)) as Map<String, dynamic>;
      Map<String, dynamic> clipOf(Map<String, dynamic> json) =>
          (json['resources'] as Map).values.single as Map<String, dynamic>;
      Map<String, dynamic> keyOf(Map<String, dynamic> json) =>
          (((((clipOf(json)['tracks'] as List).single as Map)['data']
                                  as Map)['lanes']
                              as List)
                          .single
                      as Map)['keys']
                  .single
              as Map<String, dynamic>;
      expect(clipOf(written())['frameRate'], [60, 1]);
      expect(keyOf(written())['f'], 12);

      AnimationClipResource read(Map<String, dynamic> json) => readFscene(
        jsonEncode(json),
      ).resources.values.whereType<AnimationClipResource>().single;
      ScalarKey keyRead(Map<String, dynamic> json) =>
          ((read(json).tracks.single.data as KeyframedTrackData).lanes.single
                  as ScalarCurveLane)
              .keys
              .single;
      expect(read(written()).frameRate, FrameRate.fps60);
      // A clip with no rate reads on the default grid.
      final bare = written();
      clipOf(bare).remove('frameRate');
      expect(read(bare).frameRate, FrameRate.fps60);
      // A whole number written as a double is still a frame.
      final asDouble = written();
      keyOf(asDouble)['f'] = 12.0;
      expect(keyRead(asDouble).frame, 12);
      final between = written();
      keyOf(between)['f'] = 12.5;
      expect(() => read(between), throwsA(isA<FsceneFormatException>()));
      final noRate = written();
      clipOf(noRate)['frameRate'] = [0, 1];
      expect(() => read(noRate), throwsA(isA<FsceneFormatException>()));
    });
  });

  group('realized player component', () {
    test(
      'a property track drives a sibling component through the registry',
      () async {
        final doc = SceneDocument();
        final root = doc.createNode(name: 'root', root: true);
        final lamp = doc.createNode(name: 'lamp');
        root.children.add(lamp.id);
        lamp.components.add(
          ComponentSpec(
            'pointLight',
            properties: {'intensity': const DoubleValue(1.0)},
          ),
        );
        final clip = doc.addResource(
          AnimationClipResource(
            doc.newId(),
            name: 'pulse',
            tracks: [
              AnimationTrackSpec(
                targetPath: 'lamp',
                property: 'components.pointLight.intensity',
                data: KeyframedTrackData(
                  lanes: [
                    ScalarCurveLane(
                      '',
                      keys: [
                        ScalarKey(0, 1, interp: AnimationKeyInterp.linear),
                        ScalarKey(60, 3, interp: AnimationKeyInterp.linear),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        root.components.add(
          ComponentSpec(
            'animationPlayer',
            properties: {
              'clips': ListValue([ResourceRefValue(clip.id)]),
              'autoplay': const StringValue('pulse'),
            },
          ),
        );

        final live = realizeScene(doc);
        final liveRoot = live.getChildByName('root')!;
        final player = liveRoot
            .getComponents<AnimationPlayerComponent>()
            .single;
        final light = live
            .getChildByName('lamp')!
            .getComponents<PointLightComponent>()
            .single;

        expect(player.sourceClipIds, [clip.id]);
        expect(player.animations.map((a) => a.name), ['pulse']);

        // Mount (autoplay fires) and let onLoad settle, then tick.
        for (final component in liveRoot.getComponents<Component>()) {
          // ignore: invalid_use_of_internal_member
          component.mount();
        }
        for (final component
            in live.getChildByName('lamp')!.getComponents<Component>()) {
          // ignore: invalid_use_of_internal_member
          component.mount();
        }
        await Future<void>.delayed(Duration.zero);
        expect(player.playing, isTrue);
        expect(player.bindingDiagnostics, isEmpty);

        live.scenePrePass(0.5);
        expect(light.light.intensity, closeTo(2.0, 1e-5));

        // Serialization restores the clip references on the component.
        final restored = serializeScene(live);
        final serializedPlayer = restored.nodes.values
            .expand((n) => n.components)
            .singleWhere((c) => c.type == 'animationPlayer');
        final refs =
            (serializedPlayer.properties['clips']! as ListValue).values;
        expect(refs, hasLength(1));
        // One clip, though realize built a parsed copy and a player copy,
        // and the player's reference names it.
        final clips = restored.resources.values
            .whereType<AnimationClipResource>()
            .toList();
        expect(clips, hasLength(1));
        expect((refs.single as ResourceRefValue).id, clips.single.id);
        expect(
          (serializedPlayer.properties['autoplay']! as StringValue).value,
          'pulse',
        );
      },
    );

    test(
      'a bone map rebinds clip tracks onto a differently named rig',
      () async {
        final doc = SceneDocument();
        final root = doc.createNode(name: 'root', root: true);
        // The rig names its bone Pelvis; the clip targets Hips.
        final pelvis = doc.createNode(name: 'Pelvis');
        root.children.add(pelvis.id);
        final clip = doc.addResource(
          AnimationClipResource(
            doc.newId(),
            name: 'sway',
            tracks: [
              AnimationTrackSpec(
                targetPath: 'Hips',
                property: AnimationTrackProperties.translation,
                data: KeyframedTrackData(
                  lanes: [
                    ScalarCurveLane(
                      'x',
                      keys: [
                        ScalarKey(0, 0, interp: AnimationKeyInterp.linear),
                        ScalarKey(60, 2, interp: AnimationKeyInterp.linear),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        final boneMap = doc.addResource(
          BoneMapResource(
            doc.newId(),
            name: 'universal-to-rig',
            entries: {'Hips': 'Pelvis'},
          ),
        );
        root.components.add(
          ComponentSpec(
            'animationPlayer',
            properties: {
              'clips': ListValue([ResourceRefValue(clip.id)]),
              'boneMap': ResourceRefValue(boneMap.id),
              'autoplay': const StringValue('sway'),
            },
          ),
        );

        final live = realizeScene(doc);
        final player = live
            .getChildByName('root')!
            .getComponents<AnimationPlayerComponent>()
            .single;
        for (final component
            in live.getChildByName('root')!.getComponents<Component>()) {
          // ignore: invalid_use_of_internal_member
          component.mount();
        }
        await Future<void>.delayed(Duration.zero);
        expect(player.bindingDiagnostics, isEmpty);

        live.scenePrePass(0.5);
        final bone = live.getChildByName('Pelvis')!;
        expect(bone.localTransform.getTranslation().x, closeTo(1.0, 1e-5));
      },
    );

    test(
      'a state machine transitions on parameters and consumes triggers',
      () async {
        final doc = SceneDocument();
        final root = doc.createNode(name: 'root', root: true);
        final bone = doc.createNode(name: 'bone');
        root.children.add(bone.id);

        AnimationClipResource makeClip(String name, double x) =>
            doc.addResource(
              AnimationClipResource(
                doc.newId(),
                name: name,
                duration: 60,
                tracks: [
                  AnimationTrackSpec(
                    targetPath: 'bone',
                    property: AnimationTrackProperties.translation,
                    data: KeyframedTrackData(
                      lanes: [
                        ScalarCurveLane(
                          'x',
                          keys: [
                            ScalarKey(0, x, interp: AnimationKeyInterp.linear),
                            ScalarKey(60, x, interp: AnimationKeyInterp.linear),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );

        final idle = makeClip('idle', 0);
        final run = makeClip('run', 5);
        final machine = doc.addResource(
          AnimationStateMachineResource(
            doc.newId(),
            name: 'locomotion',
            parameters: [
              MachineParameter(
                'speed',
                'number',
                defaultValue: const DoubleValue(0),
              ),
              MachineParameter('jump', 'trigger'),
            ],
            states: [
              MachineState('idle', clip: idle.id),
              MachineState('run', clip: run.id),
            ],
            transitions: [
              MachineTransition(
                from: 'idle',
                to: 'run',
                duration: 0,
                conditions: [
                  MachineCondition('speed', 'gt', const DoubleValue(0.5)),
                ],
              ),
              MachineTransition(
                from: 'run',
                to: 'idle',
                duration: 0,
                conditions: [
                  MachineCondition('speed', 'le', const DoubleValue(0.5)),
                ],
              ),
            ],
            defaultState: 'idle',
          ),
        );
        root.components.add(
          ComponentSpec(
            'animationStateMachine',
            properties: {'machine': ResourceRefValue(machine.id)},
          ),
        );

        final live = realizeScene(doc);
        final liveRoot = live.getChildByName('root')!;
        final component = liveRoot
            .getComponents<AnimationStateMachineComponent>()
            .single;
        final changes = <String>[];
        component.stateChanges.listen((c) => changes.add(c.to));
        for (final c in liveRoot.getComponents<Component>()) {
          // ignore: invalid_use_of_internal_member
          c.mount();
        }
        await Future<void>.delayed(Duration.zero);

        expect(component.state, 'idle');
        live.scenePrePass(0.1);
        expect(
          live.getChildByName('bone')!.localTransform.getTranslation().x,
          closeTo(0, 1e-5),
        );

        component.setNumber('speed', 1.0);
        live.scenePrePass(0.1);
        expect(component.state, 'run');
        live.scenePrePass(0.1);
        expect(
          live.getChildByName('bone')!.localTransform.getTranslation().x,
          closeTo(5, 1e-5),
        );

        component.setNumber('speed', 0.0);
        live.scenePrePass(0.1);
        expect(component.state, 'idle');
        await Future<void>.delayed(Duration.zero);
        expect(changes, ['idle', 'run', 'idle']);

        // Triggers clear at the end of the tick when nothing consumes them.
        component.fire('jump');
        live.scenePrePass(0.1);
        component.setNumber('speed', 1.0);
        live.scenePrePass(0.1);
        expect(component.state, 'run');
      },
    );

    test('binding diagnostics report unresolvable tracks', () async {
      final doc = SceneDocument();
      final root = doc.createNode(name: 'root', root: true);
      final clip = doc.addResource(
        AnimationClipResource(
          doc.newId(),
          name: 'ghost',
          tracks: [
            AnimationTrackSpec(
              targetPath: 'nobody',
              property: 'visible',
              data: KeyframedTrackData(
                lanes: [
                  DiscreteCurveLane(
                    keys: [DiscreteKey(0, const BoolValue(false))],
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      root.components.add(
        ComponentSpec(
          'animationPlayer',
          properties: {
            'clips': ListValue([ResourceRefValue(clip.id)]),
          },
        ),
      );

      final live = realizeScene(doc);
      final player = live
          .getChildByName('root')!
          .getComponents<AnimationPlayerComponent>()
          .single;
      for (final component
          in live.getChildByName('root')!.getComponents<Component>()) {
        // ignore: invalid_use_of_internal_member
        component.mount();
      }
      await Future<void>.delayed(Duration.zero);
      expect(player.bindingDiagnostics['ghost'], isNotEmpty);
      expect(player.bindingDiagnostics['ghost']!.single, contains('nobody'));
    });
  });
}

void _sampledPropertyTrackTests() {
  group('sampled property tracks', () {
    double evaluate({required bool withTangents, required double t}) {
      final doc = SceneDocument();
      LocalId floats(List<double> values) => doc
          .addPayload(
            PayloadSpec(
              doc.newId(),
              encoding: PayloadEncoding.floats,
              bytes: Float32List.fromList(values).buffer.asUint8List(),
            ),
          )
          .id;
      final clip = AnimationClipResource(
        doc.newId(),
        name: 'fade',
        tracks: [
          AnimationTrackSpec(
            targetPath: 'lamp',
            property: 'components.light.intensity',
            data: SampledTrackData(
              timeline: floats([0, 1]),
              keyframes: floats([0, 1]),
              interpolation: AnimationInterpolation.cubicSpline,
              inTangents: withTangents ? floats([0, 0]) : null,
              outTangents: withTangents ? floats([3, 0]) : null,
            ),
          ),
        ],
      );
      final track = buildAnimationClip(
        doc,
        clip,
        (_) => null,
      )!.propertyTracks.single;
      final out = Float64List(1);
      (track.evaluator as engine.LanesEvaluator).evaluate(
        t,
        out,
        Float64List(1),
      );
      return out[0];
    }

    test('a cubic spline follows its tangent payloads', () {
      // Hermite at the midpoint: half the value plus an eighth of the
      // out tangent.
      expect(evaluate(withTangents: true, t: 0.5), closeTo(0.875, 1e-4));
    });

    test('a cubic spline without tangents plays linear', () {
      expect(evaluate(withTangents: false, t: 0.5), closeTo(0.5, 1e-6));
    });
  });
}
