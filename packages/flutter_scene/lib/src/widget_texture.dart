import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// When a [WidgetTexture] (or a `WidgetComponent`) re-captures its child.
/// {@category Widgets}
sealed class WidgetUpdatePolicy {
  const WidgetUpdatePolicy._();

  /// Capture every frame while attached (the default). Captures are
  /// throttled to one in flight, and the recording itself reuses the
  /// child's retained layers, so the steady-state cost is rasterizing
  /// the content that is actually changing.
  ///
  /// Per-frame capture is the only trigger that observes every change:
  /// repaints inside the child's own repaint boundaries (scrollable items,
  /// progress indicators) update their layers in place without notifying
  /// ancestors, so a repaint-driven trigger misses them.
  static const WidgetUpdatePolicy everyFrame = _EveryFrameUpdatePolicy();

  /// Capture at most once per [duration].
  const factory WidgetUpdatePolicy.interval(Duration duration) =
      _IntervalUpdatePolicy;

  /// Capture only when [WidgetTextureController.requestCapture] is called.
  static const WidgetUpdatePolicy manual = _ManualUpdatePolicy();

  /// The capture interval when this is an [WidgetUpdatePolicy.interval]
  /// policy, or null for the other policies.
  Duration? get interval => switch (this) {
    _IntervalUpdatePolicy(:final duration) => duration,
    _ => null,
  };
}

class _EveryFrameUpdatePolicy extends WidgetUpdatePolicy {
  const _EveryFrameUpdatePolicy() : super._();
}

class _IntervalUpdatePolicy extends WidgetUpdatePolicy {
  const _IntervalUpdatePolicy(this.duration) : super._();
  final Duration duration;
}

class _ManualUpdatePolicy extends WidgetUpdatePolicy {
  const _ManualUpdatePolicy() : super._();
}

/// Owns the [gpu.Texture] a [WidgetTexture] streams its child into.
///
/// Bind [texture] to any material texture slot (for example
/// `PhysicallyBasedMaterial.baseColorTexture`). It is null until the first
/// capture completes; listen for changes to pick it up, and expect the
/// texture object itself to be replaced across captures.
///
/// A capture rasterizes the child and wraps the resulting image's backing
/// GPU texture directly (`gpu.Texture.fromImage`), so no pixel data crosses
/// the CPU. On backends where the image cannot be wrapped (the web backend,
/// software rendering) it falls back to reading the bytes back and uploading
/// them. Captures are throttled to one in flight either way.
/// {@category Widgets}
class WidgetTextureController extends ChangeNotifier {
  gpu.Texture? _texture;
  Duration _lastCaptureDuration = Duration.zero;
  int _captureCount = 0;
  _RenderWidgetTexture? _host;

  /// The most recent capture, or null before the first one completes.
  gpu.Texture? get texture => _texture;

  /// Wall-clock duration of the last capture (rasterize and wrap, plus the
  /// readback and upload on the fallback path), for diagnostics.
  Duration get lastCaptureDuration => _lastCaptureDuration;

  /// Total completed captures, for diagnostics.
  int get captureCount => _captureCount;

  /// Publishes a capture wrapped directly from the rasterized image's
  /// backing texture (the zero-copy path).
  void _publishWrapped(gpu.Texture texture, Duration elapsed) {
    _texture = texture;
    _lastCaptureDuration = elapsed;
    _captureCount++;
    notifyListeners();
  }

  /// Publishes a capture from read-back bytes (the fallback path). The
  /// backing texture is reused and overwritten in place while the capture
  /// size is stable.
  void _publishBytes(ByteData bytes, int width, int height, Duration elapsed) {
    var texture = _texture;
    if (texture == null ||
        texture.width != width ||
        texture.height != height ||
        texture.storageMode != gpu.StorageMode.hostVisible) {
      texture = gpu.gpuContext.createTexture(
        gpu.StorageMode.hostVisible,
        width,
        height,
        format: gpu.PixelFormat.r8g8b8a8UNormInt,
        enableRenderTargetUsage: false,
        enableShaderWriteUsage: false,
      )..restoreContents = requestCapture;
      _texture = texture;
    }
    texture.overwrite(bytes);
    _lastCaptureDuration = elapsed;
    _captureCount++;
    notifyListeners();
  }

