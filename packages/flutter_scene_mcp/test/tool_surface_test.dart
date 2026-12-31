import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:flutter_scene_mcp/flutter_scene_mcp.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

EditorToolSurface _surface() => EditorToolSurface.of(
  EditorSession(SceneDocument(allocator: IdAllocator(session: 1))),
);

void main() {
  group('bootstrap surface', () {
    test('offers a small curated set, not the full registry', () {
      final surface = _surface();
      final names = surface.bootstrapTools().map((t) => t.name).toSet();
      expect(names, contains('run_command'));
      expect(names, contains('search_commands'));
      expect(names, contains('describe_scene'));
      // The bootstrap set is far smaller than the full command set.
      expect(surface.bootstrapTools().length, lessThan(builtinCommands.length));
    });
  });

  group('command gateway', () {
    test('search_commands finds a command with its argument schema', () async {
      final result = await _surface().dispatch('search_commands', {
        'query': 'transform',
      });
      final commands = result['commands'] as List;
      final names = [for (final c in commands) (c as Map)['name']];
      expect(names, contains('setNodeTransform'));
      final entry =
          commands.firstWhere((c) => (c as Map)['name'] == 'setNodeTransform')
              as Map;
      expect((entry['inputSchema'] as Map)['properties'], contains('nodeId'));
    });

    test('run_command runs a command and reports it as undoable', () async {
      final surface = _surface();
      final created = await surface.dispatch('run_command', {
        'command': 'createNode',
        'params': {'name': 'Root'},
      });
      expect(created['ok'], isTrue);
      expect(created['canUndo'], isTrue);
      // The result names what the command created, so agents can chain.
      final createdIds = created['created'] as List;
      expect(createdIds, hasLength(1));
      expect((createdIds.single as Map)['kind'], 'node');
      expect((createdIds.single as Map)['id'], isNotEmpty);

      final scene = await surface.dispatch('describe_scene', {});
      final roots = scene['roots'] as List;
      expect(roots, hasLength(1));
      expect((roots.single as Map)['name'], 'Root');
    });

    test('run_command surfaces a bad command as a ToolError', () {
      expect(
        () => _surface().dispatch('run_command', {'command': 'nope'}),
        throwsA(isA<ToolError>()),
      );
    });
  });

  cameraTests();
  documentTests();

  group('perception and references', () {
    test('get_node resolves by slash path and returns detail', () async {
      final surface = _surface();
      await surface.dispatch('run_command', {
        'command': 'createNode',
        'params': {'name': 'Parent'},
      });
      final parentPath =
          (((await surface.dispatch('describe_scene', {}))['roots'] as List)
                      .single
                  as Map)['path']
              as String;
      await surface.dispatch('run_command', {
        'command': 'createNode',
        'params': {'name': 'Child', 'parentId': await _firstRootId(surface)},
      });

      final detail = await surface.dispatch('get_node', {'ref': parentPath});
      expect(detail['name'], 'Parent');
      expect(detail['children'], hasLength(1));
    });

    test('select_node by path updates the selection', () async {
      final surface = _surface();
      await surface.dispatch('run_command', {
        'command': 'createNode',
        'params': {'name': 'Target'},
      });
      final result = await surface.dispatch('select_node', {'ref': 'Target'});
      expect(result['primaryPath'], 'Target');
    });

    test('get_node on a missing ref throws ToolError', () {
      expect(
        () => _surface().dispatch('get_node', {'ref': 'Nope/Missing'}),
        throwsA(isA<ToolError>()),
      );
    });
  });
}

Future<String> _firstRootId(EditorToolSurface surface) async {
  final roots = (await surface.dispatch('describe_scene', {}))['roots'] as List;
  return (roots.first as Map)['id'] as String;
}

EditorToolSurface _surfaceWithCamera(List<ViewportCameraPose> writes) {
  var pose = ViewportCameraPose(
    azimuth: 0.4,
    elevation: 0.3,
    radius: 8,
    target: Vector3.zero(),
    orthographic: false,
  );
  final session = EditorSession(
    SceneDocument(allocator: IdAllocator(session: 1)),
  );
  return EditorToolSurface(
    () => session,
    readCamera: () => pose,
    writeCamera: (next) {
      pose = next;
      writes.add(next);
    },
    frameNode: (_) => true,
  );
}

