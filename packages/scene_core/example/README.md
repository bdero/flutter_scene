# scene_core example

Installing a web page as the engine's host, with no Flutter. `package:scene_3d` builds a scene on top of it.

```dart
import 'package:scene_core/browser.dart';

void main() {
  // The engine then fetches its assets by URL and draws with WebGL2.
  installBrowserHost();
}
```

A complete page is in [`examples/web_standalone`](https://github.com/bdero/flutter_scene/tree/master/examples/web_standalone).
