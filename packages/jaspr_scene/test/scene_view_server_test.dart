@TestOn('vm')
library;

import 'dart:convert';

import 'package:jaspr/dom.dart';
import 'package:jaspr/server.dart';
import 'package:jaspr_scene/jaspr_scene.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(Jaspr.initializeApp);

  test('the server writes the canvas and the loading state only', () async {
    var built = false;
    final response = await renderComponent(
      SceneView(
        id: 'view',
        classes: 'hero',
        label: 'A spinning cube',
        loadingBuilder: (_, _) => const span([.text('Loading')]),
        builder: (context) {
          built = true;
          throw StateError('the builder ran on the server');
        },
      ),
      standalone: true,
    );
    final html = utf8.decode(response.body);
    expect(html, contains('id="view"'));
    expect(html, contains('class="hero"'));
    expect(html, contains('<canvas'));
    expect(html, contains('aria-label="A spinning cube"'));
    expect(html, contains('Loading'));
    expect(built, isFalse);
  });
}
