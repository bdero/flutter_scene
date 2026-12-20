import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';

import 'components/spinning_scene.dart';

/// The page. Only [SpinningScene] ships code to the browser.
class App extends StatelessComponent {
  const App({super.key});

  @override
  Component build(BuildContext context) {
    return main_([
      h1([.text('Scene in Jaspr')]),
      p([.text('Drag to orbit. The page around the canvas is plain HTML.')]),
      const SpinningScene(),
    ]);
  }
}
