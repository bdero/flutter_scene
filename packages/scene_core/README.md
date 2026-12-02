# scene_core

The Flutter-free base of the Scene engine. It holds the GPU interface with its WebGL2 and WebGPU backends, the host seam an embedder implements, and the value types the engine's API is written in.

Most apps depend on [`flutter_scene`](https://pub.dev/packages/flutter_scene), which exports all of it. This package is for running the engine with no Flutter. On the web, `package:scene_core/browser.dart` installs a page as the host, and `package:scene_core/host.dart` is the seam for any other embedder.
