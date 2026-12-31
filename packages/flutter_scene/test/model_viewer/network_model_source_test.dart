// Covers NetworkModelSource against a local server, through a download with
// progress, a missing file, and a connection dropped mid-body.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/network_model_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late String base;
  final requests = <String>[];
  final headersSeen = <String, String?>{};
  final body = Uint8List.fromList(List.generate(64 * 1024, (i) => i % 251));
  // Completed by a test to let a held response finish.
  late Completer<void> release;

  setUp(() async {
    // The test binding swaps in a client that answers 400 to everything.
    HttpOverrides.global = null;
    requests.clear();
    headersSeen.clear();
    release = Completer<void>();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      requests.add(request.uri.path);
      headersSeen['x-model-token'] = request.headers.value('x-model-token');
      final response = request.response;
      switch (request.uri.path) {
        case '/model.glb':
          response.contentLength = body.length;
          // In pieces, so the client sees the download grow.
          for (var offset = 0; offset < body.length; offset += 16 * 1024) {
            response.add(
              Uint8List.sublistView(body, offset, offset + 16 * 1024),
            );
            await response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          await response.close();
        case '/held.glb':
          response.contentLength = body.length;
          response.add(Uint8List.sublistView(body, 0, 1024));
          await response.flush();
          await release.future;
          response.add(Uint8List.sublistView(body, 1024));
          await response.close();
        case '/chunked.glb':
          // No content length, so the total is unknown.
          response.add(Uint8List.sublistView(body, 0, 1024));
          await response.flush();
          response.add(Uint8List.sublistView(body, 1024, 2048));
          await response.close();
        case '/dropped.glb':
          // Promises the whole body, sends its start, then hangs up.
          final socket = await response.detachSocket(writeHeaders: false);
          socket.write(
            'HTTP/1.1 200 OK\r\n'
            'content-length: ${body.length}\r\n'
            '\r\n',
          );
          socket.add(Uint8List.sublistView(body, 0, 1024));
          await socket.flush();
          socket.destroy();
        case '/error':
          response.statusCode = HttpStatus.internalServerError;
          response.write('broken');
          await response.close();
        default:
          response.statusCode = HttpStatus.notFound;
          response.write('no such model');
          await response.close();
      }
    });
  });

  tearDown(() async {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
  });

  test('downloads the bytes and reports progress', () async {
    final source = NetworkModelSource('$base/model.glb');
    expect(source.loadProgress, isNull);

    final load = source.load();
    final progress = source.loadProgress!;
    final seen = <double?>[];
    progress.addListener(() => seen.add(progress.value));

    final bytes = await load;
    expect(bytes, body);
    expect(seen, isNotEmpty);
    expect(seen.last, 1.0);
    final fractions = seen.whereType<double>().toList();
    expect(fractions, orderedEquals([...fractions]..sort()));
    expect(fractions.any((value) => value > 0.0 && value < 1.0), isTrue);
    // Nothing is in flight once the download is done.
    expect(source.loadProgress, isNull);
    expect(requests, ['/model.glb']);
  });

  test('sends the request headers', () async {
    final source = NetworkModelSource(
      '$base/model.glb',
      headers: const {'x-model-token': 'abc123'},
    );
    await source.load();
    expect(headersSeen['x-model-token'], 'abc123');
  });

  test('progress is null while the total is unknown', () async {
    final source = NetworkModelSource('$base/chunked.glb');
    final load = source.load();
    final progress = source.loadProgress!;
    final seen = <double?>[];
    progress.addListener(() => seen.add(progress.value));
    final bytes = await load;
    expect(bytes.length, 2048);
    expect(seen, [1.0]);
  });

  test('requests for one address share a download', () async {
    final first = NetworkModelSource('$base/held.glb');
    final second = NetworkModelSource('$base/held.glb');
    final a = first.load();
    final b = second.load();
    expect(second.loadProgress, same(first.loadProgress));
    release.complete();
    expect(await a, body);
    expect(identical(await a, await b), isTrue);
    expect(requests, ['/held.glb']);

    // A later request downloads again.
    release = Completer<void>()..complete();
    await NetworkModelSource('$base/held.glb').load();
    expect(requests, ['/held.glb', '/held.glb']);
  });

  test('a 404 throws with the status and the address', () async {
    final source = NetworkModelSource('$base/missing.glb');
    await expectLater(
      source.load(),
      throwsA(
        isA<NetworkModelException>()
            .having((e) => e.statusCode, 'statusCode', 404)
            .having((e) => e.url, 'url', '$base/missing.glb')
            .having((e) => e.cause, 'cause', isNull)
            .having(
              (e) => e.toString(),
              'toString',
              allOf(contains('HTTP 404'), contains('$base/missing.glb')),
            ),
      ),
    );
    expect(source.loadProgress, isNull);
  });

  test('a server error throws with its status', () async {
    await expectLater(
      NetworkModelSource('$base/error').load(),
      throwsA(
        isA<NetworkModelException>().having(
          (e) => e.statusCode,
          'statusCode',
          500,
        ),
      ),
    );
  });

  test('a dropped connection throws with the transport error', () async {
    final source = NetworkModelSource('$base/dropped.glb');
    await expectLater(
      source.load(),
      throwsA(
        isA<NetworkModelException>()
            .having((e) => e.statusCode, 'statusCode', isNull)
            .having((e) => e.url, 'url', '$base/dropped.glb')
            .having((e) => e.cause, 'cause', isA<HttpException>()),
      ),
    );
    expect(source.loadProgress, isNull);
  });

  test('a refused connection throws with the transport error', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    await expectLater(
      NetworkModelSource('http://127.0.0.1:$port/model.glb').load(),
      throwsA(
        isA<NetworkModelException>()
            .having((e) => e.statusCode, 'statusCode', isNull)
            .having((e) => e.cause, 'cause', isA<SocketException>()),
      ),
    );
  });

  test('a failed download can be tried again', () async {
    final source = NetworkModelSource('$base/missing.glb');
    await expectLater(source.load(), throwsA(isA<NetworkModelException>()));
    await expectLater(source.load(), throwsA(isA<NetworkModelException>()));
    expect(requests, ['/missing.glb', '/missing.glb']);
  });

  test('is keyed by its address', () {
    expect(
      const NetworkModelSource('https://example.com/a.glb').cacheKey,
      'network:https://example.com/a.glb',
    );
    expect(
      const NetworkModelSource(
        'https://example.com/a.glb',
        headers: {'a': 'b'},
      ).cacheKey,
      const NetworkModelSource('https://example.com/a.glb').cacheKey,
    );
  });
}
