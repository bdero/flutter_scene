// Covers the sequence document: its encoding, anchored times, length,
// validation, and the ids it holds.

import 'dart:convert';

import 'package:scene/scene.dart';
import 'package:test/test.dart';

String _token(LocalId id) => id.toToken();

void main() {
  late SceneDocument doc;
  late LocalId hero;
  late LocalId camera;
  late LocalId walk;

  setUp(() {
    doc = SceneDocument();
    final root = doc.createNode(name: 'root', root: true);
    hero = doc.createNode(name: 'hero').id;
    camera = doc.createNode(name: 'camera').id;
    root.children.addAll([hero, camera]);
    walk = doc.newId();
    doc.addResource(AnimationClipResource(walk, name: 'walk', duration: 60));
  });

  // A sequence that uses every part of the model.
  SequenceResource full(LocalId id) => SequenceResource(
    id,
    name: 'intro',
    frameRate: const FrameRate(24),
    duration: 240,
    roles: [
      SequenceRole('hero', node: hero),
      SequenceRole('camera', kind: SequenceRoleKinds.camera, node: camera),
      SequenceRole('guest'),
    ],
    groups: ['cast', 'cameras'],
    parameters: [MachineParameter('skipped', 'bool')],
    tracks: [
      SequenceCurveTrack(
        role: 'hero',
        group: 'cast',
        name: 'slide',
        spec: AnimationTrackSpec(
          property: AnimationTrackProperties.translation,
          data: KeyframedTrackData(
            lanes: [
              ScalarCurveLane(
                'x',
                keys: [
                  ScalarKey(0, 0, interp: AnimationKeyInterp.linear),
                  ScalarKey(48, 3),
                ],
              ),
            ],
          ),
        ),
      ),
      SequenceBlockTrack(
        role: 'hero',
        kind: SequenceBlockKinds.clip,
        group: 'cast',
        blocks: [
          SequenceBlock(
            id: 'b1',
            start: const SequenceTime(12),
            duration: 60,
            resource: walk,
            loop: SequenceBlockLoop.loop,
            fadeIn: 6,
            fadeOut: 6,
          ),
          SequenceBlock(
            id: 'b2',
            start: const SequenceTime(66, anchor: 'block:b1.end', offset: -6),
            duration: 48,
            resource: walk,
            sourceOffset: 12,
            timeScale: 0.5,
            weight: 0.75,
            weightCurve: [ScalarKey(0, 0), ScalarKey(12, 1)],
            remap: [ScalarKey(0, 0), ScalarKey(48, 1.5)],
          ),
        ],
      ),
      SequenceBlockTrack(
        role: 'camera',
        kind: SequenceBlockKinds.camera,
        muted: true,
        blocks: [
          SequenceBlock(id: 'c1', start: const SequenceTime(0), duration: 120),
        ],
      ),
    ],
    markers: [
      SequenceMarker('title_in', const SequenceTime(24), payload: 'show'),
      SequenceMarker(
        'wait',
        const SequenceTime(100, anchor: 'cue:c1.end', offset: 4),
        kind: SequenceMarkerKind.hold,
      ),
      SequenceMarker(
        'jump',
        const SequenceTime(30, anchor: 'marker:title_in', offset: 6),
        kind: SequenceMarkerKind.branch,
        target: 'wait',
        conditions: [MachineCondition('skipped', 'eq', const BoolValue(true))],
        skip: SequenceSkipPolicy.none,
      ),
    ],
    transcript: [
      SequenceCue(
        id: 'c1',
        start: 48,
        end: 96,
        text: 'Hello there',
        speaker: 'hero',
        words: const [
          SequenceWord('Hello', 48, 70),
          SequenceWord('there', 72, 96),
        ],
      ),
    ],
    outputs: [
      SequenceOutput('wide', width: 1920, height: 1080),
      SequenceOutput(
        'tall',
        width: 1080,
        height: 1920,
        frameRate: const FrameRate(30000, 1001),
      ),
    ],
  );

  String encoded(SequenceResource sequence) =>
      jsonEncode(encodeSequence(sequence, _token));

  group('encoding', () {
    test('a sequence reads back as it was written', () {
      final id = doc.newId();
      final first = encodeSequence(full(id), _token);
      final back = decodeSequence(id, first);
      expect(jsonEncode(encodeSequence(back, _token)), jsonEncode(first));

      expect(back.name, 'intro');
      expect(back.frameRate.numerator, 24);
      expect(back.duration, 240);
      expect(back.roles.map((r) => r.name), ['hero', 'camera', 'guest']);
      expect(back.roles[1].kind, SequenceRoleKinds.camera);
      expect(back.roles[0].node, hero);
      expect(back.roles[2].node, isNull);
      expect(back.groups, ['cast', 'cameras']);
      final curve = back.tracks[0] as SequenceCurveTrack;
      expect(curve.role, 'hero');
      expect(curve.name, 'slide');
      expect(curve.spec.property, AnimationTrackProperties.translation);
      final blocks = (back.tracks[1] as SequenceBlockTrack).blocks;
      expect(blocks[0].loop, SequenceBlockLoop.loop);
      expect(blocks[0].resource, walk);
      expect(
        blocks[1].start,
        const SequenceTime(66, anchor: 'block:b1.end', offset: -6),
      );
      expect(blocks[1].timeScale, 0.5);
      expect(blocks[1].weightCurve, hasLength(2));
      expect(blocks[1].remap!.last.v, 1.5);
      expect((back.tracks[2] as SequenceBlockTrack).muted, isTrue);
      expect(back.markers[1].kind, SequenceMarkerKind.hold);
      expect(back.markers[2].target, 'wait');
      expect(back.markers[2].skip, SequenceSkipPolicy.none);
      expect(back.markers[2].conditions.single.param, 'skipped');
      expect(back.transcript.single.words.last.text, 'there');
      expect(back.outputs[1].frameRate.denominator, 1001);
    });

    test('a plain time is a number and an anchored one keeps its frame', () {
      final json = encodeSequence(full(doc.newId()), _token);
      final blocks = ((json['tracks'] as List)[1] as Map)['blocks'] as List;
      expect((blocks[0] as Map)['start'], 12);
      expect((blocks[1] as Map)['start'], {
        'at': 'block:b1.end',
        'offset': -6,
        'f': 66,
      });
      expect(((json['markers'] as List)[0] as Map)['time'], 24);
    });

    test('defaults are left out', () {
      final json = encodeSequence(
        SequenceResource(doc.newId(), name: 'bare'),
        _token,
      );
      expect(json.keys, ['kind', 'version', 'name', 'frameRate', 'tracks']);
    });

    test('a sequence rides in a document, as text and as binary', () {
      final id = doc.newId();
      doc.addResource(full(id));
      final expected = encoded(full(id));

      final text = readFscene(writeFscene(doc));
      expect(encoded(text.resources[id]! as SequenceResource), expected);

      final binary = readFsceneb(writeFsceneb(doc));
      expect(encoded(binary.resources[id]! as SequenceResource), expected);
    });

    test('keys this build does not know survive at every level', () {
      final id = doc.newId();
      final json = encodeSequence(full(id), _token);
      json['future'] = {'a': 1};
      ((json['roles'] as List)[0] as Map)['spawn'] = 'prefabs/hero.fscene';
      final blockTrack = (json['tracks'] as List)[1] as Map;
      blockTrack['color'] = 'red';
      ((blockTrack['blocks'] as List)[0] as Map)['note'] = 'trim later';
      ((json['tracks'] as List)[0] as Map)['solo'] = true;
      ((json['markers'] as List)[0] as Map)['color'] = 'blue';
      ((json['transcript'] as List)[0] as Map)['take'] = 3;
      ((json['outputs'] as List)[0] as Map)['overrides'] = {'camera': 'b'};
      ((json['parameters'] as List)[0] as Map)['hint'] = 'ui';

      final back = encodeSequence(decodeSequence(id, json), _token);
      expect(back['future'], {'a': 1});
      expect(((back['roles'] as List)[0] as Map)['spawn'], isNotNull);
      final backTrack = (back['tracks'] as List)[1] as Map;
      expect(backTrack['color'], 'red');
      expect(((backTrack['blocks'] as List)[0] as Map)['note'], 'trim later');
      expect(((back['tracks'] as List)[0] as Map)['solo'], isTrue);
      expect(((back['markers'] as List)[0] as Map)['color'], 'blue');
      expect(((back['transcript'] as List)[0] as Map)['take'], 3);
      expect(((back['outputs'] as List)[0] as Map)['overrides'], isNotNull);
      expect(((back['parameters'] as List)[0] as Map)['hint'], 'ui');
    });

    test('a sequence from a later engine is refused, not misread', () {
      final id = doc.newId();
      final json = encodeSequence(full(id), _token);
      json['version'] = SequenceResource.dataVersion + 1;
      expect(
        () => decodeSequence(id, json),
        throwsA(isA<FsceneVersionException>()),
      );
    });

    test('a malformed sequence says what is wrong', () {
      final id = doc.newId();
      Map<String, dynamic> fresh() => encodeSequence(full(id), _token);

      final fractional = fresh();
      (((fractional['tracks'] as List)[1] as Map)['blocks']
              as List)[0]['duration'] =
          1.5;
      expect(
        () => decodeSequence(id, fractional),
        throwsA(isA<FsceneFormatException>()),
      );

      final badLoop = fresh();
      (((badLoop['tracks'] as List)[1] as Map)['blocks'] as List)[0]['loop'] =
          'forever';
      expect(
        () => decodeSequence(id, badLoop),
        throwsA(
          isA<FsceneFormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('b1'), contains('forever'), contains('pingPong')),
          ),
        ),
      );

      final noAnchor = fresh();
      ((noAnchor['markers'] as List)[0] as Map)['time'] = {'offset': 2};
      expect(
        () => decodeSequence(id, noAnchor),
        throwsA(isA<FsceneFormatException>()),
      );

      final wrongType = fresh();
      wrongType['roles'] = [
        {'name': 7},
      ];
      expect(
        () => decodeSequence(id, wrongType),
        throwsA(isA<FsceneFormatException>()),
      );
    });
  });

  group('anchored times', () {
    SequenceResource chain({
      int cueEnd = 96,
      int b1Duration = 60,
    }) => SequenceResource(
      doc.newId(),
      roles: [SequenceRole('hero')],
      tracks: [
        SequenceBlockTrack(
          role: 'hero',
          kind: SequenceBlockKinds.clip,
          blocks: [
            SequenceBlock(
              id: 'b1',
              start: const SequenceTime(0, anchor: 'marker:go'),
              duration: b1Duration,
              resource: walk,
            ),
            SequenceBlock(
              id: 'b2',
              start: const SequenceTime(0, anchor: 'block:b1.end', offset: -6),
              duration: 10,
              resource: walk,
            ),
            SequenceBlock(
              id: 'b3',
              start: const SequenceTime(7),
              duration: 10,
              resource: walk,
            ),
          ],
        ),
      ],
      markers: [
        SequenceMarker(
          'go',
          const SequenceTime(0, anchor: 'cue:c1.end', offset: 4),
        ),
        SequenceMarker(
          'word',
          const SequenceTime(0, anchor: 'word:c1.1.start'),
        ),
        SequenceMarker(
          'after',
          const SequenceTime(0, anchor: 'block:b2.start', offset: 1),
        ),
      ],
      transcript: [
        SequenceCue(
          id: 'c1',
          start: 48,
          end: cueEnd,
          words: const [SequenceWord('a', 48, 60), SequenceWord('b', 64, 90)],
        ),
      ],
    );

    Map<String, int> frames(SequenceResource sequence) => {
      for (final marker in sequence.markers) marker.name: marker.time.frame,
      for (final track in sequence.tracks)
        if (track is SequenceBlockTrack)
          for (final block in track.blocks) block.id: block.start.frame,
    };

    test('a chain of anchors resolves through markers, blocks and cues', () {
      final resolved = resolveSequenceTimes(chain());
      expect(frames(resolved), {
        'go': 100,
        'word': 64,
        'after': 155,
        'b1': 100,
        'b2': 154,
        'b3': 7,
      });
      // The anchors themselves are kept.
      expect(resolved.markers.first.time.anchor, 'cue:c1.end');
      expect(resolved.markers.first.time.offset, 4);
    });

    test('moving what is followed moves what follows', () {
      final later = resolveSequenceTimes(chain(cueEnd: 120, b1Duration: 30));
      expect(frames(later), {
        'go': 124,
        'word': 64,
        'after': 149,
        'b1': 124,
        'b2': 148,
        'b3': 7,
      });
    });

    test('a resolved sequence comes back as the same object', () {
      final resolved = resolveSequenceTimes(chain());
      expect(identical(resolveSequenceTimes(resolved), resolved), isTrue);
      final plain = SequenceResource(doc.newId());
      expect(identical(resolveSequenceTimes(plain), plain), isTrue);
    });

    test('an anchor that follows itself is refused, naming the loop', () {
      final looped = chain().copyWith(
        markers: [
          SequenceMarker('go', const SequenceTime(0, anchor: 'block:b2.end')),
        ],
      );
      expect(
        () => resolveSequenceTimes(looped),
        throwsA(
          isA<SequenceAnchorException>().having(
            (e) => e.message,
            'message',
            allOf(contains('follows itself'), contains('b1'), contains('go')),
          ),
        ),
      );
    });

    test('an anchor that names nothing is refused, saying what', () {
      SequenceResource withMarker(String anchor) => SequenceResource(
        doc.newId(),
        markers: [SequenceMarker('m', SequenceTime(0, anchor: anchor))],
        transcript: [
          SequenceCue(
            id: 'c1',
            start: 0,
            end: 10,
            words: const [SequenceWord('a', 0, 5)],
          ),
        ],
      );
      for (final (anchor, expected) in [
        ('marker:nope', 'marker "nope"'),
        ('block:nope.start', 'block "nope"'),
        ('cue:nope.start', 'no such cue'),
        ('word:c1.4.start', 'no such word'),
        ('word:c1.start', 'no such word'),
        ('cue:c1.middle', '.start or .end'),
        ('block:b1', '.start or .end'),
        ('frame:12', 'must begin with'),
        ('nothing', 'must begin with'),
      ]) {
        expect(
          () => resolveSequenceTimes(withMarker(anchor)),
          throwsA(
            isA<SequenceAnchorException>().having(
              (e) => e.message,
              'message',
              contains(expected),
            ),
          ),
          reason: anchor,
        );
      }
    });
  });

  group('length', () {
    test('a sequence with no duration ends with its last content', () {
      final sequence = full(doc.newId()).copyWith(clearDuration: true);
      // The last block ends at 66 + 48, the camera block at 120.
      expect(sequenceContentEnd(sequence), 120);
      expect(sequenceDuration(sequence), 120);
      expect(sequenceDuration(full(doc.newId())), 240);
      expect(sequenceDuration(SequenceResource(doc.newId())), 0);
    });

    test('keys and markers count toward the end', () {
      final sequence = SequenceResource(
        doc.newId(),
        roles: [SequenceRole('a')],
        tracks: [
          SequenceCurveTrack(
            role: 'a',
            spec: AnimationTrackSpec(
              property: AnimationTrackProperties.translation,
              data: KeyframedTrackData(
                lanes: [
                  ScalarCurveLane(
                    'x',
                    keys: [ScalarKey(0, 0), ScalarKey(90, 1)],
                  ),
                ],
              ),
            ),
          ),
        ],
        markers: [SequenceMarker('late', const SequenceTime(300))],
      );
      expect(sequenceContentEnd(sequence), 300);
      expect(sequenceContentEnd(sequence.copyWith(markers: [])), 90);
    });
  });

  group('validation', () {
    test('a well formed sequence has no problems', () {
      final id = doc.newId();
      doc.addResource(full(id));
      expect(validateSequence(full(id), document: doc), isEmpty);
      expect(validateSequence(full(id)), isEmpty);
    });

    test('each problem is named', () {
      final other = doc.newId();
      doc.addResource(AnimationStateMachineResource(other, name: 'sm'));
      final sequence = SequenceResource(
        doc.newId(),
        duration: -1,
        roles: [
          SequenceRole('hero'),
          SequenceRole('hero'),
          SequenceRole('odd', kind: 'prop'),
          SequenceRole('lost', node: const LocalId(9, 9)),
        ],
        tracks: [
          SequenceBlockTrack(
            role: 'nobody',
            kind: SequenceBlockKinds.clip,
            blocks: [
              SequenceBlock(
                id: 'b1',
                start: const SequenceTime(-2),
                duration: 0,
                timeScale: 0,
                weight: 2,
                fadeIn: -1,
              ),
              SequenceBlock(
                id: 'b1',
                start: const SequenceTime(0),
                duration: 4,
                fadeIn: 3,
                fadeOut: 3,
                resource: other,
              ),
              SequenceBlock(
                id: 'b.2',
                start: const SequenceTime(0),
                duration: 4,
                resource: walk,
              ),
            ],
          ),
          SequenceBlockTrack(
            role: 'hero',
            kind: 'hologram',
            blocks: [
              SequenceBlock(id: 'h', start: const SequenceTime(0), duration: 1),
            ],
          ),
          SequenceBlockTrack(
            role: 'hero',
            kind: SequenceBlockKinds.component,
            blocks: [
              SequenceBlock(id: 'k', start: const SequenceTime(0), duration: 1),
            ],
          ),
          SequenceBlockTrack(
            role: 'hero',
            kind: SequenceBlockKinds.audio,
            blocks: [
              SequenceBlock(id: 'a', start: const SequenceTime(0), duration: 1),
            ],
          ),
          for (var i = 0; i < 2; i++)
            SequenceCurveTrack(
              role: 'hero',
              spec: AnimationTrackSpec(
                targetPath: 'arm',
                property: AnimationTrackProperties.rotation,
                data: KeyframedTrackData(),
              ),
            ),
          SequenceBlockTrack(role: '', kind: SequenceBlockKinds.clip),
        ],
        markers: [
          SequenceMarker('m', const SequenceTime(0)),
          SequenceMarker('m', const SequenceTime(-1)),
          SequenceMarker(
            'b',
            const SequenceTime(0),
            kind: SequenceMarkerKind.branch,
            target: 'gone',
            conditions: [MachineCondition('p', 'eq', const BoolValue(true))],
          ),
        ],
        transcript: [
          SequenceCue(id: 'c', start: 5, end: 2),
          SequenceCue(
            id: 'c',
            start: 0,
            end: 2,
            words: const [SequenceWord('w', 3, 1)],
          ),
        ],
        outputs: [
          SequenceOutput('o', width: 0, height: 10),
          SequenceOutput('o', width: 10, height: 10),
        ],
      );
      final problems = validateSequence(sequence, document: doc).join('\n');
      for (final expected in [
        'Two roles are named "hero"',
        'Role "odd" has the kind "prop"',
        'Role "lost" is bound to a node that does not exist',
        'The duration is negative',
        'Track 0 names the role "nobody"',
        'Block "b1" has no length',
        'Block "b1" starts before frame 0',
        'Block "b1" has a time scale of 0.0',
        'Block "b1" has a weight outside 0 to 1',
        'Block "b1" has a negative fade',
        'Block "b1" names no clip',
        'Two blocks have the id "b1"',
        'Block "b1" fades for longer than it lasts',
        'Block "b1" names a resource that is not a clip',
        'Block "b.2" has a dot or a colon in its id',
        'Track 1 has the kind "hologram"',
        'Block "k" names no component type',
        'Block "a" names no file',
        'Track 5 is a second track driving transform.trs.r',
        'Track 6 names the role ""',
        'Two markers are named "m"',
        'Marker "m" sits before frame 0',
        'Marker "b" branches to "gone"',
        'Marker "b" tests the parameter "p"',
        'Two cues have the id "c"',
        'Cue "c" ends before it starts',
        'A word of cue "c" ends before it starts',
        'Two outputs are named "o"',
        'Output "o" has no size',
      ]) {
        expect(problems, contains(expected));
      }
    });

    test('a track that places sequences or media needs no role', () {
      final placed = doc.newId();
      doc.addResource(SequenceResource(placed, name: 'inner'));
      final sequence = SequenceResource(
        doc.newId(),
        tracks: [
          SequenceBlockTrack(
            role: '',
            kind: SequenceBlockKinds.sequence,
            blocks: [
              SequenceBlock(
                id: 'n',
                start: const SequenceTime(0),
                duration: 10,
                resource: placed,
              ),
            ],
          ),
          SequenceBlockTrack(
            role: '',
            kind: SequenceBlockKinds.audio,
            blocks: [
              SequenceBlock(
                id: 'a',
                start: const SequenceTime(0),
                duration: 10,
                asset: 'audio/voice.wav',
              ),
            ],
          ),
        ],
      );
      expect(validateSequence(sequence, document: doc), isEmpty);
    });

    test('a sequence that places itself is caught at any depth', () {
      final outer = doc.newId();
      final inner = doc.newId();
      SequenceResource placing(LocalId id, LocalId placed) => SequenceResource(
        id,
        roles: [SequenceRole('r')],
        tracks: [
          SequenceBlockTrack(
            role: 'r',
            kind: SequenceBlockKinds.sequence,
            blocks: [
              SequenceBlock(
                id: 'n',
                start: const SequenceTime(0),
                duration: 10,
                resource: placed,
              ),
            ],
          ),
        ],
      );
      doc
        ..addResource(placing(outer, inner))
        ..addResource(placing(inner, outer));
      expect(
        validateSequence(placing(outer, inner), document: doc).single,
        contains('places the sequence inside itself'),
      );
      expect(
        validateSequence(placing(outer, outer), document: doc).single,
        contains('places the sequence inside itself'),
      );
    });
  });

  group('ids', () {
    test('remapping moves every id a sequence holds', () {
      final id = doc.newId();
      final target = SequenceCurveTrack(
        role: 'hero',
        spec: AnimationTrackSpec(
          target: camera,
          property: AnimationTrackProperties.translation,
          data: KeyframedTrackData(),
        ),
      );
      final source = full(id).copyWith(tracks: [...full(id).tracks, target]);
      LocalId shift(LocalId from) => LocalId(from.session + 1, from.index);
      final moved = remapSequence(source, shift);
      expect(moved.id, shift(id));
      expect(moved.roles[0].node, shift(hero));
      expect(moved.roles[2].node, isNull);
      expect(
        (moved.tracks[1] as SequenceBlockTrack).blocks[0].resource,
        shift(walk),
      );
      expect(
        (moved.tracks[3] as SequenceCurveTrack).spec.target,
        shift(camera),
      );
      // Nothing else moved.
      expect(
        encoded(
          remapSequence(moved, (to) => LocalId(to.session - 1, to.index)),
        ),
        encoded(source),
      );
    });

    test('an edited sequence is an animation change in a document diff', () {
      final id = doc.newId();
      doc.addResource(full(id));
      final edited = readFscene(writeFscene(doc));
      expect(diffScene(doc, edited).isEmpty, isTrue);

      final sequence = edited.resources[id]! as SequenceResource;
      edited.resources[id] = sequence.copyWith(duration: 300);
      expect(diffScene(doc, edited).animationsChanged, isTrue);
    });
  });
}
