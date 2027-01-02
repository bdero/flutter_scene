import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
import 'package:scene_3d/src/importer/scene_registry.dart';

bool _isManifest(String key) =>
    key == 'AssetManifest.bin' || key == 'AssetManifest.bin.json';

ByteData _manifest(String key, Iterable<String> assets) {
  final bin = const StandardMessageCodec().encodeMessage({
    for (final asset in assets) asset: <Object>[],
  })!;
  if (key == 'AssetManifest.bin') return bin;
  final json = jsonEncode(
    base64.encode(bin.buffer.asUint8List(bin.offsetInBytes, bin.lengthInBytes)),
  );
  return ByteData.sublistView(utf8.encode(json));
}

/// Serves scene bytes, holding each read until [gate] completes when set.
final class _Bundle extends CachingAssetBundle {
  _Bundle(this.assets);

  final Map<String, Uint8List> assets;
  Completer<void>? gate;
  int reads = 0;

  @override
  Future<ByteData> load(String key) async {
    if (_isManifest(key)) return _manifest(key, assets.keys);
    reads++;
    await gate?.future;
    return ByteData.sublistView(assets[key]!);
  }
}

/// A model source whose import waits until it is cancelled or released.
class _WaitingSource extends SceneModelSource {
  _WaitingSource(this.key);

  final String key;
  final Completer<void> release = Completer<void>();
  LoadCancelToken? token;
  bool sawCancel = false;

  @override
  String get cacheKey => 'waiting:$key';

  @override
  Future<Uint8List> load() async => Uint8List(0);

  @override
  Future<Node> createNode() async {
    token = LoadCancelToken.current;
    reportLoadProgress(
      const LoadProgress(LoadStage.reading, completed: 1, total: 4),
    );
    await Future.any([release.future, token!.whenCancelled]);
    if (token!.isCancelled) {
      sawCancel = true;
      token!.throwIfCancelled();
    }
    reportLoadProgress(const LoadProgress.done());
    return Node(name: 'model');
  }
}

