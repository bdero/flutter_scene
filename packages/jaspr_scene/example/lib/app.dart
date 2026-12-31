import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';

import 'components/showcase.dart';

/// The page. Only [Showcase] ships code to the browser.
class App extends StatelessComponent {
  const App({super.key});

  @override
  Component build(BuildContext context) {
    return main_([
      h1([.text('Scene in Jaspr')]),
      p([
        .text(
          'Drag to orbit, scroll to zoom, and click a sphere to pick it. '
          'The page around the canvas is plain HTML.',
        ),
      ]),
      const Showcase(),
    ]);
  }
}
