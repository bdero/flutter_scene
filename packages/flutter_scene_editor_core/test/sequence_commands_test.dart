// The sequence command set: building a sequence a command at a time, the
// anchors that keep its times in step, and the errors that name what is
// wrong.
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:scene/scene.dart' hide NodeChange;
import 'package:test/test.dart';

class _Fixture {
  _Fixture() : session = EditorSession.empty() {
    hero = _created('createNode', {'name': 'hero'});
    camera = _created('createNode', {'name': 'camera'});
    walk = _created('createAnimationClip', {'name': 'walk', 'duration': 48});
    sequence = _created('createSequence', {'name': 'intro'});
  }

  final EditorSession session;
  late final LocalId hero;
  late final LocalId camera;
  late final LocalId walk;
  late final LocalId sequence;

  LocalId _created(String command, Map<String, Object?> params) =>
      session.run(command, params).records.first.targetId;

  SequenceResource get value =>
      session.document.resource(sequence)! as SequenceResource;

  void run(String command, [Map<String, Object?> params = const {}]) =>
      session.run(command, {'sequenceId': sequence.toToken(), ...params});

  /// Adds a hero role and a clip track on it, as track 0.
  void cast() {
    run('addSequenceRole', {'name': 'hero', 'node': hero.toToken()});
    run('addSequenceTrack', {'role': 'hero', 'kind': 'clip'});
  }

  SequenceBlock block(String id) => [
    for (final track in value.tracks)
      if (track is SequenceBlockTrack) ...track.blocks,
  ].firstWhere((b) => b.id == id);

  SequenceMarker marker(String name) =>
      value.markers.firstWhere((m) => m.name == name);
}

Matcher _refuses(Object message) => throwsA(
  isA<CommandException>().having((e) => e.message, 'message', message),
);

