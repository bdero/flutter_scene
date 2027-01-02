import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/external_render_target.dart';
import 'package:scene_3d/src/render_view.dart';
import 'package:scene_3d/src/scene.dart';

/// One frame read back by a [SceneCapture].
/// {@category Rendering}
class CapturedFrame {
  /// Wraps the pixels of frame [index].
  CapturedFrame({
    required this.index,
    required this.width,
    required this.height,
    required this.rgba,
  });

  /// Which frame of the capture this is, counting from zero.
  final int index;

  /// The frame's width in pixels.
  final int width;

  /// The frame's height in pixels.
  final int height;

  /// The pixels as 8-bit RGBA with premultiplied alpha, rows from the top,
  /// in the display encoding the scene's tone mapping wrote.
  final Uint8List rgba;
}

/// Renders a scene one frame at a time on a fixed step and reads each frame
/// back, for writing an image sequence or a video, a thumbnail or a test
/// golden.
///
/// The capture owns the scene's clock from when it is made until it is
/// disposed, so always dispose one. Frame `k` shows the
/// scene `k / framesPerSecond` seconds after the first, however long each
/// frame takes to draw, so the same scene captured twice gives the same
/// frames. It draws into its own target and touches no widget, and it keeps
/// its own anti-aliasing and denoiser history, so a capture starts from the
/// same state every time. A view of the scene that is on screen holds its
/// last image until the capture is disposed. Nothing else should call
/// [Scene.update] meanwhile.
///
/// ```dart
/// final capture = SceneCapture(
///   scene,
///   view: RenderView(camera: camera),
///   width: 1920,
///   height: 1080,
/// );
/// await capture.prepare();
/// for (var i = 0; i < 120; i++) {
///   final frame = await capture.next();
///   // frame.rgba holds the pixels.
/// }
/// capture.dispose();
/// ```
///
/// With [subframes] above one each frame is the average of that many
/// renders spread over the [shutter] fraction of the frame, which blurs
/// whatever moves. The renders are averaged in linear light.
///
/// What a frame draws from more than the scene's state at that instant
/// (temporal anti-aliasing history, an adapting exposure, particles, a
/// simulation) depends on the frames before it. Such a scene still captures
/// the same way every time from the same start, and [skip] runs it forward
/// without drawing, but a frame taken on its own differs from that frame in
/// a run.
/// {@category Rendering}
class SceneCapture {
  /// Captures [scene] through [view] at [width] by [height] pixels, and
  /// takes the scene's clock until [dispose].
  SceneCapture(
    this.scene, {
    required this.view,
    required this.width,
    required this.height,
    this.framesPerSecond = 60,
    this.subframes = 1,
    this.shutter = 0.5,
    this.followCameraCuts = false,
    Rgba? backgroundColor,
  }) : assert(width > 0 && height > 0),
       assert(framesPerSecond > 0),
       assert(subframes >= 1),
       assert(shutter > 0 && shutter <= 1),
       _target = ExternalRenderTarget.allocate(
         width: width,
         height: height,
         backgroundColor: backgroundColor,
       ),
       _restoreAdaptive = scene.renderQuality.adaptive,
       _restoreScope = view.historyScope,
       _ownCamera = view.camera {
    scene.holdForCapture();
    scene.renderQuality.adaptive = false;
    view
      ..historyScope = _history
      ..externalTarget = _target;
  }

  /// The scene being captured.
  final Scene scene;

  /// The view to render. The capture points it at its own target.
  final RenderView view;

  /// The width of every frame in pixels.
  final int width;

  /// The height of every frame in pixels.
  final int height;

  /// How many frames make one second of scene time.
  final double framesPerSecond;

  /// How many renders are averaged into each frame. One draws each frame
  /// once, with no motion blur.
  final int subframes;

  /// The fraction of a frame's duration its [subframes] are spread over,
  /// from just above 0 to 1. A half is the look of a film camera.
  final double shutter;

  /// Whether a frame is drawn through the camera the scene has cut to,
  /// when it has cut to one, in place of [view]'s own. A sequence's camera
  /// blocks cut the scene's camera, so with this a capture follows them.
  final bool followCameraCuts;

  // The camera the view was given, drawn through where no cut is in force.
  final Camera _ownCamera;

  final ExternalRenderTarget _target;
  int _frame = 0;
  bool _disposed = false;

  // Scene seconds this capture has stepped the scene by. Each render steps
  // to the instant its frame shows, counted from the frame index, so no
  // error builds up over a long capture.
  double _stepped = 0;

  // The adaptive quality setting to put back, since a render scale chosen
  // from how long frames took would differ from run to run.
  final bool _restoreAdaptive;

  // What the view's frame-to-frame state is kept under while this capture
  // runs, so it starts empty and shares nothing with a view on screen.
  final Object _history = Object();
  final Object? _restoreScope;

  /// The index of the frame [next] returns next.
  int get frame => _frame;

  /// Loads and compiles what the scene needs to draw [view], so the first
  /// frame is not held for a shader.
  Future<void> prepare() async {
    _begin();
    // TODO(capture-preroll): let particles, physics, temporal anti-aliasing,
    // auto exposure and probes say how many frames they need to settle, and
    // run those before the first frame, so a range taken from the middle of
    // a run matches the same frames of the whole run.
    await scene.warmUp([view]);
  }

