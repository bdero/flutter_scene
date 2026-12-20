@TestOn('vm')
library;

import 'dart:convert';

import 'package:jaspr/server.dart';
import 'package:jaspr_scene/jaspr_scene.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(Jaspr.initializeApp);

  test('pre-rendering writes the canvas and never builds the scene', () async {
    var created = false;
    final response = await renderComponent(
      SceneView(
        id: 'view',
        classes: 'hero',
        attributes: const {'aria-label': 'A spinning cube'},
        create: () {
          created = true;
          throw StateError('create ran while pre-rendering');
        },
      ),
      standalone: true,
    );
    final html = utf8.decode(response.body);
    expect(html, contains('<canvas'));
    expect(html, contains('id="view"'));
    expect(html, contains('class="hero"'));
    expect(html, contains('aria-label="A spinning cube"'));
    expect(created, isFalse);
  });
}
