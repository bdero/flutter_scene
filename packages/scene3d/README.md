# scene3d

This package is now [`scene_3d`](https://pub.dev/packages/scene_3d). It exports `scene_3d`, so code that imports `package:scene3d/` keeps working through 0.25.

To move, depend on `scene_3d: ^0.25.4`, replace `package:scene3d/` with `package:scene_3d/` in imports, and run `dart run scene_3d:build` in place of `dart run scene3d:build`. The API is the same.