  // ----- input forwarding -----
  //
  // The hosted subtree never appears on screen, so the framework's pointer
  // pipeline can't reach it. These methods synthesize pointer events at a
  // texture-space [uv] coordinate ((0,0) top-left to (1,1) bottom-right,
  // matching the sampled texture) and dispatch them through the gesture
  // system, so taps and drags raycast against scene geometry can drive the
  // widgets. Gesture recognizers (buttons, drags, scrollables) work
  // normally.
  //
  // Events are dispatched in the framework's global space (the hosted
  // child's `getTransformTo(null)` applied to the texture-space position),
  // with that transform composed into the hit path. Both sides of a
  // recognizer's coordinate math then agree with the render tree: handlers
  // that convert `details.globalPosition` back through render objects
  // (Slider's `globalToLocal`, text selection) and handlers that use
  // `details.localPosition`. Dispatching bare texture-space positions
  // instead breaks the globalPosition path whenever the host is not at the
  // window origin.
  // TODO(widget-textures): hover (MouseRegion enter/exit) needs MouseTracker
  // integration, which tracks annotations on the on-screen layer tree.

  /// Sends a pointer down at [uv]. Follow with [pointerMove] and [pointerUp]
  /// (or [pointerCancel]) to complete the interaction.
  ///
  /// [pointer] distinguishes concurrent pointers (multi-touch, several
  /// `ScenePointer`s): each carries independent capture and gesture state.
  void pointerDown(Offset uv, {int pointer = 0}) =>
      _host?._pointerDown(uv, pointer);

  /// Moves an active pointer to [uv].
  void pointerMove(Offset uv, {int pointer = 0}) =>
      _host?._pointerMove(uv, pointer);

  /// Releases an active pointer at [uv].
  void pointerUp(Offset uv, {int pointer = 0}) =>
      _host?._pointerUp(uv, pointer);

  /// Cancels an active pointer interaction, if any.
  void pointerCancel({int pointer = 0}) => _host?._pointerCancel(pointer);

  /// Sends a scroll at [uv] of [scrollDelta] logical pixels (positive y
  /// scrolls down), driving scrollables under that point.
  void pointerScroll(Offset uv, Offset scrollDelta) =>
      _host?._pointerScroll(uv, scrollDelta);

  /// Sends a complete tap (down then up) at [uv].
  void tapAt(Offset uv, {int pointer = 0}) {
    pointerDown(uv, pointer: pointer);
    pointerUp(uv, pointer: pointer);
  }

  /// Captures the child's latest recorded content now. The trigger for
  /// [WidgetUpdatePolicy.manual]; under other policies it forces an
  /// immediate capture (subject to one-in-flight throttling).
  void requestCapture() => _host?._captureNow();

  /// Whether the hosted subtree's semantics are currently hidden. The
  /// [WidgetTexture] wraps its child in an `ExcludeSemantics` driven by this,
  /// so an off-screen, culled, or occluded surface (or one with assistive
  /// technology inactive) contributes no semantics, while the child stays
  /// structurally present (toggling `ExcludeSemantics` is cheaper and more
  /// robust than adding and removing the subtree from the semantics walk).
  @internal
  final ValueNotifier<bool> semanticsHidden = ValueNotifier<bool>(true);

  /// Sets the hosted subtree's semantics placement for this frame: the
  /// transform mapping its logical coordinates onto the enclosing
  /// `SceneView`'s box, or null to hide the subtree's semantics (surface
  /// off-screen, culled, occluded, or assistive technology inactive).
  /// `SceneView` pushes this after each rendered frame. The host defers the
  /// [semanticsHidden] flip to a post-frame callback, since this is called
  /// during paint (where scheduling a build is not allowed).
  @internal
  void internalUpdateSemantics(Matrix4? transform) =>
      _host?._updateSemantics(transform);
}

/// Hosts a live widget subtree and streams its visual output into a
/// [WidgetTextureController]'s texture for sampling inside a scene.
///
/// The child stays fully live (state, tickers, and animations run normally)
/// but is never painted to the screen; this widget occupies zero layout space
/// in its host tree. The child is laid out at the fixed logical size
/// [width] x [height], and captures render at that size times [pixelRatio].
///
/// A capture is recorded whenever the child repaints, so a static subtree
/// costs nothing per frame. Captures are asynchronous and throttled to one in
/// flight; when the child repaints faster than captures complete, intermediate
/// frames are skipped and the texture always converges on the latest content.
///
/// Pointer input does not reach the child (the subtree never appears on
/// screen).
/// {@category Widgets}
// TODO(widget-textures): route pointer events from scene raycasts into the
// hosted subtree so textured widgets become interactive.
class WidgetTexture extends SingleChildRenderObjectWidget {
  /// Creates a widget-texture host capturing [child] at [width] x [height]
  /// logical pixels into [controller].
  const WidgetTexture({
    super.key,
    required this.controller,
    required this.width,
    required this.height,
    this.pixelRatio = 1.0,
    this.update = WidgetUpdatePolicy.everyFrame,
    required Widget super.child,
  });

