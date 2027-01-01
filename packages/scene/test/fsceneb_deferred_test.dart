import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

SceneDocument _sample({int? version}) {
  final doc = SceneDocument();
  if (version != null) doc.formatVersion = version;
  final node = doc.createNode(name: 'world', root: true);
  node.transform = TrsTransform(translation: Vector3(1, 2, 3));
  doc.addPayload(
    PayloadSpec(
      doc.newId(),
      encoding: PayloadEncoding.bytes,
      bytes: Uint8List.fromList(List.generate(64, (i) => i)),
    ),
  );
  return doc;
}

void main() {
  for (final version in [null, 6, 5]) {
    test('reads version ${version ?? 'current'} as readFsceneb does', () async {
      final bytes = writeFsceneb(_sample(version: version));
      final deferred = await readFscenebDeferred(bytes);
      expect(writeFsceneb(deferred), writeFsceneb(readFsceneb(bytes)));
      expect(deferred.formatVersion, currentFsceneVersion);
      expect(deferred.payloads.values.single.bytes, hasLength(64));
    });
  }

  test('migrates an old document rather than reading it as written', () async {
    final old = await readFscenebDeferred(writeFsceneb(_sample(version: 5)));
    final transform = old.rootNodes.single.transform as TrsTransform;
    expect(transform.translation, Vector3(1, 2, -3));
  });

  test('refuses a newer document and a damaged container', () async {
    final newer = writeFsceneb(_sample(version: currentFsceneVersion + 1));
    await expectLater(
      readFscenebDeferred(newer),
      throwsA(isA<FsceneVersionException>()),
    );
    final damaged = writeFsceneb(_sample())..[0] = 0;
    await expectLater(
      readFscenebDeferred(damaged),
      throwsA(isA<FscenebFormatException>()),
    );
  });
}
