import 'dart:async';

import 'package:jaspr/jaspr.dart';
import 'package:universal_web/web.dart' as web;

import 'scene_view_content.dart';

/// The pre-rendering stand-in for the browser runtime. Nothing draws off the
/// web, so every member does nothing.
final class SceneViewRuntime {
  SceneViewRuntime(GlobalNodeKey<web.HTMLCanvasElement> canvasKey);

  double? pixelRatio;

  Future<void> start({
    required FutureOr<SceneViewContent> Function() create,
    Uri? assetBase,
  }) async {}

  void dispose() {}
}