  /// Receives the captured texture.
  final WidgetTextureController controller;

  /// The child's logical layout width.
  final double width;

  /// The child's logical layout height.
  final double height;

  /// Texels per logical pixel in the captured texture.
  final double pixelRatio;

  /// When the child is re-captured; see [WidgetUpdatePolicy].
  final WidgetUpdatePolicy update;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderWidgetTexture(
    controller: controller,
    captureSize: Size(width, height),
    pixelRatio: pixelRatio,
    update: update,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    // ignore: library_private_types_in_public_api
    _RenderWidgetTexture renderObject,
  ) {
    renderObject
      ..controller = controller
      ..captureSize = Size(width, height)
      ..pixelRatio = pixelRatio
      ..update = update;
  }
}

/// Grants access to [PaintingContext]'s protected constructor and recording
/// control, so the child can be painted into a detached layer.
class _CapturePaintingContext extends PaintingContext {
  _CapturePaintingContext(super.containerLayer, super.estimatedBounds);

  void stopRecording() => stopRecordingIfNeeded();
}

class _RenderWidgetTexture extends RenderProxyBox {
  _RenderWidgetTexture({
    required WidgetTextureController controller,
    required Size captureSize,
    required double pixelRatio,
    required WidgetUpdatePolicy update,
  }) : _controller = controller,
       _captureSize = captureSize,
       _pixelRatio = pixelRatio,
       _update = update;

  WidgetUpdatePolicy _update;
  set update(WidgetUpdatePolicy value) => _update = value;
  DateTime _lastCaptureStart = DateTime.fromMillisecondsSinceEpoch(0);

  WidgetTextureController _controller;
  set controller(WidgetTextureController value) {
    if (identical(value, _controller)) return;
    if (identical(_controller._host, this)) _controller._host = null;
    _controller = value;
    if (attached) _controller._host = this;
  }

  Size _captureSize;
  set captureSize(Size value) {
    if (value == _captureSize) return;
    _captureSize = value;
    markNeedsLayout();
  }

  double _pixelRatio;
  set pixelRatio(double value) {
    if (value == _pixelRatio) return;
    _pixelRatio = value;
    markNeedsPaint();
  }

  // The most recently recorded (not yet rasterized) capture layer. Replaced
  // by newer paints; the in-flight capture rasterizes whatever is latest.
  OffsetLayer? _pendingLayer;
  bool _captureInFlight = false;

  // ----- synthetic pointer dispatch -----

  // Base offset keeps synthetic pointer ids clear of platform pointers.
  static int _nextSyntheticPointer = 0x40000000;

  // Per caller-pointer-id interaction state: each concurrent pointer gets
  // its own synthetic Flutter pointer id, hit path (captured at down, the
  // standard pointer-capture semantics), and last position.
  final Map<int, _SyntheticPointer> _pointers = {};

  Offset _uvToLocal(Offset uv) => Offset(
    (uv.dx.clamp(0.0, 1.0)) * _captureSize.width,
    (uv.dy.clamp(0.0, 1.0)) * _captureSize.height,
  );

