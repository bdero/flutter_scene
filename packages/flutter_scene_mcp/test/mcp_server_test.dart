import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_mcp/client.dart';
import 'package:scene/scene.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:flutter_scene_mcp/flutter_scene_mcp.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/test.dart';

/// Connects an [MCPClient] to an [EditorMcpServer] over in-memory channels and
/// completes the initialize handshake, returning the live server connection.
Future<ServerConnection> _connect(EditorToolSurface surface) async {
  final clientToServer = StreamController<String>();
  final serverToClient = StreamController<String>();
  EditorMcpServer(
    StreamChannel<String>(clientToServer.stream, serverToClient.sink),
    surface,
  );
  final client = MCPClient(
    Implementation(name: 'test client', version: '1.0.0'),
  );
  final server = client.connectServer(
    StreamChannel<String>(serverToClient.stream, clientToServer.sink),
  );
  await server.initialize(
    InitializeRequest(
      protocolVersion: ProtocolVersion.latestSupported,
      capabilities: client.capabilities,
      clientInfo: client.implementation,
    ),
  );
  server.notifyInitialized();
  return server;
}

EditorSession _session() =>
    EditorSession(SceneDocument(allocator: IdAllocator(session: 1)));

Map<String, Object?> _text(CallToolResult result) =>
    jsonDecode((result.content.single as TextContent).text)
        as Map<String, Object?>;

void main() {
  group('EditorMcpServer transport', () {
    test('lists the curated bootstrap tools over the protocol', () async {
      final server = await _connect(EditorToolSurface.of(_session()));
      final tools = (await server.listTools(
        ListToolsRequest(),
      )).tools.map((t) => t.name).toSet();
      expect(tools, containsAll(['describe_scene', 'run_command', 'undo']));
      expect(tools, isNot(contains('screenshot_viewport')));
      await server.shutdown();
    });

    test('runs a command and reflects it in a perception call', () async {
      final server = await _connect(EditorToolSurface.of(_session()));

      final created = await server.callTool(
        CallToolRequest(
          name: 'run_command',
          arguments: {
            'command': 'createNode',
            'params': {'name': 'Root'},
          },
        ),
      );
      expect(_text(created)['ok'], isTrue);

      final scene = await server.callTool(
        CallToolRequest(name: 'describe_scene'),
      );
      final roots = _text(scene)['roots'] as List;
      expect((roots.single as Map)['name'], 'Root');
      await server.shutdown();
    });

    test('reports a bad command as a tool error, not a crash', () async {
      final server = await _connect(EditorToolSurface.of(_session()));
      final result = await server.callTool(
        CallToolRequest(name: 'run_command', arguments: {'command': 'nope'}),
      );
      expect(result.isError, isTrue);
      await server.shutdown();
    });

    test(
      'offers and serves the screenshot tool when a provider is set',
      () async {
        final pixels = Uint8List.fromList([1, 2, 3, 4]);
        final surface = EditorToolSurface.of(
          _session(),
          screenshot: () async =>
              ScreenshotResult(pngBytes: pixels, width: 2, height: 1),
        );
        final server = await _connect(surface);

        final tools = (await server.listTools(
          ListToolsRequest(),
        )).tools.map((t) => t.name).toSet();
        expect(tools, contains('screenshot_viewport'));

        final shot = await server.callTool(
          CallToolRequest(name: 'screenshot_viewport'),
        );
        final image = shot.content.single as ImageContent;
        expect(image.mimeType, 'image/png');
        expect(base64Decode(image.data), pixels);
        await server.shutdown();
      },
    );

    test(
      'offers and serves the window screenshot tool when a provider is set',
      () async {
        final viewportPixels = Uint8List.fromList([1, 2, 3, 4]);
        final windowPixels = Uint8List.fromList([5, 6, 7, 8]);
        final surface = EditorToolSurface.of(
          _session(),
          screenshot: () async =>
              ScreenshotResult(pngBytes: viewportPixels, width: 2, height: 1),
          windowScreenshot: () async =>
              ScreenshotResult(pngBytes: windowPixels, width: 4, height: 2),
        );
        final server = await _connect(surface);

        final tools = (await server.listTools(
          ListToolsRequest(),
        )).tools.map((t) => t.name).toSet();
        expect(tools, contains('screenshot_window'));

        final shot = await server.callTool(
          CallToolRequest(name: 'screenshot_window'),
        );
        final image = shot.content.single as ImageContent;
        expect(image.mimeType, 'image/png');
        expect(base64Decode(image.data), windowPixels);
        await server.shutdown();
      },
    );

    test('omits the window screenshot tool without a provider', () async {
      final surface = EditorToolSurface.of(_session());
      final server = await _connect(surface);
      final tools = (await server.listTools(
        ListToolsRequest(),
      )).tools.map((t) => t.name).toSet();
      expect(tools, isNot(contains('screenshot_window')));
      await server.shutdown();
    });

    test('serves host tools beside its own', () async {
      final calls = <Map<String, Object?>>[];
      final surface = EditorToolSurface(
        () => _session(),
        hostTools: [
          HostTool(
            definition: const ToolDefinition(
              name: 'ui_tap',
              description: 'Tap.',
              inputSchema: {'type': 'object', 'properties': {}},
            ),
            handler: (args) async {
              calls.add(args);
              if (args['fail'] == true) throw const ToolError('No target');
              return {'ok': true};
            },
          ),
          HostTool(
            definition: const ToolDefinition(
              name: 'ui_screenshot',
              description: 'Shot.',
              returnsImage: true,
              inputSchema: {'type': 'object', 'properties': {}},
            ),
            handler: (_) async => {
              'mimeType': 'image/png',
              'width': 1,
              'height': 1,
              'base64': base64Encode([9]),
            },
          ),
        ],
      );
      final server = await _connect(surface);
      final tools = (await server.listTools(
        ListToolsRequest(),
      )).tools.map((t) => t.name).toSet();
      expect(tools, containsAll(['ui_tap', 'ui_screenshot', 'describe_scene']));

      final tap = await server.callTool(
        CallToolRequest(name: 'ui_tap', arguments: {'x': 3}),
      );
      expect(_text(tap), {'ok': true});
      expect(calls.single, {'x': 3});

      final failed = await server.callTool(
        CallToolRequest(name: 'ui_tap', arguments: {'fail': true}),
      );
      expect(failed.isError, isTrue);
      expect((failed.content.single as TextContent).text, 'No target');

      final shot = await server.callTool(
        CallToolRequest(name: 'ui_screenshot'),
      );
      expect(base64Decode((shot.content.single as ImageContent).data), [9]);
      await server.shutdown();
    });
  });
}