void cameraTests() {
  group('camera tools', () {
    test('absent without a camera hook, offered with one', () {
      final without = _surface().bootstrapTools().map((t) => t.name);
      expect(without, isNot(contains('set_viewport_camera')));
      final with_ = _surfaceWithCamera([]).bootstrapTools().map((t) => t.name);
      expect(
        with_,
        containsAll([
          'get_viewport_camera',
          'set_viewport_camera',
          'frame_node',
        ]),
      );
    });

    test('set_viewport_camera merges partial poses', () async {
      final writes = <ViewportCameraPose>[];
      final surface = _surfaceWithCamera(writes);
      final result = await surface.dispatch('set_viewport_camera', {
        'radius': 3.5,
        'orthographic': true,
      });
      expect(writes.single.radius, 3.5);
      expect(writes.single.orthographic, isTrue);
      expect(writes.single.azimuth, 0.4);
      expect(result['radius'], 3.5);
    });

    test('frame_node resolves the ref and reports the new pose', () async {
      final writes = <ViewportCameraPose>[];
      final surface = _surfaceWithCamera(writes);
      await surface.dispatch('run_command', {
        'command': 'createNode',
        'params': {'name': 'Subject'},
      });
      final result = await surface.dispatch('frame_node', {'ref': 'Subject'});
      expect(result['azimuth'], 0.4);
    });

    test('camera tools error without a viewport', () {
      expect(
        () => _surface().dispatch('get_viewport_camera', {}),
        throwsA(isA<ToolError>()),
      );
    });
  });

  group('resource listing and run_command hints', () {
    test('list_resources reports orphan resources with kinds', () async {
      final surface = _surface();
      await surface.dispatch('run_command', {
        'command': 'createCuboidGeometry',
        'params': {
          'extents': {'x': 1, 'y': 1, 'z': 1},
        },
      });
      final result = await surface.dispatch('list_resources', {});
      final resources = result['resources'] as List;
      expect(resources, hasLength(1));
      expect((resources.single as Map)['kind'], 'geometry');
      expect((resources.single as Map)['id'], isNotEmpty);
    });

    test(
      'animation clips list and describe through the agent surface',
      () async {
        final surface = _surface();
        final created = await surface.dispatch('run_command', {
          'command': 'createAnimationClip',
          'params': {'name': 'wave'},
        });
        final clipId =
            ((created['created'] as List).single as Map)['id'] as String;
        expect(
          ((created['created'] as List).single as Map)['kind'],
          'resource',
        );
        await surface.dispatch('run_command', {
          'command': 'addAnimationTrack',
          'params': {'clipId': clipId, 'property': 'visible', 'path': 'arm'},
        });
        await surface.dispatch('run_command', {
          'command': 'setAnimationKeys',
          'params': {
            'clipId': clipId,
            'track': 0,
            'lane': 'v',
            'keys': [
              {'f': 0, 'v': true},
              {'f': 30, 'v': false},
            ],
          },
        });

        final list = await surface.dispatch('list_animation_clips', {});
        final entry = (list['clips'] as List).single as Map;
        expect(entry['name'], 'wave');
        expect(entry['frameRate'], [60, 1]);
        expect(entry['tracks'], 1);

        final detail = await surface.dispatch('describe_animation_clip', {
          'clip': clipId,
        });
        final track = (detail['tracks'] as List).single as Map;
        expect(track['property'], 'visible');
        expect(track['path'], 'arm');
        final data = track['data'] as Map;
        expect(data['kind'], 'keyframed');
        final lane = (data['lanes'] as List).single as Map;
        expect(lane['lane'], 'v');
        expect((lane['keys'] as List), hasLength(2));
        // Keys read back as the frames they were written with.
        expect(detail['frameRate'], [60, 1]);
        expect(detail['secondsPerFrame'], 1 / 60);
        expect(
          [for (final k in lane['keys'] as List) (k as Map)['f']],
          [0, 30],
        );
      },
    );

    test(
      'sequences list, describe and write back through the surface',
      () async {
        final surface = _surface();
        final batch = await surface.dispatch('run_commands', {
          'name': 'Build an intro',
          'commands': [
            {
              'command': 'createNode',
              'params': {'name': 'hero'},
              'as': 'hero',
            },
            {
              'command': 'createAnimationClip',
              'params': {'name': 'wave', 'duration': 30},
              'as': 'wave',
            },
            {
              'command': 'createSequence',
              'params': {'name': 'intro'},
              'as': 'seq',
            },
            {
              'command': 'addSequenceRole',
              'params': {
                'sequenceId': r'$seq',
                'name': 'hero',
                'node': r'$hero',
              },
            },
            {
              'command': 'addSequenceTrack',
              'params': {'sequenceId': r'$seq', 'role': 'hero', 'kind': 'clip'},
            },
            {
              'command': 'insertSequenceBlock',
              'params': {
                'sequenceId': r'$seq',
                'track': 0,
                'id': 'hello',
                'start': 12,
                'resource': r'$wave',
              },
            },
            {
              'command': 'setSequenceMarker',
              'params': {
                'sequenceId': r'$seq',
                'name': 'done',
                'at': 'block:hello.end',
              },
            },
            {
              'command': 'addComponent',
              'params': {
                'nodeId': r'$hero',
                'componentType': 'sequenceDirector',
                'properties': {
                  'sequences': [
                    {r'$resource': r'$seq'},
                  ],
                },
              },
            },
          ],
        });
        final bindings = batch['bindings'] as Map;
        final id = bindings['seq'] as String;

        final list = await surface.dispatch('list_sequences', {});
        final entry = (list['sequences'] as List).single as Map;
        expect(entry['id'], id);
        expect(entry['name'], 'intro');
        expect(entry['frameRate'], [60, 1]);
        expect(entry['durationFrames'], 42);
        expect(entry['roles'], ['hero']);
        expect(entry['tracks'], 1);
        expect(entry['markers'], 1);
        expect(entry['usedBy'], [bindings['hero']]);

        // By name as well as by id.
        final detail = await surface.dispatch('describe_sequence', {
          'sequence': 'intro',
        });
        expect(detail['id'], id);
        expect(detail['durationFrames'], 42);
        expect(detail.containsKey('problems'), isFalse);
        final marker = (detail['markers'] as List).single as Map;
        expect(marker['time'], {'at': 'block:hello.end', 'f': 42});
        final block =
            (((detail['tracks'] as List).single as Map)['blocks'] as List)
                    .single
                as Map;
        expect(block['resource'], bindings['wave']);

        // What was described goes straight back in, changed.
        block['start'] = 20;
        await surface.dispatch('run_command', {
          'command': 'setSequenceData',
          'params': {'sequenceId': id, 'sequence': detail},
        });
        final after = await surface.dispatch('describe_sequence', {
          'sequence': id,
        });
        expect(((after['markers'] as List).single as Map)['time'], {
          'at': 'block:hello.end',
          'f': 50,
        });
        expect(after.keys, isNot(contains('unknown')));
        expect(after['durationFrames'], 50);

        await expectLater(
          surface.dispatch('describe_sequence', {'sequence': 'nope'}),
          throwsA(isA<ToolError>()),
        );
        // A headless surface offers no preview.
        final names = [for (final tool in surface.bootstrapTools()) tool.name];
        expect(names, containsAll(['list_sequences', 'describe_sequence']));
        expect(names, isNot(contains('preview_sequence_time')));
      },
    );

    test('state machines describe through the agent surface', () async {
      final surface = _surface();
      final created = await surface.dispatch('run_command', {
        'command': 'createStateMachine',
        'params': {
          'name': 'doors',
          'machine': {
            'parameters': [
              {'name': 'open', 'kind': 'bool', 'default': false},
            ],
            'states': [
              {'name': 'closed'},
              {'name': 'opened'},
            ],
            'transitions': [
              {
                'from': 'closed',
                'to': 'opened',
                'conditions': [
                  {'param': 'open', 'op': 'eq', 'value': true},
                ],
              },
            ],
            'default': 'closed',
          },
        },
      });
      final machineId =
          ((created['created'] as List).single as Map)['id'] as String;
      final detail = await surface.dispatch('describe_state_machine', {
        'machine': machineId,
      });
      expect(detail['name'], 'doors');
      expect((detail['parameters'] as List).single, {
        'name': 'open',
        'kind': 'bool',
        'default': false,
      });
      final transition = (detail['transitions'] as List).single as Map;
      expect(transition['from'], 'closed');
      expect((transition['conditions'] as List).single, {
        'param': 'open',
        'op': 'eq',
        'value': true,
      });
      expect(detail['default'], 'closed');
    });

    test('run_command redirects undo/redo to the top-level tools', () {
      expect(
        () => _surface().dispatch('run_command', {'command': 'undo'}),
        throwsA(
          isA<ToolError>().having(
            (e) => e.message,
            'message',
            contains('top-level tool'),
          ),
        ),
      );
    });
  });
}