  /// Hit-tests [child] at texture-space [local] with the child's global
  /// transform composed into the path, and returns the path together with
  /// the position in the framework's global space. Returns null when the
  /// transform is degenerate (the host is not meaningfully on stage).
  (HitTestResult, Offset, Matrix4)? _globalHit(RenderBox child, Offset local) {
    if (!child.attached) return null;
    final childToGlobal = child.getTransformTo(null);
    if (Matrix4.tryInvert(childToGlobal) == null) return null;
    final global = MatrixUtils.transformPoint(childToGlobal, local);
    final result = BoxHitTestResult();
    result.addWithPaintTransform(
      transform: childToGlobal,
      position: global,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
    // The trailing binding entry routes the event into the pointer router
    // and closes the gesture arena, mirroring the live pointer pipeline.
    result.add(HitTestEntry(GestureBinding.instance));
    return (result, global, childToGlobal);
  }

  void _pointerDown(Offset uv, int id) {
    final child = this.child;
    if (child == null) return;
    if (_pointers.containsKey(id)) _pointerCancel(id);
    final hit = _globalHit(child, _uvToLocal(uv));
    if (hit == null) return;
    final (result, global, childToGlobal) = hit;
    final state = _SyntheticPointer(
      _nextSyntheticPointer++,
      result,
      global,
      childToGlobal,
    );
    _pointers[id] = state;
    GestureBinding.instance.dispatchEvent(
      PointerDownEvent(pointer: state.pointer, position: global),
      result,
    );
  }

  void _pointerMove(Offset uv, int id) {
    final state = _pointers[id];
    if (state == null) return;
    // The down-time transform maps the whole interaction, matching the
    // hit path captured at down (standard pointer-capture semantics).
    final global = MatrixUtils.transformPoint(
      state.childToGlobal,
      _uvToLocal(uv),
    );
    GestureBinding.instance.dispatchEvent(
      PointerMoveEvent(
        pointer: state.pointer,
        position: global,
        delta: global - state.lastGlobal,
      ),
      state.path,
    );
    state.lastGlobal = global;
  }

  void _pointerUp(Offset uv, int id) {
    final state = _pointers.remove(id);
    if (state == null) return;
    GestureBinding.instance.dispatchEvent(
      PointerUpEvent(
        pointer: state.pointer,
        position: MatrixUtils.transformPoint(
          state.childToGlobal,
          _uvToLocal(uv),
        ),
      ),
      state.path,
    );
  }

  void _pointerCancel(int id) {
    final state = _pointers.remove(id);
    if (state == null) return;
    GestureBinding.instance.dispatchEvent(
      PointerCancelEvent(pointer: state.pointer, position: state.lastGlobal),
      state.path,
    );
  }

  void _pointerScroll(Offset uv, Offset scrollDelta) {
    final child = this.child;
    if (child == null) return;
    final hit = _globalHit(child, _uvToLocal(uv));
    if (hit == null) return;
    final (result, global, _) = hit;
    // The binding entry's handleEvent resolves pointer signals, so
    // scrollables under the point receive the event.
    GestureBinding.instance.dispatchEvent(
      PointerScrollEvent(position: global, scrollDelta: scrollDelta),
      result,
    );
  }

  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.smallest;

  @override
  void performLayout() {
    // Size comes from performResize (sizedByParent); only the child needs
    // laying out, at the fixed capture size.
    child?.layout(BoxConstraints.tight(_captureSize));
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) => false;

  // ----- semantics -----
  //
  // The hosted subtree computes real semantics but never paints at its
  // layout position. While the surface is on screen and assistive
  // technology is active, `SceneView` pushes the transform mapping the
  // subtree's logical space onto the surface's projected quad; the
  // framework's semantics geometry composes transforms through
  // applyPaintTransform, so overriding it repositions every node in the
  // subtree at once. The child is always visited for semantics; hiding
  // (off-screen, culled, occluded) is done by the `ExcludeSemantics` the
  // host widget wraps the child in, which is robust to toggling in a way
  // that adding and removing the child from the semantics walk is not (a
  // rejoining subtree leaves dirty parent data). Semantics actions dispatch
  // straight to the widgets' own handlers, independent of the synthetic
  // pointer pipeline above.

  Matrix4? _semanticsTransform;
  bool _semanticsUpdateScheduled = false;

  void _updateSemantics(Matrix4? transform) {
    final current = _semanticsTransform;
    if (transform == null && current == null) return;
    if (transform != null &&
        current != null &&
        _matrixNearEquals(transform, current)) {
      return;
    }
    _semanticsTransform = transform;
    if (_semanticsUpdateScheduled) return;
    _semanticsUpdateScheduled = true;
    // Deferred to a post-frame callback: the new placement arrives during
    // the paint flush, where dirtying semantics and scheduling a build
    // (the ExcludeSemantics toggle) are both disallowed.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _semanticsUpdateScheduled = false;
      if (!attached) return;
      _controller.semanticsHidden.value = _semanticsTransform == null;
      markNeedsSemanticsUpdate();
    }, debugLabel: 'WidgetTexture.semanticsUpdate');
  }

  static bool _matrixNearEquals(Matrix4 a, Matrix4 b) {
    for (var i = 0; i < 16; i++) {
      if ((a.storage[i] - b.storage[i]).abs() > 1e-3) return false;
    }
    return true;
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    super.applyPaintTransform(child, transform);
    final t = _semanticsTransform;
    if (t != null) {
      transform.multiply(t);
    }
  }

  // Always visit the child; its semantics are gated by the host widget's
  // ExcludeSemantics, not by removing it from the walk.
  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    final child = this.child;
    if (child != null) {
      visitor(child);
    }
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;

    // Record the child into a detached layer (display-list recording only;
    // rasterization happens asynchronously in _pumpCapture).
    final layer = OffsetLayer();
    final captureContext = _CapturePaintingContext(
      layer,
      Offset.zero & _captureSize,
    );
    captureContext.paintChild(child, Offset.zero);
    captureContext.stopRecording();

    _pendingLayer?.dispose();
    _pendingLayer = layer;
    switch (_update) {
      case _EveryFrameUpdatePolicy():
        _pumpCapture();
      case _IntervalUpdatePolicy(:final duration):
        final wait = duration - DateTime.now().difference(_lastCaptureStart);
        if (wait <= Duration.zero) {
          _pumpCapture();
        } else {
          Future<void>.delayed(wait, () {
            if (attached && _pendingLayer != null) _pumpCapture();
          });
        }
      case _ManualUpdatePolicy():
        if (_manualCaptureRequested) {
          _manualCaptureRequested = false;
          _pumpCapture();
        }
    }
    // Nothing is painted into the live tree; the subtree only exists in the
    // captured texture.
    _scheduleFramePump();
  }

  bool _manualCaptureRequested = false;
  bool _framePumpScheduled = false;

  // Re-records the child each frame (per policy) by dirtying this boundary.
  // The child's repaint boundaries (scrollable items, progress indicators)
  // repaint in place without notifying ancestors, so paint-driven capture
  // alone misses their changes; the per-frame re-record observes them, and
  // recording reuses the child's retained layers so it stays cheap.
  void _scheduleFramePump() {
    if (_framePumpScheduled || !attached) return;
    final due = switch (_update) {
      _EveryFrameUpdatePolicy() => true,
      _IntervalUpdatePolicy() => true,
      _ManualUpdatePolicy() => false,
    };
    if (!due) return;
    _framePumpScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _framePumpScheduled = false;
      if (!attached) return;
      markNeedsPaint();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// Captures the child's current content (the manual-policy trigger; also
  /// forces a capture under other policies).
  void _captureNow() {
    _manualCaptureRequested = true;
    markNeedsPaint();
    if (_pendingLayer != null) {
      _manualCaptureRequested = false;
      _pumpCapture();
    }
  }

  // Whether captures can be wrapped rather than read back. Seeded from the
  // backend's capability and cleared by the first image that cannot be wrapped
  // anyway (a deferred image, or software rendering), so later captures skip
  // straight to the readback fallback.
  bool _wrapSupported = gpu.gpuHost.capabilities.imageToTexture;

  Future<void> _pumpCapture() async {
    if (_captureInFlight) return;
    _captureInFlight = true;
    try {
      while (_pendingLayer != null && attached) {
        final layer = _pendingLayer!;
        _pendingLayer = null;
        _lastCaptureStart = DateTime.now();
        final stopwatch = Stopwatch()..start();
        try {
          final image = await layer.toImage(
            Offset.zero & _captureSize,
            pixelRatio: _pixelRatio,
          );
          try {
            gpu.Texture? wrapped;
            if (_wrapSupported) {
              wrapped = gpu.gpuHost.imageToTexture(image);
              if (wrapped == null) {
                // Not backed by a wrappable GPU texture; read back and upload
                // from here on.
                _wrapSupported = false;
              }
            }
            if (!attached) {
              // Detached mid-capture; drop the result.
            } else if (wrapped != null) {
              _controller._publishWrapped(wrapped, stopwatch.elapsed);
            } else {
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.rawStraightRgba,
              );
              if (bytes != null && attached) {
                _controller._publishBytes(
                  bytes,
                  image.width,
                  image.height,
                  stopwatch.elapsed,
                );
              }
            }
          } finally {
            // A wrapped texture shares the image's storage and keeps it
            // alive, so disposing the image is safe on both paths.
            image.dispose();
          }
        } finally {
          layer.dispose();
        }
      }
    } finally {
      _captureInFlight = false;
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _controller._host = this;
    _scheduleFramePump();
  }

  @override
  void detach() {
    for (final id in _pointers.keys.toList()) {
      _pointerCancel(id);
    }
    if (identical(_controller._host, this)) _controller._host = null;
    _pendingLayer?.dispose();
    _pendingLayer = null;
    super.detach();
  }
}

/// One in-flight synthetic pointer interaction. Positions are in the
/// framework's global space; [childToGlobal] is the child's transform
/// captured at pointer down and drives the whole interaction.
class _SyntheticPointer {
  _SyntheticPointer(
    this.pointer,
    this.path,
    this.lastGlobal,
    this.childToGlobal,
  );

  final int pointer;
  final HitTestResult path;
  Offset lastGlobal;
  final Matrix4 childToGlobal;
}