  /// Advances the scene by [frames] frames without drawing them.
  void skip(int frames) {
    _begin();
    for (var i = 0; i < frames; i++) {
      scene.update(_stepTo(_frame / framesPerSecond));
      _frame++;
    }
  }

  /// Renders the next frame and returns its pixels.
  Future<CapturedFrame> next() async {
    _begin();
    final index = _frame;
    final start = index / framesPerSecond;

    if (subframes == 1) {
      final rgba = await _render(_stepTo(start));
      _frame++;
      return CapturedFrame(
        index: index,
        width: width,
        height: height,
        rgba: rgba,
      );
    }

    final spacing = shutter / framesPerSecond / subframes;
    final sum = Float32List(width * height * 4);
    for (var i = 0; i < subframes; i++) {
      _accumulate(sum, await _render(_stepTo(start + i * spacing)));
    }
    _frame++;
    return CapturedFrame(
      index: index,
      width: width,
      height: height,
      rgba: _average(sum, subframes),
    );
  }

  // The step that takes the scene to [seconds] after the capture began.
  double _stepTo(double seconds) {
    final step = math.max(0.0, seconds - _stepped);
    _stepped += step;
    return step;
  }

  void _begin() {
    if (_disposed) throw StateError('This SceneCapture was disposed.');
  }

  /// Frees the capture's target and gives the scene its settings back.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    scene.renderQuality.adaptive = _restoreAdaptive;
    scene.releaseCaptureHold();
    view.historyScope = _restoreScope;
    view.camera = _ownCamera;
    scene.discardViewHistory(_history);
    if (identical(view.externalTarget, _target)) view.externalTarget = null;
    gpu.gpuHost.releaseTexture(_target.color);
  }

  // Advances the scene by [step] seconds, draws it, and reads the target.
  Future<Uint8List> _render(double step) async {
    final groups = [
      RenderViewGroup([view]),
    ];
    scene.update(step);
    if (followCameraCuts) {
      view.camera = scene.renderScene.cameraOverride ?? _ownCamera;
    }
    var completion = scene.renderViewsToTargets(groups);
    // A frame is skipped while a shader it needs is still loading. Wait for
    // the load and draw the same instant again.
    for (var attempt = 0; completion.skipped; attempt++) {
      if (attempt == _maxAttempts) {
        throw StateError(
          'The scene did not become ready to draw frame $_frame. '
          'Await Scene.preload() and SceneCapture.prepare() first.',
        );
      }
      await scene.deferredResourcesSettled([view]);
      await Future<void>.delayed(const Duration(milliseconds: 8));
      // A zero step, so the render does not tick the scene by the wall clock.
      scene.update(0);
      completion = scene.renderViewsToTargets(groups);
    }
    await completion.whenGpuDone;
    // TODO(capture-gles-readback): on OpenGL ES before Flutter 3.53 a read on
    // the IO thread can miss the frame just drawn. Read through a picture
    // there, as the smoke harness does.
    final image = gpu.gpuHost.textureToImage(_target.color);
    try {
      final bytes = await gpu.gpuHost.readImage(image);
      if (bytes == null) {
        throw StateError('This backend cannot read a rendered frame back.');
      }
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      gpu.gpuHost.disposeImage(image);
    }
  }

  static const int _maxAttempts = 600;

  // TODO(capture-gpu-accumulation): average sub-frames on the GPU in a float
  // target ahead of tone mapping. Here they are 8-bit and already tone
  // mapped, so a very bright moving light blurs dimmer than it should.
  static void _accumulate(Float32List sum, Uint8List rgba) {
    final toLinear = _srgbToLinear;
    for (var i = 0; i < rgba.length; i += 4) {
      sum[i] += toLinear[rgba[i]];
      sum[i + 1] += toLinear[rgba[i + 1]];
      sum[i + 2] += toLinear[rgba[i + 2]];
      sum[i + 3] += rgba[i + 3] / 255.0;
    }
  }

  static Uint8List _average(Float32List sum, int count) {
    final out = Uint8List(sum.length);
    final scale = 1 / count;
    for (var i = 0; i < sum.length; i += 4) {
      out[i] = _linearToSrgb(sum[i] * scale);
      out[i + 1] = _linearToSrgb(sum[i + 1] * scale);
      out[i + 2] = _linearToSrgb(sum[i + 2] * scale);
      out[i + 3] = (sum[i + 3] * scale * 255.0).round().clamp(0, 255);
    }
    return out;
  }

  static final Float32List _srgbToLinear = () {
    final table = Float32List(256);
    for (var i = 0; i < 256; i++) {
      final c = i / 255.0;
      table[i] = c <= 0.04045
          ? c / 12.92
          : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    }
    return table;
  }();

  static int _linearToSrgb(double linear) {
    final c = linear <= 0.0031308
        ? linear * 12.92
        : 1.055 * math.pow(linear, 1 / 2.4) - 0.055;
    return (c * 255.0).round().clamp(0, 255);
  }
}
