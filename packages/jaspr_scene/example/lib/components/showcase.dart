import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/jaspr_scene.dart';

// The scene needs the engine, which only runs in the browser.
@Import.onWeb('../scenes/showcase_scene.dart', show: [#ShowcaseScene])
import 'showcase.imports.dart';

import '../finishes.dart';

/// A 3D view with HTML controls. `@client` makes Jaspr hydrate it in the
/// browser, where the view draws. The server writes the canvas, the
/// loading text and the buttons.
@client
class Showcase extends StatefulComponent {
  const Showcase({super.key});

  @override
  State<Showcase> createState() => _ShowcaseState();
}

class _ShowcaseState extends State<Showcase> {
  // The picked sphere, shared by the scene and the buttons under it.
  int? _picked;

  void _pick(int? index) => setState(() => _picked = index);

  @override
  Component build(BuildContext context) {
    return .fragment([
      SceneView(
        classes: 'scene',
        label: 'Five spheres and a spinning cube on a floor',
        loadingBuilder: (_, _) =>
            const span(classes: 'loading', [.text('Loading the scene')]),
        // A click on a sphere picks it, and one on anything else clears it.
        onClick: (event) {
          final name = event.node?.name ?? '';
          _pick(
            name.startsWith('sphere') ? int.parse(name.substring(6)) : null,
          );
        },
        builder: (context) => [ShowcaseScene(picked: _picked)],
      ),
      div(classes: 'finishes', [
        for (final (index, finish) in kFinishes.indexed)
          button(
            classes: index == _picked ? 'picked' : null,
            onClick: () => _pick(index == _picked ? null : index),
            [.text(finish)],
          ),
      ]),
    ]);
  }
}
