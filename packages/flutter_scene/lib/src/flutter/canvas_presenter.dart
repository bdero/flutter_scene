import 'dart:ui' as ui;

import 'package:flutter_scene/src/base/geometry.dart';
import 'package:flutter_scene/src/camera.dart';
import 'package:flutter_scene/src/flutter/flutter_host.dart';
import 'package:flutter_scene/src/flutter/geometry_conversions.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/render/view_presenter.dart';
import 'package:flutter_scene/src/render_view.dart';
import 'package:flutter_scene/src/scene.dart';

// Images each screen view of a scene handed to a canvas, oldest first.
final Expando<List<List<ui.Image>>> _presentedImages = Expando(
  'scenePresentedImages',
);

// Images kept per view before the oldest is disposed. Rasterization trails
// painting (a web frame may still be queued when the next one paints), so
// the newest few may still be drawn; anything older belongs to a picture
// that has been replaced. Disposing frees a web image's bitmap without
// waiting for the collector.
const int _keptPresentedImages = 3;

/// Draws a scene's views onto a Flutter canvas.
final class CanvasViewPresenter implements ViewPresenter {
  /// A presenter that draws [scene]'s views on [canvas].
  CanvasViewPresenter(this.scene, this.canvas);

  final Scene scene;
  final ui.Canvas canvas;

  @override
  Rect2D get bounds => canvas.getLocalClipBounds().toRect2D();

  @override
  void present(
    gpu.Texture texture,
    int viewIndex,
    Rect2D source,
    Rect2D destination,
    SamplingQuality quality,
  ) {
    canvas.drawImageRect(
      _imageOf(texture, viewIndex),
      source.toRect(),
      destination.toRect(),
      ui.Paint()..filterQuality = quality.toFilterQuality(),
    );
  }

  // [texture] as an image for view [viewIndex], disposing that view's images
  // older than [_keptPresentedImages].
  ui.Image _imageOf(gpu.Texture texture, int viewIndex) {
    final image = gpu.gpuHost.textureToImage(texture) as ui.Image;
    final views = _presentedImages[scene] ??= [];
    while (views.length <= viewIndex) {
      views.add([]);
    }
    final images = views[viewIndex]..add(image);
    while (images.length > _keptPresentedImages) {
      images.removeAt(0).dispose();
    }
    return image;
  }
}

/// Drawing a scene on a Flutter canvas.
/// {@category Rendering}
extension SceneCanvasRendering on Scene {
  /// Renders [camera]'s view of this scene onto [canvas].
  ///
  /// The [Camera] provides the perspective from which the scene is viewed,
  /// and the [ui.Canvas] is the drawing surface onto which this [Scene] is
  /// rendered.
  ///
  /// Optionally, a [ui.Rect] [viewport] limits the rendering area on the
  /// canvas. If none is specified, the entire canvas is rendered.
  ///
  /// [pixelRatio] is the multiplier from logical to physical pixels used
  /// when allocating the offscreen render target. Defaults to the
  /// implicit view's `devicePixelRatio` (or `1.0` if no view is attached),
  /// so the scene is rasterized at the same density Flutter is
  /// compositing the surrounding UI at. Pass a smaller value to trade
  /// fidelity for performance, or a larger one for supersampling.
  ///
  /// This is the single-view convenience over [renderViews].
  void render(
    Camera camera,
    ui.Canvas canvas, {
    ui.Rect? viewport,
    double? pixelRatio,
  }) {
    FlutterScene.ensureInitialized();
    presentView(
      camera,
      CanvasViewPresenter(this, canvas),
      viewport: viewport?.toRect2D(),
      pixelRatio: pixelRatio,
    );
  }

  /// Renders a list of [views] of this scene onto [canvas].
  ///
  /// Each [RenderView] binds a camera to a normalized sub-rectangle of
  /// [region] (its [RenderView.viewport]), a [RenderView.layerMask], and a
  /// compositing [RenderView.order]; views are drawn lowest-order first.
  /// This is how split-screen and picture-in-picture are rendered. [render]
  /// is the single-view convenience over this.
  ///
  /// Each view renders into its own offscreen target (its own swapchain
  /// texture and transient texture pool), so simultaneous views never share
  /// a render target within a frame.
  ///
  /// [region] is the canvas rectangle the views subdivide; it defaults to
  /// the canvas clip bounds. [pixelRatio] is the logical-to-physical
  /// multiplier for the offscreen render targets (defaults to the view's
  /// device pixel ratio).
  ///
  /// The scene is advanced once per call (a single per-frame tick), then
  /// every view is rendered from that shared scene state.
  void renderViews(
    List<RenderView> views,
    ui.Canvas canvas, {
    ui.Rect? region,
    double? pixelRatio,
  }) {
    FlutterScene.ensureInitialized();
    presentViews(
      views,
      CanvasViewPresenter(this, canvas),
      region: region?.toRect2D(),
      pixelRatio: pixelRatio,
    );
  }

  /// Renders [groups] of views onto [canvas], each group sharing the work
  /// that does not depend on which of its views looks (see
  /// [RenderViewGroup]).
  ///
  /// Otherwise [renderViews], which is this with one group per view.
  void renderViewGroups(
    List<RenderViewGroup> groups,
    ui.Canvas canvas, {
    ui.Rect? region,
    double? pixelRatio,
  }) {
    FlutterScene.ensureInitialized();
    presentViewGroups(
      groups,
      CanvasViewPresenter(this, canvas),
      region: region?.toRect2D(),
      pixelRatio: pixelRatio,
    );
  }
}
