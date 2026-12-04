@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene_editor/flutter_scene_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  final exe = Platform.isWindows ? 'flutter.bat' : 'flutter';
  final sep = Platform.pathSeparator;
  final pathSep = Platform.isWindows ? ';' : ':';

  /// A fake SDK root with `bin/<flutter>` and `packages/flutter_tools`.
  String fakeSdk(String name) {
    final root = '${temp.path}$sep$name';
    Directory(
      '$root${sep}packages${sep}flutter_tools',
    ).createSync(recursive: true);
    Directory('$root${sep}bin').createSync(recursive: true);
    File('$root${sep}bin$sep$exe').writeAsStringSync('');
    return root;
  }

  Future<List<FlutterInstallation>> detect(
    Map<String, String> environment, {
    List<FlutterInstallation> exclude = const [],
    String? fromShell,
  }) => detectFlutterInstallations(
    environment: environment,
    exclude: exclude,
    loginShellFlutter: () async => fromShell,
  );

  setUp(() {
    temp = Directory.systemTemp.createTempSync('flutter_detection_');
    // Resolved paths compare against a canonical temp root (macOS /var is a
    // link to /private/var).
    temp = Directory(temp.resolveSymbolicLinksSync());
  });

  tearDown(() => temp.deleteSync(recursive: true));

  test('finds an SDK on PATH', () async {
    final root = fakeSdk('flutter');
    final found = await detect({
      'PATH': ['${temp.path}${sep}nothing', '$root${sep}bin'].join(pathSep),
    });
    expect(found, hasLength(1));
    expect(found.single.flutterBin, '$root${sep}bin$sep$exe');
    expect(found.single.sdkRoot, root);
    expect(found.single.id, startsWith('detected-'));
    expect(found.single.managed, isFalse);
  });

  test('lists one SDK found through several routes once', () async {
    final root = fakeSdk('flutter');
    final found = await detect({
      'FLUTTER_ROOT': root,
      'PATH': '$root${sep}bin',
    }, fromShell: '$root${sep}bin$sep$exe');
    expect(found, hasLength(1));
  });

  test('ids are stable across lookups', () async {
    final root = fakeSdk('flutter');
    final env = {'PATH': '$root${sep}bin'};
    expect((await detect(env)).single.id, (await detect(env)).single.id);
  });

  test('skips SDKs already registered', () async {
    final root = fakeSdk('flutter');
    final registered = FlutterInstallation(
      id: 'mine',
      name: 'Mine',
      flutterBin: '$root${sep}bin$sep$exe',
    );
    final found = await detect(
      {'PATH': '$root${sep}bin'},
      exclude: [registered],
    );
    expect(found, isEmpty);
  });

  test('skips a shim that is not inside an SDK', () async {
    final shims = '${temp.path}${sep}shims';
    Directory(shims).createSync();
    File('$shims$sep$exe').writeAsStringSync('');
    expect(await detect({'PATH': shims}), isEmpty);
  });

  test('uses the login shell when PATH has no Flutter', () async {
    final root = fakeSdk('development_flutter');
    final found = await detect({
      'PATH': '/usr/bin',
    }, fromShell: '$root${sep}bin$sep$exe');
    expect(found.single.sdkRoot, root);
    expect(found.single.name, 'Flutter (development_flutter)');
  }, skip: Platform.isWindows ? 'No login shell lookup on Windows.' : null);

  test('resolves a package manager link to the real SDK', () async {
    final root = fakeSdk('Caskroom_flutter');
    final links = '${temp.path}${sep}bin_links';
    Directory(links).createSync();
    Link('$links$sep$exe').createSync('$root${sep}bin$sep$exe');
    final found = await detect({'PATH': links});
    expect(found.single.sdkRoot, root);
  }, skip: Platform.isWindows ? 'Links need elevation on Windows.' : null);
}