void main() {
  late _Fixture f;
  setUp(() => f = _Fixture());

  group('creating', () {
    test('a new sequence is empty, on the default grid', () {
      expect(f.value.name, 'intro');
      expect(f.value.frameRate.numerator, 60);
      expect(f.value.duration, isNull);
      expect(f.value.tracks, isEmpty);
      expect(f.session.ask('listResources', {'kind': 'sequence'}).body, {
        'resources': [
          {'id': f.sequence.toToken(), 'kind': 'sequence'},
        ],
      });
    });

    test('a rate, a length and a whole structure can be given', () {
      final id = f._created('createSequence', {
        'name': 'film',
        'frameRate': 24,
        'duration': 240,
        'sequence': {
          'roles': [
            {'name': 'hero', 'node': f.hero.toToken()},
          ],
          'tracks': [
            {
              'role': 'hero',
              'kind': 'clip',
              'blocks': [
                {
                  'id': 'a',
                  'start': 0,
                  'resource': f.walk.toToken(),
                  'duration': 24,
                },
                {
                  'id': 'b',
                  'start': {'at': 'block:a.end', 'offset': 6, 'f': 999},
                  'duration': 12,
                  'resource': f.walk.toToken(),
                },
              ],
            },
          ],
        },
      });
      final film = f.session.document.resource(id)! as SequenceResource;
      expect(film.name, 'film');
      expect(film.frameRate.numerator, 24);
      expect(film.duration, 240);
      // The frame written beside the anchor is not believed.
      final blocks = (film.tracks.single as SequenceBlockTrack).blocks;
      expect(blocks[1].start.frame, 30);
    });

    test('a sequence needs a name', () {
      expect(
        () => f.session.run('createSequence', {'name': ''}),
        _refuses(contains('name cannot be empty')),
      );
    });

    test('a malformed structure is refused with what is wrong', () {
      expect(
        () => f.session.run('createSequence', {
          'name': 'bad',
          'sequence': {
            'tracks': [
              {'role': 'nobody', 'kind': 'clip'},
            ],
          },
        }),
        _refuses(contains('names the role "nobody"')),
      );
      expect(
        () => f.session.run('createSequence', {
          'name': 'bad',
          'sequence': {
            'roles': [
              {'name': 'r', 'node': 'not an id'},
            ],
          },
        }),
        throwsA(isA<CommandException>()),
      );
    });
  });

  group('roles', () {
    test('a role is declared, bound and unbound', () {
      f.run('addSequenceRole', {'name': 'hero'});
      f.run('addSequenceRole', {'name': 'cam', 'kind': 'camera'});
      expect(f.value.roles.map((r) => r.name), ['hero', 'cam']);
      expect(f.value.roles[1].kind, 'camera');
      expect(f.value.roles[0].node, isNull);

      f.run('bindSequenceRole', {'role': 'hero', 'node': f.hero.toToken()});
      expect(f.value.roles[0].node, f.hero);
      f.run('bindSequenceRole', {'role': 'hero'});
      expect(f.value.roles[0].node, isNull);
    });

    test('a role is refused when it repeats, is unknown or is in use', () {
      f.cast();
      expect(
        () => f.run('addSequenceRole', {'name': 'hero'}),
        _refuses(contains('Two roles are named "hero"')),
      );
      expect(
        () => f.run('addSequenceRole', {'name': 'x', 'kind': 'prop'}),
        _refuses(contains('kind "prop"')),
      );
      expect(
        () => f.run('bindSequenceRole', {'role': 'villain'}),
        _refuses(allOf(contains('no role "villain"'), contains('hero'))),
      );
      expect(
        () => f.run('removeSequenceRole', {'role': 'hero'}),
        _refuses(contains('used by track 0')),
      );
      f.run('removeSequenceTrack', {'track': 0});
      f.run('removeSequenceRole', {'role': 'hero'});
      expect(f.value.roles, isEmpty);
    });
  });

  group('tracks and keys', () {
    test('a curve track takes keys a lane at a time', () {
      f.run('addSequenceRole', {'name': 'hero', 'node': f.hero.toToken()});
      f.run('addSequenceTrack', {
        'role': 'hero',
        'property': 'transform.trs.t',
        'path': 'arm',
        'name': 'reach',
        'group': 'cast',
      });
      final track = f.value.tracks.single as SequenceCurveTrack;
      expect(track.spec.property, 'transform.trs.t');
      expect(track.spec.targetPath, 'arm');
      expect(track.name, 'reach');
      expect(f.value.groups, ['cast']);

      f.run('setSequenceKeys', {
        'track': 0,
        'lane': 'x',
        'keys': [
          {'f': 30, 'v': 2.0},
          {'f': 0, 'v': 0.0, 'i': 'linear'},
        ],
      });
      final lane =
          ((f.value.tracks.single as SequenceCurveTrack).spec.data
                      as KeyframedTrackData)
                  .lanes
                  .single
              as ScalarCurveLane;
      expect(lane.lane, 'x');
      expect(lane.keys.map((k) => k.frame), [0, 30]);
      expect(lane.keys.first.interp, AnimationKeyInterp.linear);
      expect(sequenceDuration(f.value), 30);

      f.run('setSequenceKeys', {'track': 0, 'lane': 'x', 'keys': <Object>[]});
      expect(
        ((f.value.tracks.single as SequenceCurveTrack).spec.data
                as KeyframedTrackData)
            .lanes,
        isEmpty,
      );
    });

    test('a track goes where index says', () {
      f.cast();
      f.run('addSequenceTrack', {'kind': 'sequence', 'index': 0});
      expect((f.value.tracks[0] as SequenceBlockTrack).kind, 'sequence');
      expect((f.value.tracks[1] as SequenceBlockTrack).kind, 'clip');
      expect(
        () => f.run('addSequenceTrack', {'kind': 'audio', 'index': 9}),
        _refuses(contains('out of range')),
      );
    });

    test('a track is refused when it cannot be what was asked', () {
      f.run('addSequenceRole', {'name': 'hero'});
      expect(
        () => f.run('addSequenceTrack', {'role': 'hero'}),
        _refuses(contains('needs "property"')),
      );
      expect(
        () => f.run('addSequenceTrack', {'role': 'hero', 'property': 'nope'}),
        throwsA(isA<CommandException>()),
      );
      expect(
        () => f.run('addSequenceTrack', {'role': 'hero', 'kind': 'hologram'}),
        _refuses(contains('kind "hologram"')),
      );
      expect(
        () => f.run('addSequenceTrack', {'kind': 'clip'}),
        _refuses(contains('names the role ""')),
      );
      expect(
        () => f.run('addSequenceTrack', {
          'role': 'hero',
          'kind': 'clip',
          'property': 'visible',
        }),
        _refuses(contains('takes no property')),
      );
      f.run('addSequenceTrack', {'role': 'hero', 'property': 'visible'});
      expect(
        () =>
            f.run('addSequenceTrack', {'role': 'hero', 'property': 'visible'}),
        _refuses(contains('second track driving visible')),
      );
    });

    test('keys are refused on a block track, off the grid or doubled', () {
      f.cast();
      f.run('addSequenceTrack', {
        'role': 'hero',
        'property': 'transform.trs.t',
      });
      expect(
        () => f.run('setSequenceKeys', {'track': 0, 'keys': <Object>[]}),
        _refuses(contains('holds blocks, not keys')),
      );
      expect(
        () => f.run('setSequenceKeys', {'track': 5, 'keys': <Object>[]}),
        _refuses(contains('out of range')),
      );
      expect(
        () => f.run('setSequenceKeys', {
          'track': 1,
          'lane': 'x',
          'keys': [
            {'f': 0.5, 'v': 1},
          ],
        }),
        _refuses(contains('whole frame')),
      );
      expect(
        () => f.run('setSequenceKeys', {
          'track': 1,
          'lane': 'x',
          'keys': [
            {'f': 3, 'v': 1},
            {'f': 3, 'v': 2},
          ],
        }),
        _refuses(contains('Two keys sit on frame 3')),
      );
    });
  });

  group('blocks', () {
    test('a clip placed with no length lasts as long as the clip', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'start': 12,
        'resource': f.walk.toToken(),
      });
      final block = f.block('b1');
      expect(block.start, const SequenceTime(12));
      expect(block.duration, 48);
      expect(block.resource, f.walk);
      expect(sequenceDuration(f.value), 60);
    });

    test('every field of a block can be given', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'run',
        'start': 6,
        'duration': 90,
        'resource': f.walk.toToken(),
        'sourceOffset': 12,
        'timeScale': 0.5,
        'loop': 'pingPong',
        'weight': 0.8,
        'fadeIn': 10,
        'fadeOut': 20,
      });
      final block = f.block('run');
      expect(block.duration, 90);
      expect(block.sourceOffset, 12);
      expect(block.timeScale, 0.5);
      expect(block.loop, SequenceBlockLoop.pingPong);
      expect(block.weight, 0.8);
      expect(block.fadeIn, 10);
      expect(block.fadeOut, 20);
    });

    test('an anchored block follows what it is anchored to', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
      });
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'b',
        'at': 'block:a.end',
        'offset': -6,
        'resource': f.walk.toToken(),
      });
      f.run('setSequenceMarker', {'name': 'cut', 'at': 'block:b.start'});
      expect(f.block('b').start.frame, 42);
      expect(f.marker('cut').time.frame, 42);

      // Moving the first block moves the second and the marker.
      f.run('setSequenceBlock', {'block': 'a', 'start': 30});
      expect(f.block('b').start.frame, 72);
      expect(f.marker('cut').time.frame, 72);
      // So does trimming it.
      f.run('setSequenceBlock', {'block': 'a', 'duration': 24});
      expect(f.block('b').start.frame, 48);
      expect(f.marker('cut').time.frame, 48);
      // An anchored block can be pinned to a frame again.
      f.run('setSequenceBlock', {'block': 'b', 'start': 100});
      expect(f.block('b').start, const SequenceTime(100));
      expect(f.marker('cut').time.frame, 100);
    });

    test('only the fields given change', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
        'fadeIn': 6,
        'loop': 'hold',
      });
      f.run('setSequenceBlock', {'block': 'a', 'timeScale': 2.0});
      final block = f.block('a');
      expect(block.timeScale, 2);
      expect(block.fadeIn, 6);
      expect(block.loop, SequenceBlockLoop.hold);
      expect(block.resource, f.walk);
      expect(block.duration, 48);
    });

    test('a block moves to another track of its kind', () {
      f.cast();
      f.run('addSequenceTrack', {'role': 'hero', 'kind': 'clip'});
      f.run('addSequenceTrack', {'kind': 'audio'});
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
      });
      f.run('setSequenceBlock', {'block': 'a', 'track': 1});
      expect((f.value.tracks[0] as SequenceBlockTrack).blocks, isEmpty);
      expect((f.value.tracks[1] as SequenceBlockTrack).blocks.single.id, 'a');
      expect(
        () => f.run('setSequenceBlock', {'block': 'a', 'track': 2}),
        _refuses(contains('holds audio blocks')),
      );
    });

    test('a block is refused when it is not well formed', () {
      f.cast();
      f.run('addSequenceTrack', {'role': 'hero', 'property': 'visible'});
      Map<String, Object?> base([Map<String, Object?> more = const {}]) => {
        'track': 0,
        'start': 0,
        'resource': f.walk.toToken(),
        ...more,
      };
      expect(
        () => f.run('insertSequenceBlock', {'track': 0, 'start': 0}),
        _refuses(contains('needs "duration"')),
      );
      expect(
        () => f.run('insertSequenceBlock', {
          'track': 0,
          'resource': f.walk.toToken(),
        }),
        _refuses(contains('needs "start" or "at"')),
      );
      expect(
        () => f.run('insertSequenceBlock', base({'at': 'marker:x'})),
        _refuses(contains('not both')),
      );
      expect(
        () => f.run('insertSequenceBlock', base({'offset': 2})),
        _refuses(contains('"offset" goes with "at"')),
      );
      expect(
        () => f.run('insertSequenceBlock', base({'track': 1})),
        _refuses(contains('holds keys, not blocks')),
      );
      expect(
        () => f.run('insertSequenceBlock', base({'loop': 'forever'})),
        _refuses(allOf(contains('forever'), contains('pingPong'))),
      );
      expect(
        () => f.run(
          'insertSequenceBlock',
          base({'duration': 10, 'fadeIn': 8, 'fadeOut': 8}),
        ),
        _refuses(contains('fades for longer than it lasts')),
      );
      expect(
        () => f.run('insertSequenceBlock', base({'timeScale': 0})),
        _refuses(contains('time scale')),
      );
      expect(
        () => f.run('insertSequenceBlock', {
          'track': 0,
          'start': 0,
          'duration': 10,
          'resource': f.sequence.toToken(),
        }),
        _refuses(contains('not a clip')),
      );
      f.run('insertSequenceBlock', base({'id': 'a'}));
      expect(
        () => f.run('insertSequenceBlock', base({'id': 'a'})),
        _refuses(contains('Two blocks have the id "a"')),
      );
      expect(
        () => f.run('setSequenceBlock', {'block': 'zz', 'start': 0}),
        _refuses(contains('no block "zz"')),
      );
      expect(
        () => f.run('insertSequenceBlock', {
          'track': 0,
          'at': 'marker:nowhere',
          'resource': f.walk.toToken(),
        }),
        _refuses(contains('marker "nowhere" that does not exist')),
      );
    });

    test('a block cannot be removed from under an anchor', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
      });
      f.run('setSequenceMarker', {'name': 'end', 'at': 'block:a.end'});
      expect(
        () => f.run('removeSequenceBlock', {'block': 'a'}),
        _refuses(contains('block "a" that does not exist')),
      );
      f.run('removeSequenceMarker', {'name': 'end'});
      f.run('removeSequenceBlock', {'block': 'a'});
      expect((f.value.tracks.single as SequenceBlockTrack).blocks, isEmpty);
    });

    test('a sequence cannot be placed inside itself', () {
      f.run('addSequenceTrack', {'kind': 'sequence'});
      expect(
        () => f.run('insertSequenceBlock', {
          'track': 0,
          'start': 0,
          'duration': 10,
          'resource': f.sequence.toToken(),
        }),
        _refuses(contains('inside itself')),
      );
    });

    test('anchors that chase each other are refused', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
      });
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'b',
        'at': 'block:a.end',
        'resource': f.walk.toToken(),
      });
      expect(
        () => f.run('setSequenceBlock', {'block': 'a', 'at': 'block:b.end'}),
        _refuses(contains('follows itself')),
      );
      // The refused edit left the sequence as it was.
      expect(f.block('a').start, const SequenceTime(0));
    });
  });

  group('markers', () {
    test('a marker is added, then changed by name', () {
      f.run('setSequenceMarker', {
        'name': 'title',
        'start': 24,
        'payload': 'in',
      });
      expect(f.marker('title').time, const SequenceTime(24));
      expect(f.marker('title').kind, SequenceMarkerKind.event);

      f.run('setSequenceMarker', {'name': 'title', 'start': 36});
      expect(f.value.markers, hasLength(1));
      expect(f.marker('title').time.frame, 36);
      expect(f.marker('title').payload, 'in');

      f.run('setSequenceMarker', {
        'name': 'title',
        'kind': 'hold',
        'skip': 'none',
      });
      expect(f.marker('title').kind, SequenceMarkerKind.hold);
      expect(f.marker('title').skip, SequenceSkipPolicy.none);
      expect(f.marker('title').time.frame, 36);
    });

    test('a branch names its target and its conditions', () {
      f.run('setSequenceData', {
        'sequence': {
          'parameters': [
            {'name': 'again', 'kind': 'bool'},
            {'name': 'count', 'kind': 'number'},
          ],
        },
      });
      expect(f.value.name, 'intro');
      f.run('setSequenceMarker', {'name': 'top', 'start': 0});
      f.run('setSequenceMarker', {
        'name': 'loop',
        'start': 60,
        'kind': 'branch',
        'target': 'top',
        'conditions': [
          {'param': 'again', 'value': true},
          {'param': 'count', 'op': 'lt', 'value': 3},
        ],
      });
      final marker = f.marker('loop');
      expect(marker.target, 'top');
      expect(marker.conditions.map((c) => '${c.param} ${c.op}'), [
        'again eq',
        'count lt',
      ]);
      expect((marker.conditions[1].value as DoubleValue).value, 3);

      expect(
        () => f.run('setSequenceMarker', {
          'name': 'bad',
          'start': 0,
          'kind': 'branch',
          'target': 'nowhere',
        }),
        _refuses(contains('branches to "nowhere"')),
      );
      expect(
        () => f.run('setSequenceMarker', {
          'name': 'bad',
          'start': 0,
          'kind': 'branch',
          'target': 'top',
          'conditions': [
            {'param': 'missing', 'value': true},
          ],
        }),
        _refuses(contains('parameter "missing"')),
      );
      expect(
        () => f.run('removeSequenceMarker', {'name': 'top'}),
        _refuses(contains('branches to "top"')),
      );
    });

    test('a marker is refused when it is not well formed', () {
      expect(
        () => f.run('setSequenceMarker', {'name': 'm'}),
        _refuses(contains('needs "start" or "at"')),
      );
      expect(
        () =>
            f.run('setSequenceMarker', {'name': 'm', 'start': 0, 'kind': 'x'}),
        _refuses(contains('hold')),
      );
      expect(
        () => f.run('setSequenceMarker', {'name': 'm', 'start': -4}),
        _refuses(contains('before frame 0')),
      );
      expect(
        () => f.run('removeSequenceMarker', {'name': 'm'}),
        _refuses(contains('no marker "m"')),
      );
    });
  });

  group('the transcript', () {
    List<Map<String, Object?>> cues(int start) => [
      {
        'id': 'c1',
        'start': start,
        'end': start + 60,
        'text': 'Hello there',
        'speaker': 'hero',
        'words': [
          ['Hello', start, start + 25],
          ['there', start + 30, start + 60],
        ],
      },
    ];

    test('what is cut to a word follows the word', () {
      f.cast();
      f.run('setSequenceTranscript', {'cues': cues(100)});
      f.run('setSequenceMarker', {'name': 'pop', 'at': 'word:c1.1.start'});
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'react',
        'at': 'cue:c1.end',
        'offset': 6,
        'resource': f.walk.toToken(),
      });
      expect(f.marker('pop').time.frame, 130);
      expect(f.block('react').start.frame, 166);
      expect(f.value.transcript.single.words[1].text, 'there');

      // A new take starts later, and everything cut to it moves.
      f.run('setSequenceTranscript', {'cues': cues(140)});
      expect(f.marker('pop').time.frame, 170);
      expect(f.block('react').start.frame, 206);
    });

    test('a cue cannot be dropped from under an anchor', () {
      f.run('setSequenceTranscript', {'cues': cues(0)});
      f.run('setSequenceMarker', {'name': 'pop', 'at': 'cue:c1.start'});
      expect(
        () => f.run('setSequenceTranscript', {'cues': <Object>[]}),
        _refuses(contains('no such cue')),
      );
      expect(
        () => f.run('setSequenceTranscript', {
          'cues': [
            {'id': 'c1', 'start': 10, 'end': 2},
          ],
        }),
        _refuses(contains('ends before it starts')),
      );
    });
  });

  group('the whole structure', () {
    test('what is read can be changed and written back', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
      });
      final read = f.session.ask('getResource', {
        'resourceId': f.sequence.toToken(),
      }).body;
      expect(read['kind'], 'sequence');
      final blocks =
          ((read['tracks']! as List).single as Map)['blocks'] as List;
      (blocks.single as Map)['start'] = 18;
      (read['markers'] = <Object>[]).add({'name': 'late', 'time': 90});
      f.run('setSequenceData', {'sequence': read});
      expect(f.block('a').start.frame, 18);
      expect(f.marker('late').time.frame, 90);
      expect(f.value.roles.single.node, f.hero);
      // What the reader added for information is not stored.
      expect(f.value.unknown, isEmpty);
    });

    test('a name and a length are set on their own', () {
      f.run('setSequenceMetadata', {'name': 'opening', 'duration': 300});
      expect(f.value.name, 'opening');
      expect(f.value.duration, 300);
      f.run('setSequenceMetadata', {'duration': 0});
      expect(f.value.duration, isNull);
      expect(f.value.name, 'opening');
      expect(
        () => f.run('setSequenceMetadata'),
        _refuses(contains('needs a name or a duration')),
      );
    });

    test('an old fault does not block an unrelated edit', () {
      f.cast();
      // The node a role is bound to is deleted afterwards.
      f.session.run('deleteNodes', {
        'nodeIds': [f.hero.toToken()],
      });
      expect(
        validateSequence(f.value, document: f.session.document),
        isNotEmpty,
      );
      f.run('setSequenceMarker', {'name': 'm', 'start': 4});
      expect(f.marker('m').time.frame, 4);
    });

    test('each edit is one undoable step', () {
      f.cast();
      f.run('insertSequenceBlock', {
        'track': 0,
        'id': 'a',
        'start': 0,
        'resource': f.walk.toToken(),
      });
      f.run('setSequenceBlock', {'block': 'a', 'start': 30});
      expect(f.block('a').start.frame, 30);
      f.session.undo();
      expect(f.block('a').start.frame, 0);
      f.session.undo();
      expect((f.value.tracks.single as SequenceBlockTrack).blocks, isEmpty);
      f.session.redo();
      f.session.redo();
      expect(f.block('a').start.frame, 30);
    });

    test(
      'a command names the resource it was given when it is no sequence',
      () {
        expect(
          () => f.session.run('addSequenceRole', {
            'sequenceId': f.walk.toToken(),
            'name': 'x',
          }),
          _refuses(contains('not a sequence')),
        );
      },
    );

    test('a batch builds a sequence and a director in one step', () {
      final session = EditorSession.empty();
      final batch = session.runAll([
        CommandCall('createNode', {'name': 'hero'}, 'hero'),
        CommandCall('createAnimationClip', {
          'name': 'wave',
          'duration': 30,
        }, 'wave'),
        CommandCall('createSequence', {'name': 'intro'}, 'seq'),
        CommandCall('addSequenceRole', {
          'sequenceId': r'$seq',
          'name': 'hero',
          'node': r'$hero',
        }),
        CommandCall('addSequenceTrack', {
          'sequenceId': r'$seq',
          'role': 'hero',
          'kind': 'clip',
        }),
        CommandCall('insertSequenceBlock', {
          'sequenceId': r'$seq',
          'track': 0,
          'id': 'hello',
          'start': 10,
          'resource': r'$wave',
        }),
        CommandCall('createNode', {'name': 'director'}, 'director'),
        CommandCall('addComponent', {
          'nodeId': r'$director',
          'componentType': 'sequenceDirector',
          'properties': {
            'sequences': [
              {r'$resource': r'$seq'},
            ],
            'autoplay': 'intro',
          },
        }),
      ], name: 'Build an intro');
      expect(batch.records, isNotEmpty);
      final sequence = session.document.resources.values
          .whereType<SequenceResource>()
          .single;
      final block =
          (sequence.tracks.single as SequenceBlockTrack).blocks.single;
      expect(block.id, 'hello');
      expect(block.duration, 30);
      expect(
        session.document.resource(block.resource!),
        isA<AnimationClipResource>(),
      );
      session.undo();
      expect(session.document.resources, isEmpty);
      expect(session.document.nodes, isEmpty);
    });
  });
}
