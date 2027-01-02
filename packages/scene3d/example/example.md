# Moving to scene_3d

This package exports `scene_3d`, so a page that imports the old name still builds.

```dart
import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';
```

To move, depend on `scene_3d` and change the imports. Nothing else changes.

```dart
import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
```

The [`scene_3d` example](https://pub.dev/packages/scene_3d/example) is a complete page.