void main() {
  group('LoadCancelToken', () {
    test('cancels once and tells whoever waits', () async {
      final token = LoadCancelToken();
      expect(token.isCancelled, isFalse);
      token.throwIfCancelled();
      var heard = false;
      unawaited(token.whenCancelled.then((_) => heard = true));
      token
        ..cancel()
        ..cancel();
      await Future<void>.delayed(Duration.zero);
      expect(token.isCancelled, isTrue);
      expect(heard, isTrue);
      expect(token.throwIfCancelled, throwsA(isA<LoadCancelledException>()));
    });

    test('is ambient inside runWithLoadControl and absent outside', () async {
      expect(LoadCancelToken.current, isNull);
      final token = LoadCancelToken();
      final reports = <LoadProgress>[];
      await runWithLoadControl(
        () async {
          // Survives an asynchronous gap.
          await Future<void>.delayed(Duration.zero);
          expect(LoadCancelToken.current, same(token));
          reportLoadProgress(const LoadProgress(LoadStage.geometry));
        },
        cancelToken: token,
        onProgress: reports.add,
      );
      expect(reports.single.stage, LoadStage.geometry);
      expect(LoadCancelToken.current, isNull);
      reportLoadProgress(const LoadProgress.done());
      expect(reports, hasLength(1));
    });
  });

  test('LoadProgress.fraction only moves forward through a load', () {
    final sequence = [
      const LoadProgress(LoadStage.reading),
      const LoadProgress(LoadStage.geometry),
      const LoadProgress(LoadStage.textures, total: 4),
      const LoadProgress(LoadStage.textures, completed: 2, total: 4),
      const LoadProgress(LoadStage.textures, completed: 4, total: 4),
      const LoadProgress(LoadStage.materials),
      const LoadProgress(LoadStage.building),
      const LoadProgress.done(),
    ];
    var last = -1.0;
    for (final progress in sequence) {
      expect(
        progress.fraction,
        greaterThanOrEqualTo(last),
        reason: '$progress',
      );
      last = progress.fraction;
    }
    expect(sequence.first.fraction, 0);
    expect(sequence.last.fraction, 1);
    expect(sequence[3].fraction, closeTo(0.6, 1e-9));
  });

  group('importGlb', () {
    test('a cancelled token stops it before any work', () async {
      final token = LoadCancelToken()..cancel();
      // Not a model at all, which is never found out.
      await expectLater(
        Node.fromGlbBytes(Uint8List(4), cancelToken: token),
        throwsA(isA<LoadCancelledException>()),
      );
      await expectLater(
        runWithLoadControl(
          () => Node.fromGlbBytes(Uint8List(4)),
          cancelToken: token,
        ),
        throwsA(isA<LoadCancelledException>()),
      );
    });
  });

  group('loadScene', () {
    const key = 'packages/app/flutter_scene/scene/assets/level.fsceneb';
    late _Bundle bundle;

    setUp(() {
      clearSceneTemplateCache();
      final document = SceneDocument()
        ..addNode(NodeSpec(id: const LocalId(9, 1), name: 'root'), root: true);
      bundle = _Bundle({key: writeFsceneb(document)});
    });
    tearDown(clearSceneTemplateCache);

    test('reports each stage in order and ends done', () async {
      final reports = <LoadProgress>[];
      final root = await loadScene(
        'assets/level',
        bundle: bundle.assetSource,
        onProgress: reports.add,
      );
      expect(root.getChildByName('root'), isNotNull);
      expect(reports.map((r) => r.stage), [
        LoadStage.reading,
        LoadStage.textures,
        LoadStage.materials,
        LoadStage.building,
        LoadStage.building,
      ]);
      expect(reports.last.fraction, 1);
    });

    test('a cancelled token stops it before the file is read', () async {
      await expectLater(
        loadScene(
          'assets/level',
          bundle: bundle.assetSource,
          cancelToken: LoadCancelToken()..cancel(),
        ),
        throwsA(isA<LoadCancelledException>()),
      );
      expect(bundle.reads, 0);
      expect(sceneTemplateCacheCount(), 0);
    });

    test('cancelling mid-load drops the template nobody else wants', () async {
      bundle.gate = Completer<void>();
      final token = LoadCancelToken();
      final load = loadScene(
        'assets/level',
        bundle: bundle.assetSource,
        cancelToken: token,
      );
      final outcome = expectLater(load, throwsA(isA<LoadCancelledException>()));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(bundle.reads, 1);
      token.cancel();
      await outcome;
      expect(sceneTemplateCacheCount(), 0);
      // Letting the read finish now raises nothing.
      bundle.gate!.complete();
      await Future<void>.delayed(Duration.zero);

      // And the scene loads afresh afterwards.
      bundle.gate = null;
      final root = await loadScene('assets/level', bundle: bundle.assetSource);
      expect(root.getChildByName('root'), isNotNull);
    });

    test('one caller cancelling leaves another caller its scene', () async {
      bundle.gate = Completer<void>();
      final token = LoadCancelToken();
      final cancelled = loadScene(
        'assets/level',
        bundle: bundle.assetSource,
        cancelToken: token,
      );
      final kept = loadScene('assets/level', bundle: bundle.assetSource);
      final outcome = expectLater(
        cancelled,
        throwsA(isA<LoadCancelledException>()),
      );
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      await outcome;
      bundle.gate!.complete();
      final root = await kept;
      expect(root.getChildByName('root'), isNotNull);
      expect(bundle.reads, 1);
      expect(sceneTemplateCacheCount(), 1);
    });
  });

  group('SceneModel', () {
    late Node sceneRoot;

    setUp(() {
      sceneRoot = Node(name: 'scene-root');
      SceneModel.debugClearModelTemplateCache();
    });
    tearDown(SceneModel.debugClearModelTemplateCache);

    Widget host(List<Widget> children) =>
        SceneSubtree(parent: sceneRoot, children: children);

    testWidgets('unmounting mid-load cancels the import', (tester) async {
      final source = _WaitingSource('a');
      await tester.pumpWidget(host([SceneModel.from(source)]));
      await tester.pump();
      expect(source.token, isNotNull);
      expect(source.token!.isCancelled, isFalse);

      await tester.pumpWidget(host(const []));
      await tester.pump();
      expect(source.token!.isCancelled, isTrue);
      expect(source.sawCancel, isTrue);
    });

    testWidgets('a second widget on the model keeps the import going', (
      tester,
    ) async {
      final source = _WaitingSource('b');
      await tester.pumpWidget(
        host([
          SceneModel.from(source, key: const ValueKey(1)),
          SceneModel.from(source, key: const ValueKey(2)),
        ]),
      );
      await tester.pump();
      await tester.pumpWidget(
        host([SceneModel.from(source, key: const ValueKey(2))]),
      );
      await tester.pump();
      expect(source.token!.isCancelled, isFalse);

      source.release.complete();
      await tester.pump();
      await tester.pump();
      expect(sceneRoot.children.single.getChildByName('model'), isNotNull);
    });

    testWidgets('changing the source cancels the old import', (tester) async {
      final first = _WaitingSource('c');
      final second = _WaitingSource('d');
      await tester.pumpWidget(host([SceneModel.from(first)]));
      await tester.pump();
      await tester.pumpWidget(host([SceneModel.from(second)]));
      await tester.pump();
      expect(first.token!.isCancelled, isTrue);
      expect(second.token!.isCancelled, isFalse);
      second.release.complete();
      await tester.pump();
      await tester.pump();
      expect(sceneRoot.children.single.getChildByName('model'), isNotNull);
    });

    testWidgets('onProgress hears what the import reports', (tester) async {
      final source = _WaitingSource('e');
      final reports = <LoadProgress>[];
      await tester.pumpWidget(
        host([SceneModel.from(source, onProgress: reports.add)]),
      );
      await tester.pump();
      expect(reports.single.stage, LoadStage.reading);
      expect(reports.single.fraction, closeTo(0.0375, 1e-9));
      source.release.complete();
      await tester.pump();
      await tester.pump();
      expect(reports.last.fraction, 1);
    });
  });
}