void documentTests() {
  group('document lifecycle', () {
    test('session tools error when no document is open', () {
      final surface = EditorToolSurface(() => null);
      expect(
        () => surface.dispatch('describe_scene', {}),
        throwsA(
          isA<ToolError>().having(
            (e) => e.message,
            'message',
            contains('new_document'),
          ),
        ),
      );
    });

    test(
      'session tools route through the host hooks and gate on them',
      () async {
        final log = <String>[];
        final surface = EditorToolSurface(
          () => null,
          runProject: () async {
            log.add('run');
            return true;
          },
          stopProject: () async => log.add('stop'),
          hotRestart: () async {
            log.add('restart');
            return true;
          },
          hotReload: () async {
            log.add('reload');
            return true;
          },
          reloadScene: () async {
            log.add('reloadScene');
            return true;
          },
          appState: () => {'state': 'running', 'appId': 'app-1'},
          listComponentTypes: () => [
            {'type': 'spin', 'doc': 'Spins.', 'provenance': 'live'},
          ],
          describeComponentType: (type) => type == 'spin'
              ? {
                  'type': 'spin',
                  'properties': [
                    {'name': 'speed', 'kind': 'number'},
                  ],
                }
              : null,
        );
        final names = surface.bootstrapTools().map((t) => t.name);
        expect(
          names,
          containsAll([
            'run_project',
            'stop_project',
            'hot_restart',
            'hot_reload',
            'reload_scene',
            'get_app_state',
          ]),
        );
        expect(await surface.dispatch('run_project', {}), {
          'ok': true,
          'started': true,
        });
        expect(await surface.dispatch('hot_restart', {}), {'ok': true});
        expect(await surface.dispatch('hot_reload', {}), {'ok': true});
        expect(await surface.dispatch('reload_scene', {}), {'ok': true});
        expect(
          (await surface.dispatch('get_app_state', {}))['state'],
          'running',
        );
        final types = await surface.dispatch('list_component_types', {});
        expect((types['types'] as List).single, {
          'type': 'spin',
          'doc': 'Spins.',
          'provenance': 'live',
        });
        final described = await surface.dispatch('describe_component_type', {
          'type': 'spin',
        });
        expect(described['type'], 'spin');
        expect(
          () => surface.dispatch('describe_component_type', {'type': 'nope'}),
          throwsA(isA<ToolError>()),
        );
        await surface.dispatch('stop_project', {});
        expect(log, ['run', 'restart', 'reload', 'reloadScene', 'stop']);

        // A headless surface offers none of them.
        final headless = EditorToolSurface(() => null);
        expect(
          headless.bootstrapTools().map((t) => t.name),
          isNot(contains('hot_restart')),
        );
        expect(
          () => headless.dispatch('hot_restart', {}),
          throwsA(isA<ToolError>()),
        );
      },
    );

    test('new/open/save route through the host hooks', () async {
      final log = <String>[];
      final surface = EditorToolSurface(
        () => null,
        newDocument: () async => log.add('new'),
        openDocument: (path) async => log.add('open:$path'),
        saveDocument: ({path}) async {
          log.add('save:$path');
          return path ?? '/kept.fscene';
        },
      );
      final names = surface.bootstrapTools().map((t) => t.name);
      expect(
        names,
        containsAll(['new_document', 'open_document', 'save_document']),
      );
      await surface.dispatch('new_document', {});
      await surface.dispatch('open_document', {'path': '/a.fscene'});
      final saved = await surface.dispatch('save_document', {
        'path': '/b.fscene',
      });
      expect(saved['path'], '/b.fscene');
      expect(log, ['new', 'open:/a.fscene', 'save:/b.fscene']);
    });

    test('save with no known path surfaces the failure', () {
      final surface = EditorToolSurface(
        () => null,
        saveDocument: ({path}) async =>
            throw const FormatException('never saved'),
      );
      expect(
        () => surface.dispatch('save_document', {}),
        throwsA(
          isA<ToolError>().having((e) => e.message, 'message', 'never saved'),
        ),
      );
    });
  });

  group('render graph tools', () {
    test('hidden without providers, offered with them', () async {
      final bare = _surface().bootstrapTools().map((t) => t.name).toSet();
      expect(bare, isNot(contains('list_render_passes')));
      expect(bare, isNot(contains('set_viewport_debug_mode')));

      final session = EditorSession(
        SceneDocument(allocator: IdAllocator(session: 1)),
      );
      final surface = EditorToolSurface(
        () => session,
        renderGraphCapture: ({required thumbnails, maxDimension}) async => {
          'thumbnails': thumbnails,
          'maxDimension': maxDimension,
        },
        renderGraphImage: (key, options) async =>
            ScreenshotResult(pngBytes: Uint8List(0), width: 1, height: 1),
        renderGraphPixel: (key, x, y) async => {'key': key, 'x': x, 'y': y},
        renderGraphScan: () async => {'offenders': const []},
        depthConflictScan: (options) async => {
          'conflicts': const [],
          'options': options,
        },
        listDebugModes: () => [
          {'id': 'final', 'label': 'Final output', 'active': true},
        ],
        setDebugMode: (id) async {},
      );
      final names = surface.bootstrapTools().map((t) => t.name).toSet();
      expect(
        names,
        containsAll({
          'list_render_passes',
          'capture_render_graph',
          'get_pass_output',
          'read_pass_pixel',
          'scan_for_nans',
          'scan_for_depth_conflicts',
          'list_viewport_debug_modes',
          'set_viewport_debug_mode',
        }),
      );
      final depth = await surface.dispatch('scan_for_depth_conflicts', {
        'width': 640,
        'limit': 5,
      });
      expect(depth['options'], {'width': 640, 'limit': 5});
      await expectLater(
        surface.dispatch('scan_for_depth_conflicts', {'height': 0}),
        throwsA(isA<ToolError>()),
      );
      final imageTools = {
        for (final def in surface.bootstrapTools())
          if (def.returnsImage) def.name,
      };
      expect(imageTools, contains('get_pass_output'));

      final metadata = await surface.dispatch('list_render_passes', {});
      expect(metadata['thumbnails'], isFalse);
      final capture = await surface.dispatch('capture_render_graph', {
        'maxDimension': 128,
      });
      expect(capture['thumbnails'], isTrue);
      expect(capture['maxDimension'], 128);
      final pixel = await surface.dispatch('read_pass_pixel', {
        'key': 'scene_color',
        'x': 3,
        'y': 4,
      });
      expect(pixel['x'], 3);
      final modes = await surface.dispatch('list_viewport_debug_modes', {});
      expect((modes['modes'] as List), hasLength(1));
      final set = await surface.dispatch('set_viewport_debug_mode', {
        'mode': 'final',
      });
      expect(set['ok'], isTrue);
      final image = await surface.dispatchImage('get_pass_output', {
        'key': 'scene_color',
      });
      expect(image['mimeType'], 'image/png');
    });

    test('introspection tools are hidden without their providers', () {
      final names = _surface().bootstrapTools().map((t) => t.name).toSet();
      expect(
        names.intersection({
          'get_render_stats',
          'list_draws',
          'get_draw',
          'list_shaders',
          'get_shader_info',
          'save_render_graph_capture',
        }),
        isEmpty,
      );
    });

    test('introspection tools dispatch to their providers', () async {
      final session = EditorSession(
        SceneDocument(allocator: IdAllocator(session: 1)),
      );
      Map<String, Object?>? drawOptions;
      final surface = EditorToolSurface(
        () => session,
        readRenderStats: (frames) => {'frames': frames, 'frameCount': 7},
        listDraws: (options) async {
          drawOptions = options;
          return {'total': 0, 'draws': const [], 'skips': const {}};
        },
        readDraw: (pass, order) async => {'pass': pass, 'order': order},
        listShaders: () async => {'bundles': const []},
        readShaderInfo: (name, {backend, includeSource = false}) async => {
          'name': name,
          'backend': backend,
          'includeSource': includeSource,
        },
        saveRenderCapture: (path, {required includeImages}) async => {
          'path': path,
          'includeImages': includeImages,
        },
      );
      expect(
        surface.bootstrapTools().map((t) => t.name).toSet(),
        containsAll({
          'get_render_stats',
          'list_draws',
          'get_draw',
          'list_shaders',
          'get_shader_info',
          'save_render_graph_capture',
        }),
      );

      final stats = await surface.dispatch('get_render_stats', {'frames': 30});
      expect(stats['frames'], 30);
      expect(await surface.dispatch('get_render_stats', {}), {
        'frames': 0,
        'frameCount': 7,
      });

      await surface.dispatch('list_draws', {
        'pass': 'opaque',
        'node': '/Root',
        'limit': 10,
      });
      expect(drawOptions!['pass'], 'opaque');
      expect(drawOptions!['limit'], 10);

      final draw = await surface.dispatch('get_draw', {'pass': 2, 'order': 5});
      expect(draw['pass'], 2);
      expect(draw['order'], 5);

      final shader = await surface.dispatch('get_shader_info', {
        'name': 'TextureFragment',
        'backend': 'vulkan',
        'includeSource': true,
      });
      expect(shader['backend'], 'vulkan');
      expect(shader['includeSource'], isTrue);
      expect(
        (await surface.dispatch('get_shader_info', {'name': 'x'}))['backend'],
        isNull,
      );

      final saved = await surface.dispatch('save_render_graph_capture', {
        'path': '/tmp/capture.json',
      });
      expect(saved['path'], '/tmp/capture.json');
      expect(saved['includeImages'], isTrue);
      expect(await surface.dispatch('list_shaders', {}), {'bundles': const []});
    });

    test('introspection tools reject bad arguments', () async {
      final session = EditorSession(
        SceneDocument(allocator: IdAllocator(session: 1)),
      );
      final surface = EditorToolSurface(
        () => session,
        listDraws: (options) async => const {},
        readDraw: (pass, order) async => const {},
        saveRenderCapture: (path, {required includeImages}) async => const {},
      );
      expect(
        () => surface.dispatch('list_draws', {'pass': true}),
        throwsA(isA<ToolError>()),
      );
      expect(
        () => surface.dispatch('list_draws', {'node': 3}),
        throwsA(isA<ToolError>()),
      );
      expect(
        () => surface.dispatch('get_draw', {'pass': 'opaque'}),
        throwsA(isA<ToolError>()),
      );
      expect(
        () => surface.dispatch('save_render_graph_capture', {}),
        throwsA(isA<ToolError>()),
      );
      // A tool whose provider is null stays unavailable rather than crashing.
      expect(
        () => surface.dispatch('get_render_stats', {}),
        throwsA(isA<ToolError>()),
      );
    });

    test('image dispatch rejects non-image tools and vice versa', () {
      final surface = _surface();
      expect(
        () => surface.dispatch('screenshot_viewport', {}),
        throwsA(isA<ToolError>()),
      );
      expect(
        () => surface.dispatchImage('describe_scene', {}),
        throwsA(isA<ToolError>()),
      );
    });
  });

  test('get_node reports world bounds from the host hook', () async {
    final session = EditorSession(
      SceneDocument(allocator: IdAllocator(session: 1)),
    );
    final surface = EditorToolSurface(
      () => session,
      nodeBounds: (_) => Aabb3.minMax(Vector3.zero(), Vector3(2, 4, 6)),
    );
    await surface.dispatch('run_command', {
      'command': 'createNode',
      'params': {'name': 'Box'},
    });
    final detail = await surface.dispatch('get_node', {'ref': 'Box'});
    final bounds = detail['worldBounds'] as Map;
    expect((bounds['max'] as Map)['y'], 4);
  });
}
