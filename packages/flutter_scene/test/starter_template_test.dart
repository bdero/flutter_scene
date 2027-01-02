@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/fmat/starter_template.dart';
import 'package:yaml/yaml.dart';

void main() {
  late Directory temp;
  late Directory project;
  late Uri templates;

  // The suite's working directory is this package or the engine package
  // beside it, and the starters package is beside both.
  final bundled = Directory('../flutter_scene_starters/templates').absolute.uri;

  void write(Uri root, String path, String contents) =>
      File.fromUri(root.resolve(path))
        ..createSync(recursive: true)
        ..writeAsStringSync(contents);

  setUp(() {
    temp = Directory.systemTemp.createTempSync('flutter_scene_tpl');
    project = Directory.fromUri(temp.uri.resolve('app/'))..createSync();
    templates = temp.uri.resolve('templates/');
    write(templates, 'orbit/lib/main.dart', "import 'game.dart';\n");
    write(templates, 'orbit/lib/game.dart', 'class Game {}\n');
    write(templates, 'maze/lib/main.dart', 'void main() {}\n');
    write(templates, 'notes/readme.txt', 'not a template\n');
    write(templates, 'AGENTS.md', '## flutter_scene\n\nRun it.\n');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  File at(String path) => File.fromUri(project.uri.resolve(path));

  Future<StarterTemplateResult> install(String name, {bool force = false}) =>
      installStarterTemplate(
        name,
        projectRoot: project,
        templatesRoot: templates,
        force: force,
      );

  test('lists the directories that hold an entry point', () async {
    expect(await starterTemplateNames(templatesRoot: templates), [
      'maze',
      'orbit',
    ]);
    expect(
      await starterTemplateNames(templatesRoot: temp.uri.resolve('none/')),
      isEmpty,
    );
  });

  test('every bundled template installs into a new project', () async {
    final names = await starterTemplateNames(templatesRoot: bundled);
    expect(names, isNotEmpty);
    for (final name in names) {
      final target = Directory.fromUri(temp.uri.resolve('new_$name/'))
        ..createSync();
      final result = await installStarterTemplate(
        name,
        projectRoot: target,
        templatesRoot: bundled,
      );
      expect(result.status, StarterTemplateStatus.installed, reason: name);
      expect(
        File.fromUri(target.uri.resolve('lib/main.dart')).existsSync(),
        isTrue,
        reason: name,
      );
      expect(
        File.fromUri(target.uri.resolve('AGENTS.md')).readAsStringSync(),
        contains('dart run flutter_scene:dev'),
      );
    }
  });

  group('without the starters package', () {
    Future<StarterTemplateResult> installFetched(StarterFetcher fetch) =>
        installStarterTemplate(
          'orbit',
          projectRoot: project,
          locate: () async => null,
          fetch: fetch,
        );

    test('it installs from a fetched copy and deletes the copy', () async {
      late Directory scratch;
      final result = await installFetched((into) async {
        scratch = into;
        final unpacked = into.uri.resolve('flutter_scene_starters-1.2.3/');
        write(unpacked, 'templates/orbit/lib/main.dart', 'void main() {}\n');
        return (templates: unpacked.resolve('templates/'), error: null);
      });

      expect(result.status, StarterTemplateStatus.installed);
      expect(at('lib/main.dart').readAsStringSync(), 'void main() {}\n');
      expect(scratch.existsSync(), isFalse);
    });

    test('a failed fetch writes nothing and says why', () async {
      late Directory scratch;
      final result = await installFetched((into) async {
        scratch = into;
        return (templates: null, error: 'No network.');
      });

      expect(result.status, StarterTemplateStatus.sourceMissing);
      expect(result.message, 'No network.');
      expect(at('lib/main.dart').existsSync(), isFalse);
      expect(scratch.existsSync(), isFalse);
    });
  });

  test('starters share the engine\'s minor and are never newer', () {
    expect(starterVersionsFor('0.26.0'), '>=0.26.0 <=0.26.0');
    expect(starterVersionsFor('0.26.3'), '>=0.26.0 <=0.26.3');
    expect(starterVersionsFor('1.4.2+1'), '>=1.4.0 <=1.4.2+1');
    expect(starterVersionsFor('0.27.0-dev.2'), '>=0.27.0-0 <=0.27.0-dev.2');
  });

  test('writes every file and an AGENTS.md section', () async {
    final result = await install('orbit');

    expect(result.status, StarterTemplateStatus.installed);
    expect(result.message, contains('lib/game.dart, lib/main.dart'));
    expect(at('lib/main.dart').readAsStringSync(), "import 'game.dart';\n");
    expect(at('lib/game.dart').readAsStringSync(), 'class Game {}\n');
    final text = at('AGENTS.md').readAsStringSync();
    expect(text, startsWith('<!-- flutter_scene:start -->\n## flutter_scene'));
    expect(text, endsWith('<!-- flutter_scene:end -->\n'));
  });

  test('replaces the stock app and a previous install', () async {
    write(
      project.uri,
      'lib/main.dart',
      "void main() => MyHomePage(title: 'Flutter Demo Home Page');\n",
    );
    expect((await install('orbit')).status, StarterTemplateStatus.installed);
    expect((await install('orbit')).status, StarterTemplateStatus.installed);
    expect(at('lib/main.dart').readAsStringSync(), "import 'game.dart';\n");
  });

  test('writes nothing when a file has been edited, unless forced', () async {
    write(project.uri, 'lib/game.dart', 'class Mine {}\n');

    final refused = await install('orbit');
    expect(refused.status, StarterTemplateStatus.wouldOverwrite);
    expect(refused.message, contains('lib/game.dart'));
    expect(at('lib/main.dart').existsSync(), isFalse);
    expect(at('lib/game.dart').readAsStringSync(), 'class Mine {}\n');
    expect(at('AGENTS.md').existsSync(), isFalse);

    final forced = await install('orbit', force: true);
    expect(forced.status, StarterTemplateStatus.installed);
    expect(at('lib/game.dart').readAsStringSync(), 'class Game {}\n');
  });

  test('an edited entry point is not mistaken for the stock app', () async {
    write(project.uri, 'lib/main.dart', 'void main() {}\n');
    expect(
      (await install('orbit')).status,
      StarterTemplateStatus.wouldOverwrite,
    );
  });

  test('keeps the rest of AGENTS.md and does not repeat its section', () async {
    write(project.uri, 'AGENTS.md', '# Mine\n\nKeep this.\n');
    await install('maze');
    await install('maze');

    final text = at('AGENTS.md').readAsStringSync();
    expect(
      text,
      startsWith('# Mine\n\nKeep this.\n\n<!-- flutter_scene:start'),
    );
    expect('<!-- flutter_scene:start -->'.allMatches(text), hasLength(1));

    at('AGENTS.md').writeAsStringSync('$text\nAfter.\n');
    await install('maze');
    expect(
      at('AGENTS.md').readAsStringSync(),
      endsWith('<!-- flutter_scene:end -->\n\nAfter.\n'),
    );
  });

  test('adds the packages a template needs, once', () async {
    write(
      templates,
      'orbit/template.yaml',
      'dependencies:\n  shared_preferences: ^2.3.0\n  vector_math: ^2.1.4\n',
    );
    write(
      project.uri,
      'pubspec.yaml',
      'name: app\n\ndependencies:\n  flutter:\n    sdk: flutter\n'
          '  vector_math: ^2.2.0\n\nflutter:\n  uses-material-design: true\n',
    );

    final result = await install('orbit');
    expect(result.status, StarterTemplateStatus.installed);
    expect(
      result.message,
      contains('Added shared_preferences to pubspec.yaml'),
    );
    expect(at('template.yaml').existsSync(), isFalse);
    final pubspec = at('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('shared_preferences: ^2.3.0'));
    expect(pubspec, contains('vector_math: ^2.2.0'));
    expect(pubspec, contains('uses-material-design: true'));

    final again = await install('orbit');
    expect(again.message, isNot(contains('Added')));
    expect(at('pubspec.yaml').readAsStringSync(), pubspec);
  });

  test('copies a font and lists its assets and families, once', () async {
    final font = [0, 1, 0, 0, 0xff, 0xfe, 0x80];
    File.fromUri(templates.resolve('orbit/assets/fonts/Orbit.ttf'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(font);
    write(
      templates,
      'orbit/template.yaml',
      'assets:\n  - assets/fonts/\n'
          'fonts:\n  - family: Orbit\n    fonts:\n'
          '      - asset: assets/fonts/Orbit.ttf\n',
    );
    write(
      project.uri,
      'pubspec.yaml',
      'name: app\n\nflutter:\n  uses-material-design: true\n'
          '  assets:\n    - assets/levels/\n',
    );

    final result = await install('orbit');
    expect(result.status, StarterTemplateStatus.installed);
    expect(at('assets/fonts/Orbit.ttf').readAsBytesSync(), font);
    final pubspec = at('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- assets/levels/'));
    expect(pubspec, contains('- assets/fonts/'));
    expect(pubspec, contains('family: Orbit'));
    expect(pubspec, contains('asset: assets/fonts/Orbit.ttf'));

    final again = await install('orbit');
    expect(again.status, StarterTemplateStatus.installed);
    expect(at('pubspec.yaml').readAsStringSync(), pubspec);
  });

  test('adds to an asset list whose last entry has platforms', () async {
    write(
      templates,
      'orbit/template.yaml',
      'assets:\n  - assets/fonts/\n'
          'fonts:\n  - family: Orbit\n    fonts:\n'
          '      - asset: assets/fonts/Orbit.ttf\n'
          '  - family: Orbit Two\n    fonts:\n'
          '      - asset: assets/fonts/OrbitTwo.ttf\n'
          '        weight: 600\n',
    );
    write(
      project.uri,
      'pubspec.yaml',
      'name: app\n\nflutter:\n\n  # A comment.\n  assets:\n'
          '    - generated/\n'
          '    - path: generated/web/\n      platforms:\n        - web\n'
          '  uses-material-design: true\n\n'
          'dependency_overrides:\n  meta: any\n',
    );
    final result = await install('orbit');
    expect(result.status, StarterTemplateStatus.installed);
    final pubspec = loadYaml(at('pubspec.yaml').readAsStringSync()) as Map;
    final flutter = pubspec['flutter'] as Map;
    expect(flutter['assets'], [
      'assets/fonts/',
      'generated/',
      {
        'path': 'generated/web/',
        'platforms': ['web'],
      },
    ]);
    expect(
      [for (final font in flutter['fonts'] as List) font['family']],
      ['Orbit', 'Orbit Two'],
    );
    expect(flutter['uses-material-design'], isTrue);
    expect(pubspec['dependency_overrides'], {'meta': 'any'});
  });

  test('loads the scripts a template needs in the web page, once', () async {
    const script = 'assets/packages/orbit/web/orbit.js';
    const tag = '  <script src="$script" defer></script>\n';
    write(templates, 'orbit/template.yaml', 'web_scripts:\n  - $script\n');

    final noPage = await install('orbit');
    expect(noPage.status, StarterTemplateStatus.installed);
    expect(noPage.message, contains('To play it on the web, load $script'));
    expect(at('web/index.html').existsSync(), isFalse);

    const top = '<html>\n<head>\n  <title>app</title>\n';
    const rest = '</head>\n<body></body>\n</html>\n';
    write(project.uri, 'web/index.html', '$top$rest');
    final result = await install('orbit');
    expect(result.message, contains('Added $script to web/index.html'));
    expect(result.message, isNot(contains('To play it on the web')));
    expect(at('web/index.html').readAsStringSync(), '$top$tag$rest');

    final again = await install('orbit');
    expect(again.message, isNot(contains(script)));
    expect(at('web/index.html').readAsStringSync(), '$top$tag$rest');
  });

  test('names a folder of assets once', () async {
    write(templates, 'orbit/assets/sounds/a.txt', 'a');
    write(templates, 'orbit/assets/sounds/b.txt', 'b');
    final result = await install('orbit');
    expect(result.message, contains('(assets/sounds/, lib/game.dart'));
  });

  test('a project with no assets yet gains the list', () async {
    write(templates, 'orbit/template.yaml', 'assets:\n  - assets/fonts/\n');
    write(project.uri, 'pubspec.yaml', 'name: app\n');
    await install('orbit');
    expect(at('pubspec.yaml').readAsStringSync(), contains('- assets/fonts/'));
  });

  test('a different font already in place is not replaced', () async {
    File.fromUri(templates.resolve('orbit/assets/fonts/Orbit.ttf'))
      ..createSync(recursive: true)
      ..writeAsBytesSync([0, 1, 0, 0, 0xff]);
    File.fromUri(project.uri.resolve('assets/fonts/Orbit.ttf'))
      ..createSync(recursive: true)
      ..writeAsBytesSync([0, 1, 0, 0, 0xfe]);
    final result = await install('orbit');
    expect(result.status, StarterTemplateStatus.wouldOverwrite);
    expect(result.message, contains('assets/fonts/Orbit.ttf'));
  });

  test('names the templates for an unknown one', () async {
    final result = await install('nope');
    expect(result.status, StarterTemplateStatus.unknownTemplate);
    expect(result.message, contains('maze, orbit'));
    expect(at('lib/main.dart').existsSync(), isFalse);
  });

  test('reports missing templates', () async {
    final result = await installStarterTemplate(
      'orbit',
      projectRoot: project,
      templatesRoot: temp.uri.resolve('none/'),
    );
    expect(result.status, StarterTemplateStatus.sourceMissing);
  });
}
