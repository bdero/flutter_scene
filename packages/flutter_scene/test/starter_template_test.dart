@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene3d/src/fmat/starter_template.dart';

void main() {
  late Directory temp;
  // The suite's working directory is this package or the engine package
  // beside it.
  final templates = [
    Directory('templates'),
    Directory('../flutter_scene/templates'),
  ].firstWhere((directory) => directory.existsSync()).absolute.uri;

  setUp(() => temp = Directory.systemTemp.createTempSync('flutter_scene_tpl'));
  tearDown(() => temp.deleteSync(recursive: true));

  File entry() => File.fromUri(temp.uri.resolve('lib/main.dart'));
  File agents() => File.fromUri(temp.uri.resolve('AGENTS.md'));
  String bundled(String path) =>
      File.fromUri(templates.resolve(path)).readAsStringSync();

  Future<StarterTemplateResult> install({bool force = false}) =>
      installStarterTemplate(
        'game',
        projectRoot: temp,
        templatesRoot: templates,
        force: force,
      );

  test('every listed template ships an entry point', () {
    for (final name in starterTemplateNames) {
      expect(
        File.fromUri(templates.resolve('$name/lib/main.dart')).existsSync(),
        isTrue,
        reason: name,
      );
    }
  });

  test('writes the entry point and an AGENTS.md section', () async {
    final result = await install();

    expect(result.status, StarterTemplateStatus.installed);
    expect(entry().readAsStringSync(), bundled('game/lib/main.dart'));
    final text = agents().readAsStringSync();
    expect(text, startsWith('<!-- flutter_scene:start -->\n## flutter_scene'));
    expect(text, endsWith('<!-- flutter_scene:end -->\n'));
    expect(text, contains('dart run flutter_scene:dev snapshot'));
  });

  test('replaces the stock app and a previous install', () async {
    entry()
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "void main() => MyHomePage(title: 'Flutter Demo Home Page');\n",
      );
    expect((await install()).status, StarterTemplateStatus.installed);
    expect((await install()).status, StarterTemplateStatus.installed);
    expect(entry().readAsStringSync(), bundled('game/lib/main.dart'));
  });

  test('leaves an edited entry point alone unless forced', () async {
    entry()
      ..createSync(recursive: true)
      ..writeAsStringSync('void main() {}\n');

    final refused = await install();
    expect(refused.status, StarterTemplateStatus.wouldOverwrite);
    expect(entry().readAsStringSync(), 'void main() {}\n');
    expect(agents().existsSync(), isFalse);

    expect(
      (await install(force: true)).status,
      StarterTemplateStatus.installed,
    );
    expect(entry().readAsStringSync(), bundled('game/lib/main.dart'));
  });

  test('keeps the rest of AGENTS.md and does not repeat its section', () async {
    agents().writeAsStringSync('# Mine\n\nKeep this.\n');
    await install();
    await install();

    final text = agents().readAsStringSync();
    expect(
      text,
      startsWith('# Mine\n\nKeep this.\n\n<!-- flutter_scene:start'),
    );
    expect('<!-- flutter_scene:start -->'.allMatches(text), hasLength(1));

    agents().writeAsStringSync('$text\nAfter.\n');
    await install();
    expect(
      agents().readAsStringSync(),
      endsWith('<!-- flutter_scene:end -->\n\nAfter.\n'),
    );
  });

  test('names the templates for an unknown one', () async {
    final result = await installStarterTemplate(
      'nope',
      projectRoot: temp,
      templatesRoot: templates,
    );
    expect(result.status, StarterTemplateStatus.unknownTemplate);
    expect(result.message, contains('game'));
    expect(entry().existsSync(), isFalse);
  });

  test('reports missing templates', () async {
    final result = await installStarterTemplate(
      'game',
      projectRoot: temp,
      templatesRoot: temp.uri.resolve('none/'),
    );
    expect(result.status, StarterTemplateStatus.sourceMissing);
  });
}
