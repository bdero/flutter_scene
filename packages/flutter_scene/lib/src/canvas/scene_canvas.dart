import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene3d/src/canvas/blurred_round_rect.dart';
import 'package:scene3d/src/canvas/canvas_encoder.dart'
    show canvasBlendEquation;
import 'package:scene3d/src/canvas/canvas_renderer.dart';
import 'package:scene3d/src/canvas/canvas_shaders.dart' show canvasShadersReady;
import 'package:scene3d/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/src/canvas/frame_balance.dart';
import 'package:flutter_scene/src/canvas/path_recovery.dart';
import 'package:scene3d/src/canvas/path_contours.dart';
import 'package:scene3d/src/canvas/polygon_fill.dart';
import 'package:scene3d/src/canvas/polygons.dart'
    show lineOfPolygons, rectOfPolygons;
import 'package:scene3d/src/canvas/quad_records.dart';
import 'package:scene3d/src/canvas/stroke_paths.dart';
import 'package:scene3d/src/canvas/superellipse.dart';
import 'package:scene3d/src/canvas/tessellated_shapes.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/scene.dart' show Scene;
import 'package:scene3d/src/render/mip_sampling_probe.dart'
    show mipChainsAreSampled;
import 'package:scene3d/src/texture/mipmap.dart' show MipLevel, TextureContent;
import 'package:scene3d/src/texture/mipmap_async.dart'
    show generateMipChainAsync;
import 'package:scene3d/src/texture/texture2d.dart' show uploadMipLevels;
import 'package:vector_math/vector_math_64.dart' as vm;
import 'package:scene3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';

// The pure enums list their values in dart:ui's order.
BlendMode2D _blend2D(ui.BlendMode mode) => BlendMode2D.values[mode.index];
StrokeCap2D _cap2D(ui.StrokeCap cap) => StrokeCap2D.values[cap.index];
StrokeJoin2D _join2D(ui.StrokeJoin join) => StrokeJoin2D.values[join.index];
Rect2D _rect2D(ui.Rect rect) =>
    Rect2D.fromLTRB(rect.left, rect.top, rect.right, rect.bottom);
ui.Rect _rect(Rect2D rect) =>
    ui.Rect.fromLTRB(rect.left, rect.top, rect.right, rect.bottom);
ui.Rect? _rectOrNull(Rect2D? rect) => rect == null ? null : _rect(rect);
ui.RRect? _rrectOrNull(RRect2D? r) => r == null
    ? null
    : ui.RRect.fromLTRBAndCorners(
        r.left,
        r.top,
        r.right,
        r.bottom,
        topLeft: ui.Radius.elliptical(r.tlRadiusX, r.tlRadiusY),
        topRight: ui.Radius.elliptical(r.trRadiusX, r.trRadiusY),
        bottomRight: ui.Radius.elliptical(r.brRadiusX, r.brRadiusY),
        bottomLeft: ui.Radius.elliptical(r.blRadiusX, r.blRadiusY),
      );

RRect2D _rrect2D(ui.RRect r) => RRect2D.fromLTRBAndCorners(
  r.left,
  r.top,
  r.right,
  r.bottom,
  tlRadiusX: r.tlRadiusX,
  tlRadiusY: r.tlRadiusY,
  trRadiusX: r.trRadiusX,
  trRadiusY: r.trRadiusY,
  brRadiusX: r.brRadiusX,
  brRadiusY: r.brRadiusY,
  blRadiusX: r.blRadiusX,
  blRadiusY: r.blRadiusY,
);

RRect2D _rse2D(ui.RSuperellipse r) => RRect2D.fromLTRBAndCorners(
  r.left,
  r.top,
  r.right,
  r.bottom,
  tlRadiusX: r.tlRadiusX,
  tlRadiusY: r.tlRadiusY,
  trRadiusX: r.trRadiusX,
  trRadiusY: r.trRadiusY,
  brRadiusX: r.brRadiusX,
  brRadiusY: r.brRadiusY,
  blRadiusX: r.blRadiusX,
  blRadiusY: r.blRadiusY,
);

Rgba _rgba(ui.Color color) => Rgba(color.r, color.g, color.b, color.a);

/// Why a [SceneCanvas] call drew through the wrapped canvas instead of on the
/// GPU.
///
/// {@category 2D}
enum SceneCanvasFallback {
  /// A call with no GPU path yet (pictures, vertices, the shadow of a path
  /// that is no rect, round rect or circle), text the first frame it appears
  /// at a scale, or any call while the engine or its 2D shaders are still
  /// loading.
  call,

  /// A paint with a shader, filter, mask, inverted colors, a stroke, or a
  /// blend mode other than `srcOver`.
  paint,

  /// A transform with perspective.
  transform,

  /// Inside a clip the stencil cannot match: any but an axis-aligned
  /// rectangle on a target without multisampling, under perspective or in
  /// a `saveLayer`, or a path whose geometry is not read back yet.
  clip,

  /// Inside a `saveLayer`.
  layer,

  /// An image whose texture the GPU backend cannot adopt.
  image,

  /// An antialiased rectangle whose edges do not land on pixel boundaries,
  /// where the engine's way of antialiasing it is not reproduced yet.
  edges,

  /// A circle, oval, rounded rect, line or stroked rect the engine draws in a
  /// way not reproduced yet (without signed distance shapes, or without
  /// antialiasing).
  shape,

  /// The frame already used [SceneCanvas.maxSegments] GPU segments.
  segments,

  /// Part of a segment too small to pay for a GPU pass, judged by the
  /// segment opened at the same point last frame (see
  /// [SceneCanvas.minimumSegmentRecords]).
  cost,
}

/// Counters for the last [SceneCanvas] frame.
///
/// {@category 2D}
final class SceneCanvasStats {
  /// Calls drawn as GPU records.
  int gpuCalls = 0;

  /// Records the GPU calls wrote (an atlas call writes one per sprite).
  int gpuRecords = 0;

  /// Instanced draws across every segment.
  int gpuDraws = 0;

  /// GPU segments, each one offscreen target composited as one image.
  int segments = 0;

  /// Paragraphs drawn on the GPU from a cached rasterization.
  int cachedText = 0;

  /// Microseconds spent rendering segments, compositing them and submitting
  /// the frame's GPU work.
  int segmentMicros = 0;

  /// Segments too small to pay for themselves, drawn through the wrapped
  /// canvas instead (see [SceneCanvas.minimumSegmentRecords]).
  int inlinedSegments = 0;

  /// GPU-ready calls in [inlinedSegments], not counted in [gpuCalls].
  int inlinedCalls = 0;

  /// Segments predicted too small to pay for themselves, whose calls drew
  /// through the wrapped canvas as they came (counted as `cost` fallbacks).
  int directSegments = 0;

  /// Microseconds spent recording new text rasterizations.
  int textRasterMicros = 0;

  /// Path recoveries run this frame, whole or a slice of one resumed in
  /// later frames, and the microseconds they took.
  int pathsRecovered = 0;
  int pathRecoveryMicros = 0;

  /// Recoveries cut short in an earlier frame and dropped this frame, their
  /// paths not drawn again with the same geometry.
  int pathsAbandoned = 0;

  /// Calls drawn through the wrapped canvas, by [SceneCanvasFallback].
  final Int32List fallbacks = Int32List(SceneCanvasFallback.values.length);

  /// Calls drawn through the wrapped canvas, by Canvas method name.
  final Map<String, int> fallbacksByCall = {};

  /// Times the wrapped canvas's state was brought up to date for a fallback.
  int stateSyncs = 0;

  /// The records a segment needed to go to the GPU this frame, after the
  /// frame-timing bias (see [SceneCanvas.minimumSegmentRecords]).
  int segmentThreshold = 0;

  int get fallbackCalls => fallbacks.fold(0, (a, b) => a + b);

  void _reset() {
    gpuCalls = 0;
    gpuRecords = 0;
    gpuDraws = 0;
    segments = 0;
    cachedText = 0;
    segmentMicros = 0;
    inlinedSegments = 0;
    inlinedCalls = 0;
    directSegments = 0;
    textRasterMicros = 0;
    pathsRecovered = 0;
    pathRecoveryMicros = 0;
    pathsAbandoned = 0;
    fallbacks.fillRange(0, fallbacks.length, 0);
    fallbacksByCall.clear();
    stateSyncs = 0;
  }

  @override
  String toString() {
    final reasons = [
      for (final reason in SceneCanvasFallback.values)
        if (fallbacks[reason.index] > 0)
          '${reason.name}=${fallbacks[reason.index]}',
    ].join(' ');
    return 'gpu_calls=$gpuCalls gpu_records=$gpuRecords gpu_draws=$gpuDraws '
        'segments=$segments cached_text=$cachedText '
        'fallback_calls=$fallbackCalls '
        '${reasons.isEmpty ? '' : '($reasons) '}'
        '${fallbacksByCall.isEmpty ? '' : '[${fallbacksByCall.entries.map((e) => '${e.key}=${e.value}').join(' ')}] '}'
        'state_syncs=$stateSyncs '
        'segment_us=$segmentMicros text_raster_us=$textRasterMicros '
        'inlined_segments=$inlinedSegments inlined_calls=$inlinedCalls '
        'direct_segments=$directSegments '
        'paths_recovered=$pathsRecovered path_recovery_us=$pathRecoveryMicros '
        'paths_abandoned=$pathsAbandoned '
        'segment_threshold=$segmentThreshold';
  }
}

enum _ClipKind { rect, rrect, rsuperellipse, path }

// A path's recovered contours, valid while its fingerprint holds.
final class _PathCache {
  _PathCache(
    this.fingerprint,
    this.contours, {
    this.rect,
    this.line,
    this.oval,
    this.roundRect,
    this.hidesContours = false,
  });

  final Float64List fingerprint;
  // Null when the path could not be recovered.
  final List<PathContour>? contours;
  // Set when the path is one axis-aligned rect, rounded rect, oval or open
  // line, which Flutter's display list draws as drawRect, drawRRect,
  // drawOval or drawLine instead of as a path.
  final ui.Rect? rect;
  final (double, double, double, double)? line;
  final ui.Rect? oval;
  final ui.RRect? roundRect;
  // Whether the path has contours its metrics skip (see hidesContours).
  final bool hidesContours;

  late final bool isPolygon = contours?.every((c) => c.isPolygon) ?? false;

  // The fill's polygons at the last scale and fill type it was flattened
  // at, the vertices its triangles index (the polygons themselves, or the
  // resolved fill's rings when they overlap, cross or nest), and the
  // triangles, null when the fill cannot be triangulated.
  double fillScale = double.nan;
  bool fillEvenOdd = false;
  List<Float64List>? fillPolygons;
  List<Float64List>? fillVertices;
  List<Int32List>? fillTriangles;

  // The last stroke's parameters (width, join, cap, miter limit, scale) and
  // its strip.
  final Float64List strokeKey = Float64List(5);
  Float64List? strip;
}

// A path's recovery partway through, valid while its fingerprint holds.
final class _PendingPath {
  _PendingPath(this.fingerprint, this.recovery);

  final Float64List fingerprint;
  final PathRecovery recovery;
  // Microseconds spent so far.
  int micros = 0;
  // The last frame it was asked for.
  int frame = 0;
}

// One rasterization of a paragraph. Its pixels are the paragraph's local
// space under `translate(tx, ty) * linear`, where linear is the device-space
// linear part of the transform it was drawn with.
final class _TextRaster {
  _TextRaster({
    required this.image,
    required this.a,
    required this.b,
    required this.c,
    required this.d,
    required this.phaseX,
    required this.phaseY,
    required this.tx,
    required this.ty,
    required this.offsetX,
    required this.offsetY,
    required this.pixelWidth,
    required this.pixelHeight,
    required this.frame,
  });

  final ui.Image image;
  final double a, b, c, d;
  final double phaseX, phaseY;
  final double tx, ty;
  // The offset the paragraph was drawn at, which a resampled draw at another
  // offset shifts by.
  final double offsetX, offsetY;
  final int pixelWidth, pixelHeight;
  final int frame;
  gpu.Texture? texture;
  int lastUsed = 0;

  bool matches(
    double a,
    double b,
    double c,
    double d,
    double phaseX,
    double phaseY,
  ) =>
      a == this.a &&
      b == this.b &&
      c == this.c &&
      d == this.d &&
      phaseX == this.phaseX &&
      phaseY == this.phaseY;
}

// When a paragraph was last drawn with one transform and phase, and for how
// many frames in a row.
final class _TextSighting {
  double a = 0, b = 0, c = 0, d = 0, phaseX = 0, phaseY = 0;
  int lastFrame = -1;
  int streak = 0;
}

// A paragraph's rasterizations, ready or still being drawn by the raster
// thread, and where it has been drawn lately.
final class _ParagraphCache {
  _ParagraphCache(this.width, this.height, this.left, this.right);
  final double width;
  final double height;
  // Where its lines start and end across the paragraph, which is all a
  // rasterization has to hold of a paragraph laid out wider than its text.
  final double left, right;
  final List<_TextRaster> rasters = [];
  final List<_TextSighting> sightings = [];
  int lastRasterFrame = -1;

  void dispose() {
    for (final raster in rasters) {
      raster.image.dispose();
    }
    rasters.clear();
  }
}

final class _ClipOp {
  _ClipKind kind = _ClipKind.rect;
  Object shape = ui.Rect.zero;
  ui.ClipOp op = ui.ClipOp.intersect;
  bool antiAlias = true;
  final Float64List matrix = Float64List(16);
}

// A clip drawn into the stencil of each GPU segment that draws under it:
// the geometry the engine clips with, as a strip or triangle lists, in its
// level's space under [matrix] (a, b, c, d, tx, ty).
final class _GpuClip {
  _GpuClip(
    this.matrix,
    this.difference, {
    this.strip,
    this.vertices,
    this.triangles,
  });

  final Float64List matrix;
  final bool difference;
  final Float64List? strip;
  final List<Float64List>? vertices;
  final List<Int32List>? triangles;
}

final class _Level {
  int id = 0;
  // How many GPU clips, its own and its parents', clip this level.
  int gpuClips = 0;
  final Float64List matrix = Float64List(16);
  // The clip in base space, cumulative over enclosing levels.
  bool hasClip = false;
  double clipLeft = 0, clipTop = 0, clipRight = 0, clipBottom = 0;
  bool complexClip = false;
  bool emptyClip = false;
  int layerDepth = 0;
  // This level's own clips, replayed onto the wrapped canvas when it syncs.
  final List<_ClipOp> clips = [];
  int clipCount = 0;
  // Set when this level is a saveLayer.
  bool isLayer = false;
  ui.Rect? layerBounds;
  ui.Paint? layerPaint;
  final Float64List layerMatrix = Float64List(16);

  void inherit(_Level parent) {
    matrix.setAll(0, parent.matrix);
    hasClip = parent.hasClip;
    clipLeft = parent.clipLeft;
    clipTop = parent.clipTop;
    clipRight = parent.clipRight;
    clipBottom = parent.clipBottom;
    complexClip = parent.complexClip;
    gpuClips = parent.gpuClips;
    emptyClip = parent.emptyClip;
    layerDepth = parent.layerDepth;
    clipCount = 0;
    isLayer = false;
    layerBounds = null;
    layerPaint = null;
  }

  _ClipOp addClip() {
    if (clipCount == clips.length) clips.add(_ClipOp());
    return clips[clipCount++];
  }
}

// How a segment draws (see SceneCanvas._planSegment).
enum _SegmentPlan {
  // Its calls draw through the wrapped canvas as they come.
  direct,
  // Its calls also record into a side picture until it is large enough, and
  // the size it closes with picks the picture or the GPU.
  measure,
  // On the GPU.
  gpu,
}

// A canvas the adapter brings up to its save stack, clips and transform, and
// what that canvas holds relative to its state when it was taken.
final class _SyncedCanvas {
  ui.Canvas? canvas;
  int baseSaveCount = 0;
  final List<int> appliedIds = [];
  final List<int> appliedClipCounts = [];
  final List<Float64List> matrixBeforeLevel = [];
  final Float64List appliedMatrix = Float64List(16);
}

/// How the engine antialiases shapes, which decides how the adapter draws
/// them to match.
enum _EngineShapes {
  /// Not probed yet; shapes fall back.
  unknown,

  /// Signed distance shapes (Impeller with SDFs on, the macOS default).
  sdf,

  /// Tessellated geometry under multisampling.
  multisampled,

  /// Tessellated geometry with hard edges.
  aliased,
}

/// A `dart:ui` [ui.Canvas] that draws image, atlas and solid-rectangle calls
/// on Scene's GPU quad batcher and passes everything else through to a
/// wrapped canvas, in order.
///
/// Wrap one frame of existing Canvas code between [begin] and [end]:
///
/// ```dart
/// sceneCanvas.begin(canvas, size);
/// paintEverything(sceneCanvas);
/// sceneCanvas.end();
/// ```
///
/// GPU calls collect into segments, each rendered offscreen and composited
/// into the wrapped canvas as one image. A fallback call that does not
/// overlap the open segment draws without closing it, so a frame of sprites
/// with text on top usually takes one segment. The wrapped canvas only
/// receives saves, transforms and clips when a fallback call needs them, so
/// GPU calls cost no native canvas calls at all. [stats] reports what drew
/// where and why, which points at what to move to [DrawList2D] next.
///
/// Text that keeps its laid-out [ui.Paragraph] across frames, as text
/// components usually do, is rasterized with its device transform and
/// subpixel phase and then drawn as a texture inside the open segment, pixel
/// for pixel while it holds still, so labels among sprites do not split
/// segments.
///
/// Clips other than axis-aligned rectangles (turned rectangles, rounded
/// rectangles, superellipses, paths, and difference rectangles) draw into
/// the stencil of each multisampled segment under them, as the geometry
/// Flutter's canvas clips with, so their edges match its per-sample clip.
///
/// GPU content is limited to the area given to [begin]. Blend modes other than
/// `srcOver` draw only in the first segment of a frame whose backdrop
/// [begin] declares, and fall back elsewhere, since a segment cannot read
/// what the wrapped canvas holds beneath it.
///
/// {@category 2D}
// TODO(scene-canvas-blend): draw destination-reading blend modes past the
// first segment, by reading back what the wrapped canvas holds beneath.
// TODO(scene-canvas-text): pack text rasterizations into shared pages so
// labels stop breaking runs.
// TODO(scene-canvas-aa): draw antialiased rectangles with unaligned edges on
// the GPU where neither lane matches the engine: an engine that multisamples
// them over a target this renderer cannot multisample (GLES without
// offscreen MSAA).
final class SceneCanvas implements ui.Canvas {
  SceneCanvas({this.maxSegments = 8});

  /// The most GPU segments one frame may open. Past it, GPU calls fall back.
  final int maxSegments;

  /// Counters for the frame most recently ended.
  final SceneCanvasStats stats = SceneCanvasStats();

  late final CanvasRenderer _renderer = CanvasRenderer();
  final DrawList2D _list = DrawList2D(initialCapacity: 1024);
  static _EngineShapes _engineShapes = _EngineShapes.unknown;
  static Future<void>? _shapeProbe;

  /// Learns how the engine antialiases shapes, by drawing a rotated rect and
  /// reading its edge coverage back. Starts on the first frame; until it
  /// completes, shapes fall back. Await it to make the first frames match.
  static Future<void> probeEngineShapes() =>
      _shapeProbe ??= _probeEngineShapes();

  static Future<void> _probeEngineShapes() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..translate(16, 16)
      ..rotate(0.3)
      ..drawRect(
        const ui.Rect.fromLTRB(-10, -10, 10, 10),
        ui.Paint()..color = const ui.Color(0xFFFFFFFF),
      );
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 32);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (bytes == null) return;
    _enginePaths = await _probeEnginePaths();
    _engineShadows = await _probeEngineShadows();
    // Multisampled edges take coverage in quarter steps; distance shapes
    // take any value.
    var partial = 0;
    var offQuarter = 0;
    for (var i = 3; i < bytes.lengthInBytes; i += 4) {
      final alpha = bytes.getUint8(i);
      if (alpha <= 2 || alpha >= 253) continue;
      partial++;
      final quarters = alpha * 4 / 255;
      if ((quarters - quarters.roundToDouble()).abs() * 255 / 4 > 3) {
        offQuarter++;
      }
    }
    _engineShapes = partial == 0
        ? _EngineShapes.aliased
        : offQuarter * 4 > partial
        ? _EngineShapes.sdf
        : _EngineShapes.multisampled;
  }

  /// How the engine antialiases shapes, once probed, for diagnostics.
  static String get engineShapeMode => _engineShapes.name;

  /// How the engine antialiases path fills: multisampled, aliased, or
  /// unknown (when it is neither, or not probed yet, paths fall back).
  static _EngineShapes _enginePaths = _EngineShapes.unknown;

  /// How the engine antialiases path fills, once probed, for diagnostics.
  static String get enginePathMode => _enginePaths.name;

  // Fills a rotated triangle path and classifies its edge coverage.
  static Future<_EngineShapes> _probeEnginePaths() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawPath(
      ui.Path()
        ..moveTo(3.3, 2.1)
        ..lineTo(29.6, 9.7)
        ..lineTo(11.2, 28.4)
        ..close(),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 32);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (bytes == null) return _EngineShapes.unknown;
    var partial = 0;
    var offQuarter = 0;
    for (var i = 3; i < bytes.lengthInBytes; i += 4) {
      final alpha = bytes.getUint8(i);
      if (alpha <= 2 || alpha >= 253) continue;
      partial++;
      final quarters = alpha * 4 / 255;
      if ((quarters - quarters.roundToDouble()).abs() * 255 / 4 > 3) {
        offQuarter++;
      }
    }
    if (partial == 0) return _EngineShapes.aliased;
    return offQuarter == 0 ? _EngineShapes.multisampled : _EngineShapes.unknown;
  }

  static final Expando<gpu.Texture> _wrapped = Expando('SceneCanvas texture');
  static final Expando<bool> _unwrappable = Expando('SceneCanvas no texture');
  static final Expando<bool> _copying = Expando('SceneCanvas copying');
  static final Expando<int> _wrapFailedAt = Expando('SceneCanvas wrap failed');
  static final Stopwatch _clock = Stopwatch()..start();
  static final bool _hostWraps = gpu.gpuHost.capabilities.imageToTexture;

  // How long an image may refuse wrapping, on a backend that wraps, before
  // it is drawn by the wrapped canvas for good.
  static const int _wrapPatienceMicros = 2000000;

  ui.Canvas? _target;
  int _frame = 0;
  ui.Rect _area = ui.Rect.zero;
  double _pixelRatio = 1;
  bool _gpuEnabled = false;
  final Float64List _baseTransform = Float64List(16);
  ui.Rect _baseDestinationClip = ui.Rect.zero;

  final List<_Level> _levels = [_Level()];
  int _depth = 0;
  int _nextLevelId = 1;

  // The wrapped canvas, the side recording of a small open segment (see
  // minimumSegmentRecords), and which of them the sync helpers bring up to
  // date.
  final _SyncedCanvas _targetSync = _SyncedCanvas();
  final _SyncedCanvas _sideSync = _SyncedCanvas();
  late _SyncedCanvas _syncing = _targetSync;
  ui.PictureRecorder? _sideRecorder;
  int _sideCallsStart = 0;
  int _sideRecordsStart = 0;

  // Records in each segment closed this frame and last frame, in the order
  // they opened.
  List<int> _segmentRecords = [];
  List<int> _lastSegmentRecords = [];

  /// A GPU segment that closes with fewer records than this draws through
  /// the wrapped canvas instead, as a picture of the same calls.
  ///
  /// A segment has a fixed cost (a render pass, its encoding and the
  /// composite, about 0.35 ms of UI time on a low-end phone) that a handful
  /// of sprites does not pay back, while Flutter draws them for a few
  /// microseconds each. Segments are planned from the one opened at the same
  /// point last frame. After a small one, calls draw through the wrapped
  /// canvas as they come; after one of at least twice this many records,
  /// they go to the GPU. Otherwise, and on a segment's first frame, calls
  /// also record into a picture until the segment reaches this many records,
  /// and a segment closing smaller draws as that picture. Text weighs by its
  /// area. Zero turns this off.
  ///
  /// A GPU segment trades UI time for raster time, a win only where raster
  /// is the slower thread (text on a Mali phone saved 1.7 ms of raster for
  /// 1 ms of UI), so with [biasByFrameTimings] the threshold scales by recent
  /// frames' build time over their raster time, from a quarter to four
  /// times this.
  static int minimumSegmentRecords = 32;

  /// Whether [minimumSegmentRecords] scales by recent frame timings.
  static bool biasByFrameTimings = true;

  static final FrameBalance _balance = FrameBalance();

  // The segment threshold this frame, biased by the frame balance.
  int get _segmentThreshold => biasByFrameTimings
      ? (minimumSegmentRecords * _balance.bias).round()
      : minimumSegmentRecords;

  bool _segmentOpen = false;
  int _segmentCount = 0;
  // Segments this frame that cost a GPU pass or a side recording, the ones
  // maxSegments caps.
  int _costlySegments = 0;
  // Whether the open segment draws its calls through the wrapped canvas as
  // they come, and the records it would have held.
  bool _segmentDirect = false;
  int _segmentUnits = 0;
  // Set by _admitGpu when it turns a draw away for the open direct segment,
  // and taken by the fallback that draws it.
  bool _directDraw = false;
  double _segLeft = 0, _segTop = 0, _segRight = 0, _segBottom = 0;
  // Union of fallback draws since the open segment started.
  bool _passEmpty = true;
  double _passLeft = 0, _passTop = 0, _passRight = 0, _passBottom = 0;
  // Bounds scratch filled by the bounds helpers.
  double _bLeft = 0, _bTop = 0, _bRight = 0, _bBottom = 0;

  final vm.Matrix4 _inverse = vm.Matrix4.zero();
  final vm.Matrix4 _delta = vm.Matrix4.zero();
  final vm.Matrix4 _goal = vm.Matrix4.zero();
  final Stopwatch _watch = Stopwatch();
  final ui.Paint _compositePaint = ui.Paint()
    ..filterQuality = ui.FilterQuality.none;
  // Replaces what is beneath, for a segment that started as the backdrop.
  final ui.Paint _replacePaint = ui.Paint()
    ..filterQuality = ui.FilterQuality.none
    ..blendMode = ui.BlendMode.src;

  // What begin said lies beneath the area, while nothing has drawn over it.
  ui.Color? _backdrop;
  bool _backdropIntact = false;
  // Whether the open segment holds a call that reads the backdrop, so it
  // starts as the backdrop and replaces it.
  bool _segmentReadsBackdrop = false;
  // The blend mode of the call being drawn, set by _gpuBlocker.
  ui.BlendMode _callBlend = ui.BlendMode.srcOver;

  _Level get _top => _levels[_depth];

  ui.Canvas get _wrappedCanvas {
    final target = _target;
    if (target == null) {
      throw StateError('SceneCanvas used outside begin and end.');
    }
    return target;
  }

  static void _identity(Float64List m) {
    m.fillRange(0, 16, 0);
    m[0] = 1;
    m[5] = 1;
    m[10] = 1;
    m[15] = 1;
  }

  /// Starts a frame drawing into [target] over the area from its current
  /// origin to [size].
  ///
  /// [pixelRatio] defaults to the device pixel ratio times the scale of
  /// [target]'s current transform, so GPU segments stay sharp under a zoom.
  ///
  /// [backdrop] declares that the area holds that color when the frame
  /// starts, as after a clear. Until something draws through Flutter's
  /// canvas, calls whose blend mode reads the destination then draw on the
  /// GPU too, in a segment that starts as the backdrop and replaces it.
  void begin(
    ui.Canvas target,
    ui.Size size, {
    double? pixelRatio,
    ui.Color? backdrop,
  }) {
    assert(_target == null, 'begin called twice without end');
    _target = target;
    _backdrop = backdrop;
    _backdropIntact = backdrop != null;
    _segmentReadsBackdrop = false;
    _frame++;
    stats._reset();
    _targetSync
      ..canvas = target
      ..baseSaveCount = target.getSaveCount();
    final last = _lastSegmentRecords;
    _lastSegmentRecords = _segmentRecords;
    _segmentRecords = last..clear();
    _baseTransform.setAll(0, target.getTransform());
    _baseDestinationClip = target.getDestinationClipBounds();
    _area = ui.Offset.zero & size;
    final m = _baseTransform;
    final scale = math.max(
      math.sqrt(m[0] * m[0] + m[1] * m[1]),
      math.sqrt(m[4] * m[4] + m[5] * m[5]),
    );
    _pixelRatio =
        pixelRatio ??
        (ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0) *
            (scale > 0 ? scale : 1);
    _gpuEnabled = Scene.isReadyToRender && canvasShadersReady();
    if (_gpuEnabled) {
      _renderer.beginFrame();
      probeEngineShapes();
      if (biasByFrameTimings) _balance.listen();
    }
    stats.segmentThreshold = _segmentThreshold;

    _depth = 0;
    final base = _levels[0];
    _identity(base.matrix);
    base
      ..id = _nextLevelId++
      ..hasClip = false
      ..complexClip = false
      ..gpuClips = 0
      ..emptyClip = false
      ..layerDepth = 0
      ..clipCount = 0
      ..isLayer = false;
    _gpuClips.clear();
    _gpuClipsDrawn = 0;
    _segmentOpen = false;
    _segmentCount = 0;
    _costlySegments = 0;
    _resetTarget();
  }

  /// Ends the frame, compositing the last GPU segment and restoring the
  /// wrapped canvas to its state at [begin].
  void end() {
    final target = _wrappedCanvas;
    _flushSegment();
    target.restoreToCount(_targetSync.baseSaveCount);
    if (_gpuEnabled) {
      _watch
        ..reset()
        ..start();
      _renderer.endFrame();
      stats.segmentMicros += _watch.elapsedMicroseconds;
    }
    _target = null;
  }

  // Returns the canvas being synced (the wrapped one but while mirroring) to
  // its state when taken, inside one save of our own so level 0's clips can
  // be undone too.
  void _resetTarget() {
    final synced = _syncing;
    final target = synced.canvas!;
    target.restoreToCount(synced.baseSaveCount);
    target.save();
    synced.appliedIds
      ..clear()
      ..add(_levels[0].id);
    synced.appliedClipCounts
      ..clear()
      ..add(0);
    _identity(synced.appliedMatrix);
  }

  // ---------------------------------------------------------------------------
  // State.

  @override
  void save() {
    final parent = _top;
    _depth++;
    if (_depth == _levels.length) _levels.add(_Level());
    _top
      ..inherit(parent)
      ..id = _nextLevelId++;
  }

  @override
  void saveLayer(ui.Rect? bounds, ui.Paint paint) {
    // Everything before the layer is beneath it, and everything inside it
    // falls back, so the wrapped canvas opens the layer now.
    _flushSegment();
    save();
    final level = _top
      ..isLayer = true
      ..layerBounds = bounds
      ..layerPaint = _copyPaint(paint);
    level.layerMatrix.setAll(0, level.matrix);
    level.layerDepth++;
    _sync();
  }

  @override
  void restore() {
    if (_depth > 0) _depth--;
    _unwindGpuClips();
  }

  @override
  void restoreToCount(int count) {
    _depth = math.max(0, math.min(_depth, count - 1));
    _unwindGpuClips();
  }

  @override
  int getSaveCount() => _depth + 1;

  @override
  void translate(double dx, double dy) {
    final m = _top.matrix;
    m[12] += m[0] * dx + m[4] * dy;
    m[13] += m[1] * dx + m[5] * dy;
    m[14] += m[2] * dx + m[6] * dy;
    m[15] += m[3] * dx + m[7] * dy;
  }

  @override
  void scale(double sx, [double? sy]) {
    final y = sy ?? sx;
    final m = _top.matrix;
    m[0] *= sx;
    m[1] *= sx;
    m[2] *= sx;
    m[3] *= sx;
    m[4] *= y;
    m[5] *= y;
    m[6] *= y;
    m[7] *= y;
  }

  @override
  void rotate(double radians) {
    final c = math.cos(radians);
    final s = math.sin(radians);
    final m = _top.matrix;
    for (var row = 0; row < 4; row++) {
      final x = m[row];
      final y = m[4 + row];
      m[row] = c * x + s * y;
      m[4 + row] = c * y - s * x;
    }
  }

  @override
  void skew(double sx, double sy) {
    final m = _top.matrix;
    for (var row = 0; row < 4; row++) {
      final x = m[row];
      final y = m[4 + row];
      m[row] = x + sy * y;
      m[4 + row] = sx * x + y;
    }
  }

  @override
  void transform(Float64List matrix4) {
    final m = _top.matrix;
    // m = m * t, column-major.
    for (var row = 0; row < 4; row++) {
      final a0 = m[row], a1 = m[4 + row], a2 = m[8 + row], a3 = m[12 + row];
      for (var col = 0; col < 4; col++) {
        final c = col * 4;
        m[c + row] =
            a0 * matrix4[c] +
            a1 * matrix4[c + 1] +
            a2 * matrix4[c + 2] +
            a3 * matrix4[c + 3];
      }
    }
  }

  @override
  Float64List getTransform() {
    final result = vm.Matrix4.fromFloat64List(
      Float64List.fromList(_baseTransform),
    )..multiply(vm.Matrix4.fromFloat64List(_top.matrix));
    return result.storage;
  }

  // Whether the current transform maps the plane z = 0 without perspective.
  bool get _affine {
    final m = _top.matrix;
    return m[3] == 0 && m[7] == 0 && m[15] == 1;
  }

  _ClipOp _recordClip(_ClipKind kind, Object shape, ui.ClipOp op, bool aa) {
    final level = _top;
    final clip = level.addClip()
      ..kind = kind
      ..shape = shape
      ..op = op
      ..antiAlias = aa;
    clip.matrix.setAll(0, level.matrix);
    return clip;
  }

  @override
  void clipRect(
    ui.Rect rect, {
    ui.ClipOp clipOp = ui.ClipOp.intersect,
    bool doAntiAlias = true,
  }) {
    _recordClip(_ClipKind.rect, rect, clipOp, doAntiAlias);
    final level = _top;
    final m = level.matrix;
    final axisAligned =
        _affine && ((m[1] == 0 && m[4] == 0) || (m[0] == 0 && m[5] == 0));
    if (clipOp != ui.ClipOp.intersect || !axisAligned) {
      // FillRectGeometry, its quad under the transform.
      if (_clipsOnGpu) {
        return _pushGpuClip(
          rect,
          strip: _rectStrip(rect),
          difference: clipOp == ui.ClipOp.difference,
        );
      }
      level.complexClip = true;
      return;
    }
    _localBounds(rect.left, rect.top, rect.right, rect.bottom);
    _intersectClip(level);
  }

  // A rect's corners as a strip.
  static Float64List _rectStrip(ui.Rect r) => Float64List.fromList([
    r.left, r.top, r.right, r.top, r.left, r.bottom, r.right, r.bottom, //
  ]);

  void _intersectClip(_Level level) {
    if (!level.hasClip) {
      level
        ..hasClip = true
        ..clipLeft = _bLeft
        ..clipTop = _bTop
        ..clipRight = _bRight
        ..clipBottom = _bBottom;
    } else {
      level
        ..clipLeft = math.max(level.clipLeft, _bLeft)
        ..clipTop = math.max(level.clipTop, _bTop)
        ..clipRight = math.min(level.clipRight, _bRight)
        ..clipBottom = math.min(level.clipBottom, _bBottom);
    }
    if (level.clipRight <= level.clipLeft ||
        level.clipBottom <= level.clipTop) {
      level.emptyClip = true;
    }
  }

  void _complexClip(ui.Rect bounds) {
    final level = _top..complexClip = true;
    // The shape's bounds still narrow the clip, for overlap tests and the
    // clip bounds queries.
    if (_affine) {
      _localBounds(bounds.left, bounds.top, bounds.right, bounds.bottom);
      _intersectClip(level);
    }
  }

  @override
  void clipRRect(ui.RRect rrect, {bool doAntiAlias = true}) {
    final sorted = _sortedRRect(rrect);
    if (!identical(sorted, rrect)) {
      return clipRRect(sorted, doAntiAlias: doAntiAlias);
    }
    _recordClip(_ClipKind.rrect, rrect, ui.ClipOp.intersect, doAntiAlias);
    if (_clipsOnGpu) {
      // DlDispatcherBase::clipRoundRect: a rect, an oval, the engine's
      // strip for the same radii at every corner, else its path.
      final r = rrect.scaleRadii();
      final rect = r.outerRect;
      final scale = _deviceScale;
      bool near(double a, double b) => (a - b).abs() <= 1e-3;
      final same =
          r.tlRadiusX == r.trRadiusX &&
          r.tlRadiusX == r.blRadiusX &&
          r.tlRadiusX == r.brRadiusX &&
          r.tlRadiusY == r.trRadiusY &&
          r.tlRadiusY == r.blRadiusY &&
          r.tlRadiusY == r.brRadiusY;
      if (scale > 0 && same && (r.tlRadiusX <= 0 || r.tlRadiusY <= 0)) {
        return _pushGpuClip(rect, strip: _rectStrip(rect));
      }
      if (scale > 0 &&
          same &&
          near(r.tlRadiusX, rect.width / 2) &&
          near(r.tlRadiusY, rect.height / 2)) {
        return _pushGpuClip(
          rect,
          strip: filledEllipseStrip(_rect2D(rect), scale),
        );
      }
      if (scale > 0 && same) {
        return _pushGpuClip(
          rect,
          strip: filledRoundRectStrip(
            _rect2D(rect),
            r.tlRadiusX,
            r.tlRadiusY,
            scale,
          ),
        );
      }
      if (scale > 0) {
        final fan = _convexFan(roundRectContour(_rrect2D(r)), scale);
        if (fan != null) {
          return _pushGpuClip(rect, vertices: [fan.$1], triangles: [fan.$2]);
        }
      }
    }
    _complexClip(rrect.outerRect);
  }

  // [contour] flattened as the engine flattens a convex path source, and
  // the fan of triangles filling it, or null when it has no area.
  static (Float64List, Int32List)? _convexFan(
    PathContour contour,
    double scale,
  ) {
    final polygon = flattenContour(contour, scale);
    final count = polygon.length ~/ 2;
    if (count < 3) return null;
    final triangles = Int32List((count - 2) * 3);
    for (var i = 0; i < count - 2; i++) {
      triangles
        ..[i * 3] = 0
        ..[i * 3 + 1] = i + 1
        ..[i * 3 + 2] = i + 2;
    }
    return (polygon, triangles);
  }

  @override
  void clipRSuperellipse(
    ui.RSuperellipse rsuperellipse, {
    bool doAntiAlias = true,
  }) {
    _recordClip(
      _ClipKind.rsuperellipse,
      rsuperellipse,
      ui.ClipOp.intersect,
      doAntiAlias,
    );
    final rect = rsuperellipse.outerRect;
    final scale = _deviceScale;
    if (_clipsOnGpu && scale > 0 && !rect.isEmpty) {
      // DlDispatcherBase::clipRoundSuperellipse: a rect, an oval, else the
      // engine's strip.
      bool empty(double x, double y) => x <= 0 || y <= 0;
      final rse = rsuperellipse;
      if (empty(rse.tlRadiusX, rse.tlRadiusY) &&
          empty(rse.trRadiusX, rse.trRadiusY) &&
          empty(rse.blRadiusX, rse.blRadiusY) &&
          empty(rse.brRadiusX, rse.brRadiusY)) {
        return _pushGpuClip(rect, strip: _rectStrip(rect));
      }
      final uniform = DrawList2D.supportsRSuperellipse(_rse2D(rse));
      final radius = math.min(
        rse.tlRadiusX,
        math.min(rect.width, rect.height) / 2,
      );
      if (uniform &&
          (radius - rect.width / 2).abs() <= 1e-3 &&
          (radius - rect.height / 2).abs() <= 1e-3) {
        return _pushGpuClip(
          rect,
          strip: filledEllipseStrip(_rect2D(rect), scale),
        );
      }
      return _pushGpuClip(rect, strip: superellipseFillStripOf(_rse2D(rse)));
    }
    _complexClip(rsuperellipse.outerRect);
  }

  @override
  void clipPath(ui.Path path, {bool doAntiAlias = true}) {
    // Paths are mutable, and the clip must keep the shape it had now.
    _recordClip(
      _ClipKind.path,
      ui.Path.from(path),
      ui.ClipOp.intersect,
      doAntiAlias,
    );
    final scale = _deviceScale;
    if (_clipsOnGpu && scale > 0) {
      // DlDispatcherBase::clipPath: a rect, an oval, a rounded rect with the
      // same radii at every corner as their own geometry, else the path's
      // fill.
      final cache = _contoursOf(path);
      final hidden = cache?.hidesContours ?? false;
      final bounds = path.getBounds();
      if (cache != null && !hidden && cache.rect != null) {
        return _pushGpuClip(cache.rect!, strip: _rectStrip(cache.rect!));
      }
      if (cache != null && !hidden && cache.oval != null) {
        return _pushGpuClip(
          cache.oval!,
          strip: filledEllipseStrip(_rect2D(cache.oval!), scale),
        );
      }
      final rrect = hidden ? null : cache?.roundRect?.scaleRadii();
      if (rrect != null &&
          rrect.tlRadiusX == rrect.trRadiusX &&
          rrect.tlRadiusX == rrect.blRadiusX &&
          rrect.tlRadiusX == rrect.brRadiusX &&
          rrect.tlRadiusY == rrect.trRadiusY &&
          rrect.tlRadiusY == rrect.blRadiusY &&
          rrect.tlRadiusY == rrect.brRadiusY) {
        return _pushGpuClip(
          rrect.outerRect,
          strip: filledRoundRectStrip(
            _rect2D(rrect.outerRect),
            rrect.tlRadiusX,
            rrect.tlRadiusY,
            scale,
          ),
        );
      }
      if (cache?.contours != null) {
        final triangles = _fillTriangles(
          cache!,
          scale,
          path.fillType == ui.PathFillType.evenOdd,
        );
        if (triangles != null) {
          return _pushGpuClip(
            bounds,
            vertices: cache.fillVertices!,
            triangles: triangles,
          );
        }
      }
    }
    _complexClip(path.getBounds());
  }

  // GPU clips, outermost first; those past the current level's count were
  // restored away. The first [_gpuClipsDrawn] are in the open segment's
  // stencil.
  final List<_GpuClip> _gpuClips = [];
  int _gpuClipsDrawn = 0;

  // Whether a clip can draw into the stencil of the GPU segments under it,
  // which matches the engine's clip where both multisample its geometry.
  bool get _clipsOnGpu =>
      _gpuEnabled &&
      _affine &&
      _pathsMatch &&
      _renderer.multisampled &&
      _top.layerDepth == 0 &&
      !_top.complexClip;

  // Clips the current level to [strip], or to [vertices] by [triangles], in
  // its space (outside them for a [difference]) through the stencil of the
  // GPU segments drawn under it, narrowing the clip bounds to [bounds].
  void _pushGpuClip(
    ui.Rect bounds, {
    Float64List? strip,
    List<Float64List>? vertices,
    List<Int32List>? triangles,
    bool difference = false,
  }) {
    final level = _top;
    final m = level.matrix;
    // Clips past the level's count were restored away and unwound.
    _gpuClips.removeRange(level.gpuClips, _gpuClips.length);
    _gpuClips.add(
      _GpuClip(
        Float64List.fromList([m[0], m[1], m[4], m[5], m[12], m[13]]),
        difference,
        strip: strip,
        vertices: vertices,
        triangles: triangles,
      ),
    );
    level.gpuClips++;
    if (!difference) {
      _localBounds(bounds.left, bounds.top, bounds.right, bounds.bottom);
      // Out to whole device pixels, so the scissor keeps the edge pixels
      // the clip's samples partly cover.
      final dpr = _pixelRatio;
      _bLeft = (_bLeft * dpr).floorToDouble() / dpr;
      _bTop = (_bTop * dpr).floorToDouble() / dpr;
      _bRight = (_bRight * dpr).ceilToDouble() / dpr;
      _bBottom = (_bBottom * dpr).ceilToDouble() / dpr;
      _intersectClip(level);
    }
  }

  // Draws the clips over the current level that the open segment's stencil
  // lacks, then points the list's records at the level they clip to.
  void _syncGpuClips() {
    final active = _top.gpuClips;
    final records = _list.records;
    if (_gpuClipsDrawn < active) {
      _list
        ..blendMode = BlendMode2D.srcOver
        ..setLayerClip(1, 1, 0, 0);
      for (var k = _gpuClipsDrawn; k < active; k++) {
        final clip = _gpuClips[k];
        if (clip.difference) {
          // Everything the clips so far keep, less the shape.
          _list.setTransform(1, 0, 0, 1, 0, 0);
          records
            ..clipLevel = k
            ..clipWrite = 1;
          _list.drawTriangleStripComponents(_rectStrip(_area), 1, 1, 1, 1);
          records
            ..clipLevel = k + 1
            ..clipWrite = -1;
        } else {
          records
            ..clipLevel = k
            ..clipWrite = 1;
        }
        final m = clip.matrix;
        _list.setTransform(m[0], m[1], m[2], m[3], m[4], m[5]);
        final strip = clip.strip;
        if (strip != null) {
          _list.drawTriangleStripComponents(strip, 1, 1, 1, 1);
        } else {
          final vertices = clip.vertices!, triangles = clip.triangles!;
          for (var i = 0; i < vertices.length; i++) {
            _list.drawTrianglesComponents(
              vertices[i],
              triangles[i],
              1,
              1,
              1,
              1,
            );
          }
        }
      }
      _gpuClipsDrawn = active;
    }
    records
      ..clipLevel = active
      ..clipWrite = 0;
  }

  // Takes the clips restored away out of the open segment's stencil, the
  // innermost first, each lowering the samples it raised.
  void _unwindGpuClips() {
    final active = _top.gpuClips;
    if (_gpuClipsDrawn <= active) return;
    if (_segmentOpen && !_segmentDirect) {
      final records = _list.records;
      _list
        ..blendMode = BlendMode2D.srcOver
        ..setLayerClip(1, 1, 0, 0)
        ..setTransform(1, 0, 0, 1, 0, 0);
      for (var k = _gpuClipsDrawn; k > active; k--) {
        records
          ..clipLevel = k
          ..clipWrite = -1;
        _list.drawTriangleStripComponents(_rectStrip(_area), 1, 1, 1, 1);
      }
      records
        ..clipLevel = active
        ..clipWrite = 0;
    }
    _gpuClipsDrawn = active;
  }

  @override
  ui.Rect getLocalClipBounds() {
    final level = _top;
    final clip = level.hasClip
        ? ui.Rect.fromLTRB(
            level.clipLeft,
            level.clipTop,
            level.clipRight,
            level.clipBottom,
          )
        : _area;
    if (level.emptyClip) return ui.Rect.zero;
    final inverse = vm.Matrix4.fromFloat64List(
      Float64List.fromList(level.matrix),
    );
    if (inverse.invert() == 0) return ui.Rect.zero;
    return _mapRect(inverse.storage, clip);
  }

  @override
  ui.Rect getDestinationClipBounds() {
    final level = _top;
    if (level.emptyClip) return ui.Rect.zero;
    if (!level.hasClip) return _baseDestinationClip;
    return _mapRect(
      _baseTransform,
      ui.Rect.fromLTRB(
        level.clipLeft,
        level.clipTop,
        level.clipRight,
        level.clipBottom,
      ),
    ).intersect(_baseDestinationClip);
  }

  static ui.Rect _mapRect(Float64List m, ui.Rect rect) {
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (var i = 0; i < 4; i++) {
      final x = i.isEven ? rect.left : rect.right;
      final y = i < 2 ? rect.top : rect.bottom;
      final w = m[3] * x + m[7] * y + m[15];
      final px = (m[0] * x + m[4] * y + m[12]) / w;
      final py = (m[1] * x + m[5] * y + m[13]) / w;
      left = math.min(left, px);
      top = math.min(top, py);
      right = math.max(right, px);
      bottom = math.max(bottom, py);
    }
    return ui.Rect.fromLTRB(left, top, right, bottom);
  }

  // ---------------------------------------------------------------------------
  // Bounds.

  // Sets the bounds scratch to the base-space box of the local rectangle
  // under the current transform. Requires an affine transform.
  void _localBounds(double l, double t, double r, double b) {
    final m = _top.matrix;
    final x0 = m[0] * l + m[4] * t;
    final x1 = m[0] * r + m[4] * t;
    final x2 = m[0] * l + m[4] * b;
    final x3 = m[0] * r + m[4] * b;
    final y0 = m[1] * l + m[5] * t;
    final y1 = m[1] * r + m[5] * t;
    final y2 = m[1] * l + m[5] * b;
    final y3 = m[1] * r + m[5] * b;
    _bLeft = math.min(math.min(x0, x1), math.min(x2, x3)) + m[12];
    _bRight = math.max(math.max(x0, x1), math.max(x2, x3)) + m[12];
    _bTop = math.min(math.min(y0, y1), math.min(y2, y3)) + m[13];
    _bBottom = math.max(math.max(y0, y1), math.max(y2, y3)) + m[13];
  }

  // Sets the bounds scratch for a fallback draw covering the local rectangle
  // grown by [inflate], or the whole area when [rect] is null or the
  // transform has perspective, then clips it.
  void _fallbackBounds(ui.Rect? rect, [double inflate = 0]) {
    if (rect == null || !_affine) {
      _bLeft = _area.left;
      _bTop = _area.top;
      _bRight = _area.right;
      _bBottom = _area.bottom;
    } else {
      _localBounds(
        rect.left - inflate,
        rect.top - inflate,
        rect.right + inflate,
        rect.bottom + inflate,
      );
      // One pixel of antialiasing on every side.
      _bLeft -= 1;
      _bTop -= 1;
      _bRight += 1;
      _bBottom += 1;
    }
    _clipBounds();
  }

  void _clipBounds() {
    final level = _top;
    if (!level.hasClip) return;
    _bLeft = math.max(_bLeft, level.clipLeft);
    _bTop = math.max(_bTop, level.clipTop);
    _bRight = math.min(_bRight, level.clipRight);
    _bBottom = math.min(_bBottom, level.clipBottom);
  }

  static double _strokeInflation(ui.Paint paint) {
    if (paint.style == ui.PaintingStyle.fill) return 0;
    final half = math.max(paint.strokeWidth, 1.0) / 2;
    return paint.strokeJoin == ui.StrokeJoin.miter
        ? half * math.max(paint.strokeMiterLimit, 1.0)
        : half;
  }

  // Whether the paint's effect can reach outside its geometry by an amount
  // the bounds cannot know.
  static bool _unboundedPaint(ui.Paint paint) =>
      paint.maskFilter != null || paint.imageFilter != null;

  // ---------------------------------------------------------------------------
  // The wrapped canvas.

  void _setTargetMatrix(Float64List matrix) {
    final applied = _syncing.appliedMatrix;
    var same = true;
    for (var i = 0; i < 16; i++) {
      if (applied[i] != matrix[i]) {
        same = false;
        break;
      }
    }
    if (same) return;
    _inverse.setValues(
      applied[0],
      applied[1],
      applied[2],
      applied[3], //
      applied[4],
      applied[5],
      applied[6],
      applied[7], //
      applied[8],
      applied[9],
      applied[10],
      applied[11], //
      applied[12],
      applied[13],
      applied[14],
      applied[15],
    );
    // The applied matrix is never singular (see _sync), so this inverts.
    _inverse.invert();
    _delta.setFrom(_inverse);
    _goal.storage.setAll(0, matrix);
    _delta.multiply(_goal);
    _syncing.canvas!.transform(_delta.storage);
    applied.setAll(0, matrix);
  }

  void _applyClips(int index) {
    final level = _levels[index];
    final target = _syncing.canvas!;
    final applied = _syncing.appliedClipCounts;
    for (var i = applied[index]; i < level.clipCount; i++) {
      final clip = level.clips[i];
      _setTargetMatrix(clip.matrix);
      switch (clip.kind) {
        case _ClipKind.rect:
          target.clipRect(
            clip.shape as ui.Rect,
            clipOp: clip.op,
            doAntiAlias: clip.antiAlias,
          );
        case _ClipKind.rrect:
          target.clipRRect(clip.shape as ui.RRect, doAntiAlias: clip.antiAlias);
        case _ClipKind.rsuperellipse:
          target.clipRSuperellipse(
            clip.shape as ui.RSuperellipse,
            doAntiAlias: clip.antiAlias,
          );
        case _ClipKind.path:
          target.clipPath(clip.shape as ui.Path, doAntiAlias: clip.antiAlias);
      }
    }
    applied[index] = level.clipCount;
  }

  // Brings the wrapped canvas to the current save stack, clips and transform.
  // Returns false when the current transform is singular, in which case the
  // draw would cover nothing and is skipped.
  bool _sync() {
    // Whatever draws through Flutter's canvas now covers the backdrop.
    _backdropIntact = false;
    final m = _top.matrix;
    if (_affine && m[0] * m[5] - m[1] * m[4] == 0) return false;
    if (!_affine) {
      final probe = vm.Matrix4.fromFloat64List(Float64List.fromList(m));
      if (probe.determinant() == 0) return false;
    }
    final synced = _syncing;
    if (identical(synced, _targetSync)) stats.stateSyncs++;
    final target = synced.canvas!;
    var kept = 0;
    final n = math.min(synced.appliedIds.length, _depth + 1);
    while (kept < n && synced.appliedIds[kept] == _levels[kept].id) {
      kept++;
    }
    if (kept == 0) {
      // Level 0 changed identity; only begin does that, which also resets.
      _resetTarget();
      kept = 1;
    }
    if (kept < synced.appliedIds.length) {
      target.restoreToCount(synced.baseSaveCount + kept);
      synced.appliedMatrix.setAll(0, synced.matrixBeforeLevel[kept]);
      synced.appliedIds.length = kept;
      synced.appliedClipCounts.length = kept;
    }
    _applyClips(kept - 1);
    for (var i = kept; i <= _depth; i++) {
      final level = _levels[i];
      while (synced.matrixBeforeLevel.length <= i) {
        synced.matrixBeforeLevel.add(Float64List(16));
      }
      // A layer's transform is set in the enclosing level, so it is what a
      // restore of this level returns to.
      if (level.isLayer) _setTargetMatrix(level.layerMatrix);
      synced.matrixBeforeLevel[i].setAll(0, synced.appliedMatrix);
      if (level.isLayer) {
        target.saveLayer(level.layerBounds, level.layerPaint!);
      } else {
        target.save();
      }
      synced.appliedIds.add(level.id);
      synced.appliedClipCounts.add(0);
      _applyClips(i);
    }
    _setTargetMatrix(m);
    return true;
  }

  // Readies the wrapped canvas for a fallback draw whose bounds are in the
  // scratch, closing the open segment first when they overlap it. Returns
  // false when the draw can be skipped.
  bool _fallback(SceneCanvasFallback reason, String call) {
    // A draw the open direct segment turned away is that segment's own, so
    // it neither closes it nor counts as drawn beside it.
    final direct = _directDraw;
    _directDraw = false;
    if (_top.emptyClip) return false;
    final counted = direct ? SceneCanvasFallback.cost : reason;
    stats.fallbacks[counted.index]++;
    stats.fallbacksByCall.update(call, (n) => n + 1, ifAbsent: () => 1);
    if (_segmentOpen && !direct) {
      if (_overlaps(_segLeft, _segTop, _segRight, _segBottom)) {
        _flushSegment();
      } else if (_passEmpty) {
        _passEmpty = false;
        _passLeft = _bLeft;
        _passTop = _bTop;
        _passRight = _bRight;
        _passBottom = _bBottom;
      } else {
        _passLeft = math.min(_passLeft, _bLeft);
        _passTop = math.min(_passTop, _bTop);
        _passRight = math.max(_passRight, _bRight);
        _passBottom = math.max(_passBottom, _bBottom);
      }
    }
    return _sync();
  }

  bool _overlaps(double l, double t, double r, double b) =>
      _bLeft < r && l < _bRight && _bTop < b && t < _bBottom;

  // Admits a GPU draw whose bounds are in the scratch, about [records]
  // records, into a segment. Returns false when it has to fall back instead,
  // which a draw for a direct segment does too (see _planSegment).
  bool _admitGpu([int records = 1]) {
    _directDraw = false;
    if (_segmentOpen &&
        !_passEmpty &&
        _overlaps(_passLeft, _passTop, _passRight, _passBottom)) {
      _flushSegment();
    }
    if (!_segmentOpen) {
      final plan = _planSegment();
      final direct = plan == _SegmentPlan.direct;
      if (!direct) {
        if (_costlySegments >= maxSegments) return false;
        _costlySegments++;
      }
      _segmentOpen = true;
      _segmentDirect = direct;
      _segmentUnits = 0;
      _passEmpty = true;
      _segLeft = _bLeft;
      _segTop = _bTop;
      _segRight = _bRight;
      _segBottom = _bBottom;
      if (direct) {
        stats.directSegments++;
      } else {
        _list.reset();
        if (plan == _SegmentPlan.measure) _openSide();
      }
    } else {
      _segLeft = math.min(_segLeft, _bLeft);
      _segTop = math.min(_segTop, _bTop);
      _segRight = math.max(_segRight, _bRight);
      _segBottom = math.max(_segBottom, _bBottom);
    }
    _segmentUnits += records;
    if (_segmentDirect) {
      _directDraw = true;
      return false;
    }
    _syncGpuClips();
    _list.blendMode = _blend2D(_callBlend);
    if (_callBlend != ui.BlendMode.srcOver) _segmentReadsBackdrop = true;
    final level = _top;
    final m = level.matrix;
    _list.setTransform(m[0], m[1], m[4], m[5], m[12], m[13]);
    if (level.hasClip) {
      _list.setLayerClip(
        level.clipLeft,
        level.clipTop,
        level.clipRight,
        level.clipBottom,
      );
    } else {
      _list.setLayerClip(1, 1, 0, 0);
    }
    return true;
  }

  // How a segment opening now should draw, going by the one opened at the
  // same point last frame: directly when that was small, on the GPU when it
  // was large, and otherwise both until its size decides at the flush.
  _SegmentPlan _planSegment() {
    final threshold = _segmentThreshold;
    if (threshold <= 0) return _SegmentPlan.gpu;
    final ordinal = _segmentRecords.length;
    final last = _lastSegmentRecords;
    if (ordinal >= last.length) return _SegmentPlan.measure;
    final records = last[ordinal];
    if (records < threshold) return _SegmentPlan.direct;
    if (records >= 2 * threshold) return _SegmentPlan.gpu;
    return _SegmentPlan.measure;
  }

  // What a draw covering w by h local units weighs against
  // minimumSegmentRecords: one per 64 by 64 device pixels. Text weighs by
  // area because the engine draws it glyph by glyph, where a cached
  // paragraph is one quad.
  int _areaUnits(double w, double h) {
    final m = _top.matrix;
    final sx = math.sqrt(m[0] * m[0] + m[1] * m[1]) * _pixelRatio;
    final sy = math.sqrt(m[4] * m[4] + m[5] * m[5]) * _pixelRatio;
    final area = w * sx * h * sy;
    return area.isFinite ? math.max(1, (area / 4096).ceil()) : 1;
  }

  // Starts recording the segment just opened into a side picture too.
  void _openSide() {
    final recorder = _sideRecorder = ui.PictureRecorder();
    _sideSync
      ..canvas = ui.Canvas(recorder)
      ..baseSaveCount = 1;
    _sideCallsStart = stats.gpuCalls;
    _sideRecordsStart = stats.gpuRecords;
    _syncing = _sideSync;
    _resetTarget();
    _syncing = _targetSync;
  }

  // Ends the side recording and returns its picture, or null when there is
  // none.
  ui.Picture? _closeSide() {
    final recorder = _sideRecorder;
    if (recorder == null) return null;
    _sideRecorder = null;
    _sideSync.canvas = null;
    return recorder.endRecording();
  }

  bool get _mirroring => _sideRecorder != null;

  // Draws a call the open segment took onto the side recording as well,
  // while the segment is small enough to be drawn directly. Call sites check
  // [_mirroring] first, so nothing is allocated otherwise.
  void _mirror(void Function(ui.Canvas canvas) draw) {
    if (_segmentUnits >= _segmentThreshold) {
      _closeSide()?.dispose();
      return;
    }
    _syncing = _sideSync;
    try {
      if (_sync()) draw(_sideSync.canvas!);
    } finally {
      _syncing = _targetSync;
    }
  }

  // [_mirror] for a shape drawPath may stand in for, which mirrors the path.
  void _mirrorShape(ui.Paint paint, void Function(ui.Canvas canvas) draw) {
    final source = _sourcePath;
    _mirror(source == null ? draw : (canvas) => canvas.drawPath(source, paint));
  }

  void _flushSegment() {
    if (!_segmentOpen) return;
    _segmentOpen = false;
    // The next segment's stencil starts clear.
    _gpuClipsDrawn = 0;
    final readsBackdrop = _segmentReadsBackdrop;
    _segmentReadsBackdrop = false;
    if (_segmentDirect) {
      // Its calls already drew; keep its size for next frame's plan.
      _segmentRecords.add(_segmentUnits);
      return;
    }
    final side = _closeSide();
    final records = _list.length;
    _segmentRecords.add(_segmentUnits);
    if (records == 0) {
      side?.dispose();
      return;
    }
    if (side != null) {
      // Too small to pay for a GPU segment, so Flutter draws its calls.
      final calls = stats.gpuCalls - _sideCallsStart;
      stats
        ..gpuCalls -= calls
        ..gpuRecords = _sideRecordsStart
        ..inlinedCalls += calls
        ..inlinedSegments += 1;
      _resetTarget();
      _backdropIntact = false;
      _wrappedCanvas.drawPicture(side);
      side.dispose();
      return;
    }
    stats.gpuDraws += _list.runCount;
    _watch
      ..reset()
      ..start();
    _backdropIntact = false;
    final segment = _renderer.renderSegment(
      _list.records,
      _rect2D(_area),
      pixelRatio: _pixelRatio,
      slot: _segmentCount++,
      bounds: Rect2D.fromLTRB(_segLeft, _segTop, _segRight, _segBottom),
      clearColor: _rgba(
        readsBackdrop ? _backdrop! : const ui.Color(0x00000000),
      ),
    );
    stats.segments++;
    if (segment == null) return;
    _resetTarget();
    _wrappedCanvas.drawImageRect(
      segment.image as ui.Image,
      _rect(segment.source),
      _rect(segment.destination),
      readsBackdrop ? _replacePaint : _compositePaint,
    );
    stats.segmentMicros += _watch.elapsedMicroseconds;
  }

  // Why a GPU call with [paint] must fall back, or null when it need not.
  // Also notes the call's blend mode for the records it admits.
  // [masked] lets a mask filter by, for a call that draws the blur itself.
  SceneCanvasFallback? _gpuBlocker(ui.Paint? paint, {bool masked = false}) {
    _callBlend = paint?.blendMode ?? ui.BlendMode.srcOver;
    if (!_gpuEnabled) return SceneCanvasFallback.call;
    final level = _top;
    if (level.layerDepth > 0) return SceneCanvasFallback.layer;
    if (level.complexClip) return SceneCanvasFallback.clip;
    if (!_affine) return SceneCanvasFallback.transform;
    if (paint != null && paint.blendMode != ui.BlendMode.srcOver) {
      // A mode reading the destination sees the true one only in the
      // frame's first segment, started as a declared, untouched backdrop.
      if (!_backdropIntact ||
          _segmentCount > 0 ||
          canvasBlendEquation(_blend2D(paint.blendMode)) == null) {
        return SceneCanvasFallback.paint;
      }
    }
    if (paint != null &&
        (paint.shader != null ||
            paint.colorFilter != null ||
            (paint.maskFilter != null && !masked) ||
            paint.imageFilter != null ||
            paint.invertColors)) {
      return SceneCanvasFallback.paint;
    }
    return null;
  }

  gpu.Texture? _textureFor(ui.Image image) => _textureOf(image);

  // The texture [image] draws from: its own, wrapped, or where the backend
  // cannot wrap images (see GpuCapabilities.imageToTexture), a copy read
  // back once. Null until the copy lands, and for good when the image
  // cannot be read, so callers fall back meanwhile.
  // TODO(scene-canvas-copy-lifetime): copies live until the collector takes
  // their image, and Flutter GPU textures report no size to it, so images
  // replaced often (a text box's per-character image) pile up GPU memory
  // for a while. Release copies no longer drawn once flutter_gpu can free a
  // texture (see GpuHost.releaseTexture).
  static gpu.Texture? _textureOf(ui.Image image) {
    final known = _wrapped[image];
    if (known != null) return known;
    if (_unwrappable[image] == true || _copying[image] == true) return null;
    final texture = gpu.gpuHost.imageToTexture(image);
    if (texture != null) return _wrapped[image] = texture;
    if (_hostWraps) {
      // A toImageSync image wraps once the raster thread has drawn it, so
      // try again on later draws. A read-back copy is no substitute here:
      // some drivers (Mali on Vulkan) read images back stale.
      // TODO(scene-canvas-deferred-race): on Vulkan a toImageSync image can
      // wrap before the raster thread has submitted its drawing (Impeller
      // submits it with the next frame), so the first frame or so samples
      // garbage. Flutter GPU work ordered on the raster thread
      // (flutter/flutter#194882) should end it; recheck on an SDK with it,
      // else hold freshly wrapped images back a frame.
      final now = _clock.elapsedMicroseconds;
      final since = _wrapFailedAt[image] ??= now;
      if (now - since > _wrapPatienceMicros) _unwrappable[image] = true;
      return null;
    }
    _copying[image] = true;
    _copyImage(image);
    return null;
  }

  // Reads [image] back into a texture of its own, with a mip chain where
  // mipmaps are sampled, as a wrapped image may carry: premultiplied like a
  // wrapped image's texture, its levels averaged directly as the engine's
  // blit averages an RGBA8 image.
  static Future<void> _copyImage(ui.Image image) async {
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bytes == null) {
        _unwrappable[image] = true;
        return;
      }
      final pixels = bytes.buffer.asUint8List(
        bytes.offsetInBytes,
        bytes.lengthInBytes,
      );
      final w = image.width, h = image.height;
      final levels = mipChainsAreSampled
          ? await generateMipChainAsync(pixels, w, h, TextureContent.data)
          : [MipLevel(w, h, pixels)];
      _wrapped[image] = uploadMipLevels(levels, w, h);
    } on Object {
      _unwrappable[image] = true;
    } finally {
      _copying[image] = false;
    }
  }

  // How Flutter samples an image drawn with [paint].
  static CanvasFilter _filterOf(ui.Paint paint) =>
      switch (paint.filterQuality) {
        ui.FilterQuality.none => CanvasFilter.nearest,
        ui.FilterQuality.low => CanvasFilter.linear,
        // The engine samples high as mipmapped linear too.
        // TODO(scene-canvas-cubic): on web, where the canvas draws high as
        // bicubic (Mitchell), sample bicubically to match it.
        ui.FilterQuality.medium ||
        ui.FilterQuality.high => CanvasFilter.mipmapped,
      };

  // ---------------------------------------------------------------------------
  // GPU-capable draws.

  @override
  void drawImageRect(ui.Image image, ui.Rect src, ui.Rect dst, ui.Paint paint) {
    var blocker = _gpuBlocker(paint);
    final texture = blocker == null ? _textureFor(image) : null;
    if (blocker == null && texture == null) {
      blocker = SceneCanvasFallback.image;
    }
    if (blocker == null) {
      if (_top.emptyClip) return;
      // Like Flutter, draw only the part of src inside the image, with dst
      // shrunk to match, rather than smearing edge texels across the rest.
      var sl = src.left, st = src.top, sr = src.right, sb = src.bottom;
      var dl = dst.left, dt = dst.top, dr = dst.right, db = dst.bottom;
      final iw = image.width.toDouble(), ih = image.height.toDouble();
      if (sl < 0 || st < 0 || sr > iw || sb > ih) {
        if (sr <= sl || sb <= st) return;
        final kx = (dr - dl) / (sr - sl), ky = (db - dt) / (sb - st);
        final cl = math.max(sl, 0.0), ct = math.max(st, 0.0);
        final cr = math.min(sr, iw), cb = math.min(sb, ih);
        if (cr <= cl || cb <= ct) return;
        dl = dst.left + (cl - sl) * kx;
        dr = dst.left + (cr - sl) * kx;
        dt = dst.top + (ct - st) * ky;
        db = dst.top + (cb - st) * ky;
        sl = cl;
        st = ct;
        sr = cr;
        sb = cb;
      }
      _localBounds(dl, dt, dr, db);
      _clipBounds();
      if (_bRight <= _bLeft || _bBottom <= _bTop) return;
      if (_admitGpu()) {
        _list.drawTextureRectComponents(
          texture!,
          sl,
          st,
          sr,
          sb,
          dl,
          dt,
          dr,
          db,
          a: paint.color.a,
          premultiplied: true,
          filter: _filterOf(paint),
        );
        stats.gpuCalls++;
        stats.gpuRecords++;
        if (_mirroring) {
          _mirror((canvas) => canvas.drawImageRect(image, src, dst, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackBounds(dst);
    if (!_fallback(blocker, 'drawImageRect')) return;
    _wrappedCanvas.drawImageRect(image, src, dst, paint);
  }

  @override
  void drawImage(ui.Image image, ui.Offset offset, ui.Paint paint) {
    final w = image.width.toDouble();
    final h = image.height.toDouble();
    drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, w, h),
      ui.Rect.fromLTWH(offset.dx, offset.dy, w, h),
      paint,
    );
  }

  // Whether a rectangle with [paint] needs antialiasing the GPU path does not
  // give it yet: an antialiased paint and an edge off the pixel grid.
  bool _needsEdgeAntialiasing(ui.Paint paint) {
    // Impeller antialiases rects analytically, so multisampling does not
    // reproduce their edges; only images are drawn without antialiasing.
    if (!paint.isAntiAlias) return false;
    final m = _top.matrix;
    if (!((m[1] == 0 && m[4] == 0) || (m[0] == 0 && m[5] == 0))) return true;
    bool onGrid(double v) {
      final px = v * _pixelRatio;
      return (px - px.roundToDouble()).abs() < 1e-3;
    }

    return !(onGrid(_bLeft) &&
        onGrid(_bTop) &&
        onGrid(_bRight) &&
        onGrid(_bBottom));
  }

  @override
  void drawRect(ui.Rect rect, ui.Paint paint) {
    // The engine draws a rect given backward or upside down as the same
    // rect, and so strokes its outline.
    final sorted = _sortedRect(rect);
    if (!identical(sorted, rect)) return drawRect(sorted, paint);
    if (paint.maskFilter != null &&
        _drawBlurredFill(rect, 0, paint, (c) => c.drawRect(rect, paint))) {
      return;
    }
    var blocker = _gpuBlocker(paint);
    if (blocker == null && _top.emptyClip) return;
    if (blocker == null &&
        paint.style != ui.PaintingStyle.fill &&
        _tessellates(paint)) {
      final scale = _deviceScale;
      if (scale == 0) return;
      // StrokeRectGeometry, its miter a bevel below the square root of two.
      final join =
          paint.strokeJoin == ui.StrokeJoin.miter &&
              paint.strokeMiterLimit + _miterLimitBias < math.sqrt2
          ? ui.StrokeJoin.bevel
          : paint.strokeJoin;
      final half = math.max(paint.strokeWidth, kMinStrokePixels / scale) / 2;
      if (_drawTessellated(
        strokedRectStrip(_rect2D(rect), half, _join2D(join), scale),
        paint,
      )) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawRect(rect, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    } else if (blocker == null && paint.style != ui.PaintingStyle.fill) {
      blocker = _shapeBlocker(paint);
      if (blocker == null) {
        if (_drawShape(rect, paint, stroke: paint.strokeWidth, (color) {
          _list.drawRect(
            _rect2D(rect),
            _rgba(color),
            strokeWidth: paint.strokeWidth,
            join: _joinOf(paint.strokeJoin),
            miterLimit: paint.strokeMiterLimit + _miterLimitBias,
          );
        })) {
          if (_mirroring) {
            _mirrorShape(paint, (canvas) => canvas.drawRect(rect, paint));
          }
          return;
        }
        blocker = SceneCanvasFallback.segments;
      }
    }
    if (blocker == null) {
      _localBounds(rect.left, rect.top, rect.right, rect.bottom);
      final antialias = _needsEdgeAntialiasing(paint);
      if (antialias &&
          _engineShapes == _EngineShapes.sdf &&
          _distanceFieldBlend(paint.blendMode)) {
        if (_drawShape(rect, paint, (color) {
          _list.drawRect(_rect2D(rect), _rgba(color), antiAlias: true);
        })) {
          if (_mirroring) {
            _mirrorShape(paint, (canvas) => canvas.drawRect(rect, paint));
          }
          return;
        }
        blocker = SceneCanvasFallback.segments;
      } else if (antialias &&
          !(_engineShapes == _EngineShapes.aliased ||
              (_engineShapes == _EngineShapes.multisampled &&
                  _renderer.multisampled) ||
              // Kept from distance fields, the engine multisamples the rect.
              (!_distanceFieldBlend(paint.blendMode) && _pathsMatch))) {
        blocker = SceneCanvasFallback.edges;
      } else if (blocker == null) {
        _clipBounds();
        if (_bRight <= _bLeft || _bBottom <= _bTop) return;
        if (_admitGpu()) {
          final color = paint.color;
          _list.drawRectComponents(
            rect.left,
            rect.top,
            rect.right,
            rect.bottom,
            color.r,
            color.g,
            color.b,
            color.a,
          );
          stats.gpuCalls++;
          stats.gpuRecords++;
          if (_mirroring) {
            _mirrorShape(paint, (canvas) => canvas.drawRect(rect, paint));
          }
          return;
        }
        blocker = SceneCanvasFallback.segments;
      }
    }
    _fallbackBounds(rect, _strokeInflation(paint));
    if (_unboundedPaint(paint)) _fallbackBounds(null);
    if (!_fallback(blocker, 'drawRect')) return;
    final source = _sourcePath;
    if (source != null) return _wrappedCanvas.drawPath(source, paint);
    _wrappedCanvas.drawRect(rect, paint);
  }

  // Why an antialiased shape drawn with [paint] cannot be drawn analytically,
  // or null when it can.
  SceneCanvasFallback? _shapeBlocker(ui.Paint paint) {
    final blocker = _gpuBlocker(paint);
    if (blocker != null) return blocker;
    if (!paint.isAntiAlias ||
        _engineShapes != _EngineShapes.sdf ||
        !_distanceFieldBlend(paint.blendMode)) {
      return SceneCanvasFallback.shape;
    }
    return null;
  }

  // Whether the engine draws a shape with [paint] as tessellated geometry
  // under multisampling, which the multisampled lane reproduces: where it
  // draws no distance fields at all, and for paints it keeps from them.
  bool _tessellates(ui.Paint paint) =>
      _pathsMatch &&
      _renderer.multisampled &&
      (_engineShapes == _EngineShapes.multisampled ||
          (_engineShapes == _EngineShapes.sdf &&
              (!paint.isAntiAlias || !_distanceFieldBlend(paint.blendMode))));

  // Whether a source of zero leaves the destination as it was in [mode], so
  // drawing nothing past a shape's edge across its bounds changes nothing.
  static bool _zeroKeepsDestination(ui.BlendMode mode) => switch (mode) {
    ui.BlendMode.srcOver ||
    ui.BlendMode.dstOver ||
    ui.BlendMode.srcATop ||
    ui.BlendMode.dstOut ||
    ui.BlendMode.xor ||
    ui.BlendMode.plus ||
    ui.BlendMode.screen ||
    ui.BlendMode.dst => true,
    _ => false,
  };

  // Draws [strip], tessellated as the engine tessellates a shape, or the
  // circle the engine antialiases analytically. Returns false when it has
  // to fall back because the frame used every segment.
  bool _drawTessellated(
    Float64List strip,
    ui.Paint paint, {
    bool stroke = false,
    bool preventOverdraw = false,
  }) {
    var alpha = paint.color.a;
    if (stroke) alpha *= strokeAlphaCoverage(paint.strokeWidth, _deviceScale);
    return _drawStrip(strip, paint.color, alpha, preventOverdraw && alpha < 1);
  }

  // Strokes [contour] as the engine strokes a path source (a stroked oval or
  // rounded rect where it draws no distance fields), blending each sample
  // once. Returns false when it has to fall back.
  bool _strokeTessellated(PathContour contour, ui.Paint paint) {
    final scale = _deviceScale;
    if (scale == 0) return true;
    final strip = strokeContours(
      [contour],
      width: math.max(paint.strokeWidth, kMinStrokePixels / scale),
      join: _join2D(paint.strokeJoin),
      cap: _cap2D(paint.strokeCap),
      miterLimit: paint.strokeMiterLimit + _miterLimitBias,
      scale: scale,
    );
    return _drawTessellated(strip, paint, stroke: true, preventOverdraw: true);
  }

  // Fills [contour], flattened as the engine flattens a convex path source,
  // as a fan. Returns false when it has to fall back.
  bool _fillConvexTessellated(PathContour contour, ui.Paint paint) {
    final scale = _deviceScale;
    if (scale == 0) return true;
    final polygon = flattenContour(contour, scale);
    final count = polygon.length ~/ 2;
    if (count < 3) return true;
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (var i = 0; i < polygon.length; i += 2) {
      left = math.min(left, polygon[i]);
      right = math.max(right, polygon[i]);
      top = math.min(top, polygon[i + 1]);
      bottom = math.max(bottom, polygon[i + 1]);
    }
    final pad = 1 / scale;
    _localBounds(left - pad, top - pad, right + pad, bottom + pad);
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    if (!_admitGpu(count - 2)) return false;
    final triangles = Int32List((count - 2) * 3);
    for (var i = 0; i < count - 2; i++) {
      triangles
        ..[i * 3] = 0
        ..[i * 3 + 1] = i + 1
        ..[i * 3 + 2] = i + 2;
    }
    final color = paint.color;
    _list.drawTrianglesComponents(
      polygon,
      triangles,
      color.r,
      color.g,
      color.b,
      color.a,
    );
    stats.gpuCalls++;
    stats.gpuRecords += count - 2;
    return true;
  }

  // Whether the engine draws shapes in [mode] with distance fields, which
  // spread coverage over the shape's bounds; the modes that would change
  // pixels outside the shape there are tessellated instead
  // (Canvas::IsCompatibleWithSDFRendering).
  static bool _distanceFieldBlend(ui.BlendMode mode) => switch (mode) {
    ui.BlendMode.clear ||
    ui.BlendMode.src ||
    ui.BlendMode.srcIn ||
    ui.BlendMode.dstIn ||
    ui.BlendMode.srcOut ||
    ui.BlendMode.dstATop ||
    ui.BlendMode.plus ||
    ui.BlendMode.modulate => false,
    _ => true,
  };

  // dart:ui stores the miter limit less its 4.0 default, and its getter
  // returns the stored value without adding the default back, so a default
  // paint reads 0 where the engine uses 4. Calibrated from a fresh paint, so
  // this stays right if the getter is fixed.
  // TODO(scene-canvas-miter): drop once Paint.strokeMiterLimit reads back
  // what was set on every supported Flutter version.
  static final double _miterLimitBias = 4.0 - ui.Paint().strokeMiterLimit;

  static CanvasStrokeJoin _joinOf(ui.StrokeJoin join) => switch (join) {
    ui.StrokeJoin.miter => CanvasStrokeJoin.miter,
    ui.StrokeJoin.bevel => CanvasStrokeJoin.bevel,
    ui.StrokeJoin.round => CanvasStrokeJoin.round,
  };

  // Admits an analytic shape covering [bounds] (local, before stroke and
  // antialiasing padding) and lets [draw] write it with the paint's color.
  // [stroke] is the stroke width, or null for a fill. Returns false when it
  // has to fall back because the frame used every segment.
  bool _drawShape(
    ui.Rect bounds,
    ui.Paint paint,
    void Function(ui.Color color) draw, {
    double? stroke,
  }) {
    final m = _top.matrix;
    final scale = math.min(
      math.sqrt(m[0] * m[0] + m[1] * m[1]),
      math.sqrt(m[4] * m[4] + m[5] * m[5]),
    );
    // Half the stroke (at least a pixel), plus a pixel of antialiasing, plus
    // a pixel of slack.
    final pixel = scale > 0 ? 1 / (scale * _pixelRatio) : 0.0;
    final halfStroke = stroke == null ? 0.0 : math.max(stroke, pixel) / 2;
    final pad = halfStroke + 2 * pixel;
    _localBounds(
      bounds.left - pad,
      bounds.top - pad,
      bounds.right + pad,
      bounds.bottom + pad,
    );
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    if (!_admitGpu()) return false;
    draw(paint.color);
    stats.gpuCalls++;
    stats.gpuRecords++;
    return true;
  }

  // Whether triangulated path fills here reproduce the engine's edges: both
  // multisampled, or both aliased.
  bool get _pathsMatch =>
      (_enginePaths == _EngineShapes.multisampled && _renderer.multisampled) ||
      (_enginePaths == _EngineShapes.aliased && !_renderer.multisampled);

  static final Expando<_PathCache> _pathCaches = Expando(
    'SceneCanvas path contours',
  );

  // Recovering a path costs dozens of metric queries a segment (hundreds
  // for a curve), so a frame spends about this long on it. A path that
  // outlasts the rest of the budget falls back and resumes in later frames.
  // TODO(scene-canvas-curves): a curve's fit runs whole, so a frame can
  // overshoot by one curve, up to about 6 ms for detailed SVG icons drawn
  // 600 px wide (the curves that land off their true ends). Make those
  // cheaper, or yield inside recoverCurve.
  static const int _pathBudgetMicros = 2000;
  int _pathMicros = 0;
  int _pathBudgetFrame = -1;
  bool _resumedThisFrame = false;
  final Stopwatch _pathWatch = Stopwatch();

  // Recoveries cut short by a frame's budget, by content key, least
  // recently resumed first.
  static final Map<int, _PendingPath> _pendingPaths = {};
  static const int _maxPendingPaths = 32;

  // A costly path whose geometry changes every frame starts a recovery each
  // frame that never resumes. Frames in a row that dropped such a recovery
  // count up, and past a few, new recoveries get only a small budget, which
  // cheap paths still finish in while the churning ones fall back.
  static int _churnFrames = 0;
  static const int _churnLimit = 3;
  static const int _churnBudgetMicros = 200;

  // The path's contours, recovered or cached, or null while its recovery
  // waits for frame budget.
  _PathCache? _contoursOf(ui.Path path) {
    final fingerprint = _pathFingerprint(path);
    final cached = _pathCaches[path];
    if (cached != null && _sameFingerprint(cached.fingerprint, fingerprint)) {
      return cached;
    }
    // A path rebuilt every frame with the same geometry is a new object, so
    // look its contents up too.
    final key = Object.hashAll(fingerprint);
    final shared = _pathsByContent.remove(key);
    if (shared != null && _sameFingerprint(shared.fingerprint, fingerprint)) {
      _pathsByContent[key] = shared;
      _pathCaches[path] = shared;
      return shared;
    }
    // A rect, an oval or a round rect is read at once.
    final quick = _quickShape(path, fingerprint);
    if (quick != null) {
      stats.pathsRecovered++;
      return _pathCaches[path] = quick;
    }
    if (_pathBudgetFrame != _frame) {
      _pathBudgetFrame = _frame;
      _pathMicros = 0;
      _resumedThisFrame = false;
      // Recoveries nothing asked for last frame were abandoned.
      final before = _pendingPaths.length;
      _pendingPaths.removeWhere((_, p) => p.frame < _frame - 1);
      final abandoned = before - _pendingPaths.length;
      stats.pathsAbandoned += abandoned;
      _churnFrames = abandoned > 0
          ? _churnFrames + 1
          : math.max(0, _churnFrames - 1);
    }
    var pending = _pendingPaths.remove(key);
    if (pending != null &&
        !_sameFingerprint(pending.fingerprint, fingerprint)) {
      pending = null;
    }
    pending?.frame = _frame;
    // The first recovery resumed in a frame gets a slice whatever the frame
    // has spent, so paths drawn after per-frame ones still finish.
    final slice = pending != null && !_resumedThisFrame
        ? _pathBudgetMicros ~/ 2
        : 0;
    var limit = math.max(_pathBudgetMicros - _pathMicros, slice);
    if (pending == null && _churnFrames >= _churnLimit) {
      limit = math.min(limit, _churnBudgetMicros);
    }
    if (limit <= 0) {
      if (pending != null) _pendingPaths[key] = pending;
      return null;
    }
    _pathWatch
      ..reset()
      ..start();
    final recovery =
        pending?.recovery ??
        PathRecovery(
          path,
          metrics: _fingerprintMetrics,
          bounds: _rect2D(_fingerprintBounds),
        );
    final done = recovery.resume(_pathWatch, limit);
    final micros = _pathWatch.elapsedMicroseconds;
    _pathMicros += micros;
    if (pending != null) _resumedThisFrame = true;
    stats.pathsRecovered++;
    stats.pathRecoveryMicros += micros;
    final spent = (pending?.micros ?? 0) + micros;
    if (!done) {
      _pendingPaths[key] = (pending ?? _PendingPath(fingerprint, recovery))
        ..micros = spent
        ..frame = _frame;
      if (_pendingPaths.length > _maxPendingPaths) {
        _pendingPaths.remove(_pendingPaths.keys.first);
      }
      return null;
    }
    final contours = recovery.contours;
    final polygons = contours != null && contours.every((c) => c.isPolygon)
        ? [for (final c in contours) c.points]
        : null;
    final cache = _PathCache(
      fingerprint,
      contours,
      rect: polygons == null ? null : _rectOrNull(rectOfPolygons(polygons)),
      // SkPath::isLine needs exactly a move and a line, so no close.
      // TODO(scene-canvas-lines): a contour with collinear interior points
      // also recovers as two points, but the engine draws it as a path.
      line: polygons == null || contours!.length != 1 || contours.single.closed
          ? null
          : lineOfPolygons(polygons),
      oval: contours == null ? null : _rectOrNull(ovalOfContours(contours)),
      roundRect: contours == null
          ? null
          : _rrectOrNull(roundRectOfContours(contours)),
      hidesContours: hidesContours(path, contours),
    );
    _pathCaches[path] = cache;
    // Paths cheaper to recover than to look up, such as polylines rebuilt
    // with new geometry every frame, would only push out costly ones.
    if (spent >= _contentCacheMicros) {
      _pathsByContent[key] = cache;
      if (_pathsByContent.length > _maxPathsByContent) {
        _pathsByContent.remove(_pathsByContent.keys.first);
      }
    }
    return cache;
  }

  // The fill's triangles at [scale] under the fill rule, each list indexing
  // the matching entry of the cache's fillVertices, or null when it cannot
  // be triangulated. Curves flatten by scale, so a curved path is
  // triangulated again when its scale changes. Disjoint simple polygons ear
  // clip directly; anything else resolves into simple rings first, up to
  // [_maxResolvedVertices].
  List<Int32List>? _fillTriangles(
    _PathCache cache,
    double scale,
    bool evenOdd,
  ) {
    final contours = cache.contours!;
    if (cache.fillPolygons != null &&
        cache.fillEvenOdd == evenOdd &&
        (cache.isPolygon || cache.fillScale == scale)) {
      return cache.fillTriangles;
    }
    final polygons = [for (final c in contours) flattenContour(c, scale)];
    cache
      ..fillScale = scale
      ..fillEvenOdd = evenOdd
      ..fillPolygons = polygons;
    final fill = fillTriangles(
      polygons,
      evenOdd: evenOdd,
      maxResolvedVertices: _maxResolvedVertices,
    );
    cache.fillVertices = fill?.vertices ?? polygons;
    return cache.fillTriangles = fill?.triangles;
  }

  // The most vertices a fill resolves through resolveFill, whose cost grows
  // with their square; larger fills fall back.
  static const int _maxResolvedVertices = 8192;

  // Matrix::GetMaxBasisLengthXY of the device transform: the scale the
  // engine flattens curves and divides joins at.
  double get _deviceScale {
    final m = _top.matrix;
    final basis = m[1] == 0 && m[4] == 0
        ? math.max(m[0].abs(), m[5].abs())
        : math.sqrt(
            math.max(m[0] * m[0] + m[1] * m[1], m[4] * m[4] + m[5] * m[5]),
          );
    return basis * _pixelRatio;
  }

  // Recovered contours by fingerprint, least recently used first.
  static final Map<int, _PathCache> _pathsByContent = {};
  static const int _maxPathsByContent = 256;
  static const int _contentCacheMicros = 50;

  // Bounds, fill type, and per contour its length, closedness and one point,
  // which change when a mutable path is rebuilt.
  // The rect, oval or round rect with circular corners [path] is, or null
  // for any other path, which is recovered segment by segment.
  //
  // Those shapes are most of what widgets paint as paths (clips, cards,
  // shadows), and recovering one costs hundreds of metric queries for its
  // corners. Here each candidate is built the way the framework builds it and
  // taken when its fingerprint and a few more points along it are the
  // path's, bit for bit. A round rect's radii come from where the path
  // starts to hold a point moved in from each corner of its bounds.
  static _PathCache? _quickShape(ui.Path path, Float64List fingerprint) {
    final bounds = _fingerprintBounds;
    // One closed contour.
    if (fingerprint.length != 9 ||
        fingerprint[6] != 1 ||
        bounds.isEmpty ||
        !bounds.isFinite) {
      return null;
    }
    final metric = _fingerprintMetrics.single;
    bool isIt(ui.Path candidate) {
      candidate.fillType = path.fillType;
      final metrics = candidate.computeMetrics().toList();
      if (metrics.length != 1) return false;
      final other = metrics.single;
      if (other.length != metric.length || !other.isClosed) return false;
      for (final at in const [0.3719, 0.113, 0.627, 0.871]) {
        final a = metric.getTangentForOffset(metric.length * at);
        final b = other.getTangentForOffset(other.length * at);
        if (a == null || b == null || a.position != b.position) return false;
      }
      return candidate.getBounds() == bounds;
    }

    final shape = _rect2D(bounds);
    if (isIt(ui.Path()..addRect(bounds))) {
      return _PathCache(fingerprint, [
        PathContour(
          Float64List.fromList([
            bounds.left, bounds.top, bounds.right, bounds.top, //
            bounds.right, bounds.bottom, bounds.left, bounds.bottom, //
          ]),
          const [PathVerb.line, PathVerb.line, PathVerb.line],
          Float64List(3),
          closed: true,
        ),
      ], rect: bounds);
    }
    if (isIt(ui.Path()..addOval(bounds))) {
      return _PathCache(fingerprint, [ellipseContour(shape)], oval: bounds);
    }
    // The radius of the corner at ([x], [y]), going in by ([dx], [dy]): a
    // point a little way in along the diagonal is outside the path until
    // it passes the corner's arc.
    final most = bounds.shortestSide / 2;
    double radius(double x, double y, double dx, double dy) {
      bool holds(double d) => path.contains(ui.Offset(x + dx * d, y + dy * d));
      if (holds(most * 1e-6)) return 0;
      if (!holds(most)) return -1;
      var outside = 0.0, inside = most;
      for (var i = 0; i < 24; i++) {
        final middle = (outside + inside) / 2;
        if (holds(middle)) {
          inside = middle;
        } else {
          outside = middle;
        }
      }
      // The arc crosses the diagonal at r (1 - sqrt(1/2)) from the corner.
      final r = inside / (1 - math.sqrt1_2);
      // Radii are mostly round numbers.
      final rounded = (r * 8).roundToDouble() / 8;
      return (rounded - r).abs() <= 1e-3 * math.max(1, r) ? rounded : r;
    }

    final topLeft = radius(bounds.left, bounds.top, 1, 1);
    final topRight = radius(bounds.right, bounds.top, -1, 1);
    final bottomRight = radius(bounds.right, bounds.bottom, -1, -1);
    final bottomLeft = radius(bounds.left, bounds.bottom, 1, -1);
    if (topLeft < 0 || topRight < 0 || bottomRight < 0 || bottomLeft < 0) {
      return null;
    }
    final rrect = ui.RRect.fromRectAndCorners(
      bounds,
      topLeft: ui.Radius.circular(topLeft),
      topRight: ui.Radius.circular(topRight),
      bottomRight: ui.Radius.circular(bottomRight),
      bottomLeft: ui.Radius.circular(bottomLeft),
    );
    if (!isIt(ui.Path()..addRRect(rrect))) return null;
    return _PathCache(fingerprint, [
      roundRectContour(_rrect2D(rrect)),
    ], roundRect: rrect);
  }

  static Float64List _pathFingerprint(ui.Path path) {
    final bounds = _fingerprintBounds = path.getBounds();
    final values = <double>[
      bounds.left,
      bounds.top,
      bounds.right,
      bounds.bottom,
      path.fillType.index.toDouble(),
    ];
    final metrics = _fingerprintMetrics..clear();
    for (final metric in path.computeMetrics()) {
      metrics.add(metric);
      final probe = metric.getTangentForOffset(metric.length * 0.3719);
      values
        ..add(metric.length)
        ..add(metric.isClosed ? 1 : 0)
        ..add(probe?.position.dx ?? 0)
        ..add(probe?.position.dy ?? 0);
    }
    return Float64List.fromList(values);
  }

  // The last fingerprinted path's bounds and metrics, which recovering it
  // reuses rather than measuring it again.
  static ui.Rect _fingerprintBounds = ui.Rect.zero;
  static final List<ui.PathMetric> _fingerprintMetrics = [];

  static bool _sameFingerprint(Float64List a, Float64List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Strokes the path's recovered contours the way Flutter's canvas strokes
  // a path, as a multisampled triangle strip. Returns false when it has to
  // fall back because the frame used every segment.
  bool _strokeContours(ui.Path path, _PathCache cache, ui.Paint paint) {
    final scale = _deviceScale;
    final width = paint.strokeWidth;
    if (scale == 0 || width < 0) return true;
    final alpha = paint.color.a * strokeAlphaCoverage(width, scale);
    final drawn = math.max(width, kMinStrokePixels / scale);
    final miterLimit = paint.strokeMiterLimit + _miterLimitBias;

    // StrokeSegmentsGeometry::GetStrokeCoverage, plus a pixel of slack.
    var radius = 0.5;
    if (paint.strokeCap == ui.StrokeCap.square) radius *= math.sqrt2;
    if (paint.strokeJoin == ui.StrokeJoin.miter) {
      radius = math.max(radius, miterLimit * 0.5);
    }
    final pad = radius * drawn + 1 / scale;
    final bounds = path.getBounds();
    _localBounds(
      bounds.left - pad,
      bounds.top - pad,
      bounds.right + pad,
      bounds.bottom + pad,
    );
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    if (!_admitGpu()) return false;
    // Overlapping parts of a translucent stroke must blend once; an opaque
    // one blends to the same color however often it covers a sample.
    final preventOverdraw = alpha < 1;
    if (preventOverdraw && !_list.canPreventOverdraw) {
      _flushSegment();
      if (!_admitGpu()) return false;
    }

    final key = cache.strokeKey;
    var strip = cache.strip;
    if (strip == null ||
        key[0] != drawn ||
        key[1] != paint.strokeJoin.index ||
        key[2] != paint.strokeCap.index ||
        key[3] != miterLimit ||
        key[4] != scale) {
      strip = cache.strip = strokeContours(
        cache.contours!,
        width: drawn,
        join: _join2D(paint.strokeJoin),
        cap: _cap2D(paint.strokeCap),
        miterLimit: miterLimit,
        scale: scale,
      );
      key
        ..[0] = drawn
        ..[1] = paint.strokeJoin.index.toDouble()
        ..[2] = paint.strokeCap.index.toDouble()
        ..[3] = miterLimit
        ..[4] = scale;
    }
    final color = paint.color;
    stats.gpuCalls++;
    stats.gpuRecords += _list.drawTriangleStripComponents(
      strip,
      color.r,
      color.g,
      color.b,
      alpha,
      preventOverdraw: preventOverdraw,
    );
    return true;
  }

  double? _strokeOf(ui.Paint paint) =>
      paint.style == ui.PaintingStyle.fill ? null : paint.strokeWidth;

  // Fills the whole clip with a solid color through the GPU, for drawColor
  // and drawPaint. Returns false when it has to fall back.
  bool _fillClip(ui.Color color) {
    if (_top.emptyClip) return true;
    final level = _top;
    _bLeft = _area.left;
    _bTop = _area.top;
    _bRight = _area.right;
    _bBottom = _area.bottom;
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    final l = _bLeft, t = _bTop, r = _bRight, b = _bBottom;
    if (!_admitGpu()) return false;
    // The fill is in base space, so draw it untransformed.
    _list.setTransform(1, 0, 0, 1, 0, 0);
    if (level.hasClip) _list.setLayerClip(l, t, r, b);
    _list.drawRectComponents(l, t, r, b, color.r, color.g, color.b, color.a);
    stats.gpuCalls++;
    stats.gpuRecords++;
    return true;
  }

  @override
  void drawColor(ui.Color color, ui.BlendMode blendMode) {
    final blocker = blendMode == ui.BlendMode.srcOver
        ? _gpuBlocker(null)
        : SceneCanvasFallback.paint;
    if (blocker == null && _fillClip(color)) {
      if (_mirroring) _mirror((canvas) => canvas.drawColor(color, blendMode));
      return;
    }
    _fallbackBounds(null);
    final reason = blocker ?? SceneCanvasFallback.segments;
    if (!_fallback(reason, 'drawColor')) return;
    _wrappedCanvas.drawColor(color, blendMode);
  }

  @override
  void drawPaint(ui.Paint paint) {
    final blocker = _gpuBlocker(paint);
    if (blocker == null && _fillClip(paint.color)) {
      if (_mirroring) _mirror((canvas) => canvas.drawPaint(paint));
      return;
    }
    _fallbackBounds(null);
    final reason = blocker ?? SceneCanvasFallback.segments;
    if (!_fallback(reason, 'drawPaint')) return;
    _wrappedCanvas.drawPaint(paint);
  }

  @override
  void drawRawAtlas(
    ui.Image atlas,
    Float32List rstTransforms,
    Float32List rects,
    Int32List? colors,
    ui.BlendMode? blendMode,
    ui.Rect? cullRect,
    ui.Paint paint,
  ) {
    var blocker = _gpuBlocker(paint);
    if (blocker == null &&
        colors != null &&
        blendMode != ui.BlendMode.modulate) {
      blocker = SceneCanvasFallback.paint;
    }
    final texture = blocker == null ? _textureFor(atlas) : null;
    if (blocker == null && texture == null) {
      blocker = SceneCanvasFallback.image;
    }
    if (blocker == null) {
      if (_top.emptyClip) return;
      if (!_atlasBounds(rstTransforms, rects)) return;
      if (_admitGpu(rects.length ~/ 4)) {
        final before = _list.length;
        _list
          ..save()
          ..opacity(paint.color.a)
          ..drawAtlas(
            texture!,
            rstTransforms,
            rects,
            colors: colors,
            premultiplied: true,
            filter: _filterOf(paint),
          )
          ..restore();
        stats.gpuCalls++;
        stats.gpuRecords += _list.length - before;
        if (_mirroring) {
          _mirror(
            (canvas) => canvas.drawRawAtlas(
              atlas,
              rstTransforms,
              rects,
              colors,
              blendMode,
              cullRect,
              paint,
            ),
          );
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackBounds(cullRect);
    if (!_fallback(blocker, 'drawRawAtlas')) return;
    _wrappedCanvas.drawRawAtlas(
      atlas,
      rstTransforms,
      rects,
      colors,
      blendMode,
      cullRect,
      paint,
    );
  }

  // Sets the bounds scratch to the clipped base-space box of every sprite in
  // an atlas draw. Returns false when nothing is visible.
  bool _atlasBounds(Float32List transforms, Float32List rects) {
    final m = _top.matrix;
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    final count = rects.length ~/ 4;
    for (var i = 0; i < count; i++) {
      final r = i * 4;
      final w = rects[r + 2] - rects[r];
      final h = rects[r + 3] - rects[r + 1];
      final scos = transforms[r], ssin = transforms[r + 1];
      final tx = transforms[r + 2], ty = transforms[r + 3];
      for (var corner = 0; corner < 4; corner++) {
        final u = corner.isEven ? 0.0 : w;
        final v = corner < 2 ? 0.0 : h;
        final x = scos * u - ssin * v + tx;
        final y = ssin * u + scos * v + ty;
        final px = m[0] * x + m[4] * y + m[12];
        final py = m[1] * x + m[5] * y + m[13];
        if (px < left) left = px;
        if (px > right) right = px;
        if (py < top) top = py;
        if (py > bottom) bottom = py;
      }
    }
    _bLeft = left;
    _bTop = top;
    _bRight = right;
    _bBottom = bottom;
    _clipBounds();
    return _bRight > _bLeft && _bBottom > _bTop;
  }

  @override
  void drawAtlas(
    ui.Image atlas,
    List<ui.RSTransform> transforms,
    List<ui.Rect> rects,
    List<ui.Color>? colors,
    ui.BlendMode? blendMode,
    ui.Rect? cullRect,
    ui.Paint paint,
  ) {
    final count = rects.length;
    final rst = Float32List(count * 4);
    final rectData = Float32List(count * 4);
    for (var i = 0; i < count; i++) {
      final t = transforms[i];
      final r = rects[i];
      rst
        ..[i * 4] = t.scos
        ..[i * 4 + 1] = t.ssin
        ..[i * 4 + 2] = t.tx
        ..[i * 4 + 3] = t.ty;
      rectData
        ..[i * 4] = r.left
        ..[i * 4 + 1] = r.top
        ..[i * 4 + 2] = r.right
        ..[i * 4 + 3] = r.bottom;
    }
    Int32List? colorData;
    if (colors != null) {
      colorData = Int32List(count);
      for (var i = 0; i < count; i++) {
        colorData[i] = colors[i].toARGB32();
      }
    }
    drawRawAtlas(atlas, rst, rectData, colorData, blendMode, cullRect, paint);
  }

  // ---------------------------------------------------------------------------
  // Fallback-only draws.

  void _fallbackDraw(ui.Rect? bounds, ui.Paint? paint) {
    final inflate = paint == null ? 0.0 : _strokeInflation(paint);
    _fallbackBounds(
      paint != null && _unboundedPaint(paint) ? null : bounds,
      inflate,
    );
  }

  // The engine's line where it draws no distance field (LineGeometry), in
  // local coordinates, or null when its hairline snapping cannot be mapped
  // back here.
  Float64List? _lineStrip(ui.Offset p1, ui.Offset p2, ui.Paint paint) {
    final scale = _deviceScale;
    if (scale == 0) return Float64List(0);
    final width = paint.strokeWidth;
    final half = math.max(width, kMinStrokePixels / scale) * 0.5;
    final m = _top.matrix;
    if (width != 0 || m[1] != 0 || m[4] != 0) {
      return lineStrip(
        p1.dx,
        p1.dy,
        p2.dx,
        p2.dy,
        half,
        _cap2D(paint.strokeCap),
        scale,
      );
    }
    // A hairline under a translate and scale snaps to half pixels in device
    // space, where it draws a half pixel to each side (or, round capped,
    // the half width in local units, as the engine sizes it).
    final pr = _pixelRatio;
    if (m[0] == 0 || m[5] == 0) return null;
    var x0 = (m[0] * p1.dx + m[12]) * pr, y0 = (m[5] * p1.dy + m[13]) * pr;
    var x1 = (m[0] * p2.dx + m[12]) * pr, y1 = (m[5] * p2.dy + m[13]) * pr;
    double toHalf(double v) => v.truncateToDouble() + 0.5;
    if ((x0 - x1).abs() < 1e-3) {
      x0 = toHalf(x0);
      x1 = x0;
    } else if ((y0 - y1).abs() < 1e-3) {
      y0 = toHalf(y0);
      y1 = y0;
    }
    final device = lineStrip(
      x0,
      y0,
      x1,
      y1,
      paint.strokeCap == ui.StrokeCap.round ? half : 0.5,
      _cap2D(paint.strokeCap),
      1,
    );
    for (var i = 0; i < device.length; i += 2) {
      device[i] = (device[i] / pr - m[12]) / m[0];
      device[i + 1] = (device[i + 1] / pr - m[13]) / m[5];
    }
    return device;
  }

  @override
  void drawLine(ui.Offset p1, ui.Offset p2, ui.Paint paint) {
    var blocker = _shapeBlocker(paint);
    if (_gpuBlocker(paint) == null && _tessellates(paint)) {
      if (_top.emptyClip) return;
      final strip = _lineStrip(p1, p2, paint);
      if (strip == null) {
        blocker = SceneCanvasFallback.shape;
      } else if (_drawTessellated(strip, paint, stroke: true)) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawLine(p1, p2, paint));
        }
        return;
      } else {
        blocker = SceneCanvasFallback.segments;
      }
    } else if (blocker == null) {
      if (_top.emptyClip) return;
      final extent = paint.strokeCap == ui.StrokeCap.butt
          ? 0.0
          : paint.strokeWidth / 2;
      if (_drawShape(
        ui.Rect.fromPoints(p1, p2).inflate(extent),
        paint,
        stroke: paint.strokeWidth,
        (color) => _list.drawLineComponents(
          p1.dx,
          p1.dy,
          p2.dx,
          p2.dy,
          _rgba(color),
          width: paint.strokeWidth,
          cap: _cap2D(paint.strokeCap),
        ),
      )) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawLine(p1, p2, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    // A line is always a stroke, whatever the paint's style.
    _fallbackBounds(
      _unboundedPaint(paint) ? null : ui.Rect.fromPoints(p1, p2),
      math.max(paint.strokeWidth, 1.0) / 2,
    );
    if (!_fallback(blocker, 'drawLine')) return;
    final source = _sourcePath;
    if (source != null) return _wrappedCanvas.drawPath(source, paint);
    _wrappedCanvas.drawLine(p1, p2, paint);
  }

  // [rect] with its edges in order.
  static ui.Rect _sortedRect(ui.Rect rect) {
    if (!(rect.left > rect.right || rect.top > rect.bottom)) return rect;
    return ui.Rect.fromLTRB(
      math.min(rect.left, rect.right),
      math.min(rect.top, rect.bottom),
      math.max(rect.left, rect.right),
      math.max(rect.top, rect.bottom),
    );
  }

  // [rrect] with its edges in order, the radii staying at their named
  // corners, which is how the engine reads one given backward or upside down.
  // ui.RRect.scaleRadii needs it, since it scales by a negative side.
  static ui.RRect _sortedRRect(ui.RRect rrect) {
    if (!(rrect.left > rrect.right || rrect.top > rrect.bottom)) return rrect;
    return ui.RRect.fromLTRBAndCorners(
      math.min(rrect.left, rrect.right),
      math.min(rrect.top, rrect.bottom),
      math.max(rrect.left, rrect.right),
      math.max(rrect.top, rrect.bottom),
      topLeft: rrect.tlRadius,
      topRight: rrect.trRadius,
      bottomRight: rrect.brRadius,
      bottomLeft: rrect.blRadius,
    );
  }

  @override
  void drawRRect(ui.RRect rrect, ui.Paint paint) {
    final sorted = _sortedRRect(rrect);
    if (!identical(sorted, rrect)) return drawRRect(sorted, paint);
    // Flutter's display list draws these as a rect and an oval, judged after
    // the radii are scaled to fit (RoundRect::IsRect and IsOval).
    final scaled = rrect.scaleRadii();
    if (!scaled.outerRect.isEmpty) {
      if ((scaled.tlRadiusX <= 0 || scaled.tlRadiusY <= 0) &&
          (scaled.trRadiusX <= 0 || scaled.trRadiusY <= 0) &&
          (scaled.blRadiusX <= 0 || scaled.blRadiusY <= 0) &&
          (scaled.brRadiusX <= 0 || scaled.brRadiusY <= 0)) {
        drawRect(rrect.outerRect, paint);
        return;
      }
      bool near(double a, double b) => (a - b).abs() <= 1e-3;
      if (near(scaled.tlRadiusX, scaled.trRadiusX) &&
          near(scaled.tlRadiusX, scaled.brRadiusX) &&
          near(scaled.tlRadiusX, scaled.blRadiusX) &&
          near(scaled.tlRadiusY, scaled.trRadiusY) &&
          near(scaled.tlRadiusY, scaled.brRadiusY) &&
          near(scaled.tlRadiusY, scaled.blRadiusY) &&
          near(scaled.tlRadiusX, scaled.width / 2) &&
          near(scaled.tlRadiusY, scaled.height / 2)) {
        drawOval(rrect.outerRect, paint);
        return;
      }
    }
    // The engine blurs a round rect with one corner radius in closed form.
    if (paint.maskFilter != null &&
        scaled.tlRadiusX == scaled.tlRadiusY &&
        scaled.tlRadiusX == scaled.trRadiusX &&
        scaled.tlRadiusX == scaled.trRadiusY &&
        scaled.tlRadiusX == scaled.brRadiusX &&
        scaled.tlRadiusX == scaled.brRadiusY &&
        scaled.tlRadiusX == scaled.blRadiusX &&
        scaled.tlRadiusX == scaled.blRadiusY &&
        _drawBlurredFill(
          scaled.outerRect,
          scaled.tlRadiusX,
          paint,
          (c) => c.drawRRect(rrect, paint),
        )) {
      return;
    }
    var blocker = _shapeBlocker(paint);
    if (blocker == null && !DrawList2D.supportsRRect(_rrect2D(rrect))) {
      blocker = SceneCanvasFallback.shape;
    }
    if (_gpuBlocker(paint) == null && _tessellates(paint)) {
      if (_top.emptyClip) return;
      // The engine fills one with the same radii at every corner as its
      // own strip, any other as its path, and strokes its path.
      final r = rrect.scaleRadii();
      final bool drew;
      if (paint.style != ui.PaintingStyle.fill) {
        drew = _strokeTessellated(roundRectContour(_rrect2D(r)), paint);
      } else if (r.tlRadiusX == r.trRadiusX &&
          r.tlRadiusX == r.blRadiusX &&
          r.tlRadiusX == r.brRadiusX &&
          r.tlRadiusY == r.trRadiusY &&
          r.tlRadiusY == r.blRadiusY &&
          r.tlRadiusY == r.brRadiusY) {
        drew = _drawTessellated(
          filledRoundRectStrip(
            _rect2D(r.outerRect),
            r.tlRadiusX,
            r.tlRadiusY,
            _deviceScale,
          ),
          paint,
        );
      } else {
        drew = _fillConvexTessellated(roundRectContour(_rrect2D(r)), paint);
      }
      if (drew) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawRRect(rrect, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    } else if (blocker == null) {
      if (_top.emptyClip) return;
      if (_drawShape(
        rrect.outerRect,
        paint,
        stroke: _strokeOf(paint),
        (color) => _list.drawRRect(
          _rrect2D(rrect),
          _rgba(color),
          strokeWidth: _strokeOf(paint),
        ),
      )) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawRRect(rrect, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackDraw(rrect.outerRect, paint);
    if (!_fallback(blocker, 'drawRRect')) return;
    final source = _sourcePath;
    if (source != null) return _wrappedCanvas.drawPath(source, paint);
    _wrappedCanvas.drawRRect(rrect, paint);
  }

  @override
  void drawDRRect(ui.RRect outer, ui.RRect inner, ui.Paint paint) {
    // The ring between them, through the path lane. An inner shape the
    // outer does not hold is left for the canvas to decide.
    if (outer.outerRect.contains(inner.outerRect.topLeft) &&
        outer.outerRect.contains(inner.outerRect.bottomRight)) {
      return _asSourceCall(
        'drawDRRect',
        (canvas) => canvas.drawDRRect(outer, inner, paint),
        () => drawPath(
          ui.Path()
            ..fillType = ui.PathFillType.evenOdd
            ..addRRect(outer)
            ..addRRect(inner),
          paint,
        ),
      );
    }
    _fallbackDraw(outer.outerRect, paint);
    if (!_fallback(SceneCanvasFallback.call, 'drawDRRect')) return;
    _wrappedCanvas.drawDRRect(outer, inner, paint);
  }

  // A superellipse draws as the engine draws it: filled through its
  // distance field (a quadrant a shape when the corners differ), or with
  // the engine's sampled strip where it tessellates, and stroked as the
  // path the display list builds for it. One without radii is a rect, and
  // one that is all corner an oval.
  @override
  void drawRSuperellipse(ui.RSuperellipse rsuperellipse, ui.Paint paint) {
    void source(ui.Canvas canvas) =>
        canvas.drawRSuperellipse(rsuperellipse, paint);
    final rect = rsuperellipse.outerRect;
    final uniform = DrawList2D.supportsRSuperellipse(_rse2D(rsuperellipse));
    final w = rect.width.abs(), h = rect.height.abs();
    final radius = uniform
        ? math.min(rsuperellipse.tlRadiusX, math.min(w, h) / 2)
        : 0.0;
    if (!rect.isEmpty) {
      bool empty(double x, double y) => x <= 0 || y <= 0;
      if (empty(rsuperellipse.tlRadiusX, rsuperellipse.tlRadiusY) &&
          empty(rsuperellipse.trRadiusX, rsuperellipse.trRadiusY) &&
          empty(rsuperellipse.blRadiusX, rsuperellipse.blRadiusY) &&
          empty(rsuperellipse.brRadiusX, rsuperellipse.brRadiusY)) {
        return _asSourceCall(
          'drawRSuperellipse',
          source,
          () => drawRect(rect, paint),
        );
      }
      if (uniform &&
          (radius - w / 2).abs() <= 1e-3 &&
          (radius - h / 2).abs() <= 1e-3) {
        return _asSourceCall(
          'drawRSuperellipse',
          source,
          () => drawOval(rect, paint),
        );
      }
    }
    final fill = paint.style == ui.PaintingStyle.fill;
    // Filled where the engine tessellates it, with its own sampled strip.
    if (fill && _gpuBlocker(paint) == null && _tessellates(paint)) {
      if (_top.emptyClip) return;
      final strip = uniform
          ? superellipseFillStrip(
              rect.center.dx,
              rect.center.dy,
              w / 2,
              h / 2,
              radius,
            )
          : superellipseFillStripOf(_rse2D(rsuperellipse));
      if (_drawTessellated(strip, paint)) {
        if (_mirroring) _mirrorShape(paint, source);
        return;
      }
      _fallbackDraw(rect, paint);
      if (!_fallback(SceneCanvasFallback.segments, 'drawRSuperellipse')) {
        return;
      }
      return source(_wrappedCanvas);
    }
    var blocker = fill
        ? _shapeBlocker(paint)
        : _gpuBlocker(paint) ??
              (_pathsMatch ? null : SceneCanvasFallback.shape);
    if (blocker == null) {
      if (_top.emptyClip) return;
      final bool drew;
      if (paint.style == ui.PaintingStyle.fill) {
        drew = _drawShape(
          rect,
          paint,
          stroke: null,
          (color) =>
              _list.drawRSuperellipse(_rse2D(rsuperellipse), _rgba(color)),
        );
      } else {
        final scale = _deviceScale;
        if (scale == 0) return;
        final width = paint.strokeWidth;
        final alpha = paint.color.a * strokeAlphaCoverage(width, scale);
        final strip = strokeContours(
          [
            if (uniform)
              superellipseContour(
                rect.center.dx,
                rect.center.dy,
                w / 2,
                h / 2,
                radius,
              )
            else
              superellipseContourOf(_rse2D(rsuperellipse)),
          ],
          width: math.max(width, kMinStrokePixels / scale),
          join: _join2D(paint.strokeJoin),
          cap: _cap2D(paint.strokeCap),
          miterLimit: paint.strokeMiterLimit + _miterLimitBias,
          scale: scale,
        );
        drew = _drawStrip(strip, paint.color, alpha, alpha < 1);
      }
      if (drew) {
        if (_mirroring) _mirrorShape(paint, source);
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackDraw(rect, paint);
    if (!_fallback(blocker, 'drawRSuperellipse')) return;
    source(_wrappedCanvas);
  }

  @override
  void drawOval(ui.Rect rect, ui.Paint paint) {
    final sorted = _sortedRect(rect);
    if (!identical(sorted, rect)) return drawOval(sorted, paint);
    // The engine blurs a circle in closed form, and any other oval as a path.
    if (paint.maskFilter != null &&
        (rect.width - rect.height).abs() <= 1e-3 &&
        _drawBlurredFill(
          rect,
          rect.width / 2,
          paint,
          (c) => c.drawOval(rect, paint),
        )) {
      return;
    }
    var blocker = _shapeBlocker(paint);
    if (_gpuBlocker(paint) == null && _tessellates(paint)) {
      if (_top.emptyClip) return;
      final stroke = paint.style != ui.PaintingStyle.fill;
      // A circle when it can be, as the engine's DrawOval decides.
      if (isSquareAsFloats(_rect2D(rect)) &&
          (!stroke || paint.strokeWidth < rect.width)) {
        return _asSourceCall(
          'drawOval',
          (canvas) => canvas.drawOval(rect, paint),
          () => drawCircle(rect.center, rect.width / 2, paint),
        );
      }
      final drew = stroke
          ? _strokeTessellated(ellipseContour(_rect2D(rect)), paint)
          : _drawTessellated(
              filledEllipseStrip(_rect2D(rect), _deviceScale),
              paint,
            );
      if (drew) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawOval(rect, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    } else if (blocker == null) {
      if (_top.emptyClip) return;
      if (_drawShape(
        rect,
        paint,
        stroke: _strokeOf(paint),
        (color) => _list.drawOval(
          _rect2D(rect),
          _rgba(color),
          strokeWidth: _strokeOf(paint),
        ),
      )) {
        if (_mirroring) {
          _mirrorShape(paint, (canvas) => canvas.drawOval(rect, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackDraw(rect, paint);
    if (!_fallback(blocker, 'drawOval')) return;
    final source = _sourcePath;
    if (source != null) return _wrappedCanvas.drawPath(source, paint);
    _wrappedCanvas.drawOval(rect, paint);
  }

  @override
  void drawCircle(ui.Offset c, double radius, ui.Paint paint) {
    if (paint.maskFilter != null &&
        _drawBlurredFill(
          ui.Rect.fromCircle(center: c, radius: radius),
          radius,
          paint,
          (canvas) => canvas.drawCircle(c, radius, paint),
        )) {
      return;
    }
    var blocker = _shapeBlocker(paint);
    if (_gpuBlocker(paint) == null && _tessellates(paint)) {
      // The engine antialiases circles analytically over the polygon it
      // tessellates a pixel past the edge (CircleGeometry). Past the edge
      // the shape's quad draws nothing, which leaves the destination as it
      // was in most modes; in a mode that changes it under a zero source,
      // the circle draws only where that polygon, marked in the stencil,
      // covers each sample, as the engine's does.
      if (_top.emptyClip) return;
      final stroke = _strokeOf(paint);
      final masked = !_zeroKeepsDestination(paint.blendMode);
      final scale = _deviceScale;
      final pixel = scale > 0 ? 1 / scale : 0.0;
      final polygon = !masked || scale == 0
          ? null
          : stroke == null
          ? filledCircleStrip(c.dx, c.dy, radius + pixel, scale)
          // LineGeometry::ComputePixelHalfWidth, then the padding.
          : strokedCircleStrip(
              c.dx,
              c.dy,
              radius,
              math.max(stroke, pixel) / 2 + pixel,
              scale,
            );
      if (_drawShape(
        ui.Rect.fromCircle(center: c, radius: radius),
        paint,
        stroke: stroke,
        (color) {
          if (polygon == null) {
            _list.drawAnalyticCircle(
              c.dx,
              c.dy,
              radius,
              _rgba(color),
              strokeWidth: stroke,
            );
            return;
          }
          final records = _list.records;
          final level = records.clipLevel;
          records.clipWrite = 1;
          _list.drawTriangleStripComponents(polygon, 1, 1, 1, 1);
          records
            ..clipLevel = level + 1
            ..clipWrite = 0;
          _list.drawAnalyticCircle(
            c.dx,
            c.dy,
            radius,
            _rgba(color),
            strokeWidth: stroke,
          );
          records.clipWrite = -1;
          _list.drawTriangleStripComponents(polygon, 1, 1, 1, 1);
          records
            ..clipLevel = level
            ..clipWrite = 0;
        },
      )) {
        if (_mirroring) {
          _mirror((canvas) => canvas.drawCircle(c, radius, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    } else if (blocker == null) {
      if (_top.emptyClip) return;
      if (_drawShape(
        ui.Rect.fromCircle(center: c, radius: radius),
        paint,
        stroke: _strokeOf(paint),
        (color) => _list.drawCircleComponents(
          c.dx,
          c.dy,
          radius,
          _rgba(color),
          strokeWidth: _strokeOf(paint),
        ),
      )) {
        if (_mirroring) {
          _mirror((canvas) => canvas.drawCircle(c, radius, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackDraw(ui.Rect.fromCircle(center: c, radius: radius), paint);
    if (!_fallback(blocker, 'drawCircle')) return;
    _wrappedCanvas.drawCircle(c, radius, paint);
  }

  @override
  void drawArc(
    ui.Rect rect,
    double startAngle,
    double sweepAngle,
    bool useCenter,
    ui.Paint paint,
  ) {
    void source(ui.Canvas canvas) =>
        canvas.drawArc(rect, startAngle, sweepAngle, useCenter, paint);
    final arc = CanvasArc.fromRadians(
      _rect2D(rect),
      startAngle,
      sweepAngle,
      useCenter,
    );
    final stroke = paint.style == ui.PaintingStyle.stroke;
    final wide =
        stroke && paint.strokeWidth > math.max(rect.width, rect.height);
    // The engine strokes a whole uncentered arc as its oval.
    if (stroke && !wide && !useCenter && arc.isFullCircle) {
      return _asSourceCall('drawArc', source, () => drawOval(rect, paint));
    }
    var blocker = _gpuBlocker(paint);
    if (blocker == null && !_pathsMatch) blocker = SceneCanvasFallback.shape;
    if (blocker == null) {
      if (_top.emptyClip) return;
      final scale = _deviceScale;
      if (scale == 0) return;
      // The engine's own arc geometry (Canvas::DrawArc): filled, a stroke
      // wider than the oval filled as a sector of the widened oval, a
      // circular uncentered stroke tessellated with its caps, or else the
      // path stroker run along the arc.
      final Float64List strip;
      var alpha = paint.color.a;
      var preventOverdraw = false;
      if (!stroke) {
        strip = filledArcStrip(arc, scale: scale);
      } else if (wide) {
        final grown = rect.inflate(paint.strokeWidth * 0.5);
        strip = filledArcStrip(
          CanvasArc(_rect2D(grown), arc.start, arc.sweep, true),
          scale: scale,
        );
      } else if (!useCenter && arc.isCircle) {
        final width = paint.strokeWidth;
        alpha *= strokeAlphaCoverage(width, scale);
        strip = strokedArcStrip(
          arc,
          halfWidth: math.max(width, kMinStrokePixels / scale) * 0.5,
          cap: _cap2D(paint.strokeCap),
          scale: scale,
        );
        preventOverdraw =
            alpha < 1 && arcCapsOverlap(arc, width, _cap2D(paint.strokeCap));
      } else {
        final width = paint.strokeWidth;
        alpha *= strokeAlphaCoverage(width, scale);
        strip = strokeArc(
          arc,
          width: math.max(width, kMinStrokePixels / scale),
          join: _join2D(paint.strokeJoin),
          cap: _cap2D(paint.strokeCap),
          miterLimit: paint.strokeMiterLimit + _miterLimitBias,
          scale: scale,
        );
        // A stroked path blends each sample once.
        preventOverdraw = alpha < 1;
      }
      if (_drawStrip(strip, paint.color, alpha, preventOverdraw)) {
        if (_mirroring) _mirror(source);
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackDraw(rect, paint);
    if (!_fallback(blocker, 'drawArc')) return;
    source(_wrappedCanvas);
  }

  // Draws [strip], a triangle strip in local coordinates, multisampled in
  // [color] at [alpha], blending each sample once when [preventOverdraw].
  // Returns false when it has to fall back because the frame used every
  // segment.
  bool _drawStrip(
    Float64List strip,
    ui.Color color,
    double alpha,
    bool preventOverdraw,
  ) {
    if (strip.length < 6) return true;
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (var i = 0; i < strip.length; i += 2) {
      left = math.min(left, strip[i]);
      right = math.max(right, strip[i]);
      top = math.min(top, strip[i + 1]);
      bottom = math.max(bottom, strip[i + 1]);
    }
    final pad = 1 / _deviceScale;
    _localBounds(left - pad, top - pad, right + pad, bottom + pad);
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    if (!_admitGpu()) return false;
    if (preventOverdraw && !_list.canPreventOverdraw) {
      _flushSegment();
      if (!_admitGpu()) return false;
    }
    stats.gpuCalls++;
    stats.gpuRecords += _list.drawTriangleStripComponents(
      strip,
      color.r,
      color.g,
      color.b,
      alpha,
      preventOverdraw: preventOverdraw,
    );
    return true;
  }

  // The path a shape call stands in for, drawn instead if the shape falls
  // back.
  ui.Path? _sourcePath;

  // The canvas call a drawPath stands in for, with its name: drawn instead
  // when the path falls back or is mirrored, so the call stays itself off the
  // GPU and in the stats.
  void Function(ui.Canvas canvas)? _sourceCall;
  String? _sourceCallName;

  void _asSourceCall(
    String name,
    void Function(ui.Canvas canvas) call,
    void Function() draw,
  ) {
    _sourceCall = call;
    _sourceCallName = name;
    try {
      draw();
    } finally {
      _sourceCall = null;
      _sourceCallName = null;
    }
  }

  void _asSourcePath(ui.Path path, void Function() draw) {
    _sourcePath = path;
    try {
      draw();
    } finally {
      _sourcePath = null;
    }
  }

  @override
  void drawPath(ui.Path path, ui.Paint paint) {
    final source =
        _sourceCall ?? (ui.Canvas canvas) => canvas.drawPath(path, paint);
    final name = _sourceCallName ?? 'drawPath';
    var blocker = _gpuBlocker(paint);
    if (blocker == null) {
      if (_top.emptyClip) return;
      final cache = _contoursOf(path);
      final fill = paint.style == ui.PaintingStyle.fill;
      // DisplayListBuilder::DrawPath draws a rect (filled, or stroked and
      // closed), a rounded rect, an oval and a line as their own calls,
      // whatever the paint.
      // A fallback replays [path] itself, since recovered geometry carries
      // float noise that flips samples under MSAA.
      // A path holding contours its metrics skip is none of those shapes,
      // and its stroke would draw them as dots.
      final hidden = cache?.hidesContours ?? false;
      if (!hidden &&
          cache?.rect != null &&
          (fill || cache!.fingerprint[6] == 1)) {
        return _asSourcePath(path, () => drawRect(cache!.rect!, paint));
      }
      if (!hidden && cache?.roundRect != null) {
        return _asSourcePath(path, () => drawRRect(cache!.roundRect!, paint));
      }
      if (!hidden && cache?.oval != null) {
        return _asSourcePath(path, () => drawOval(cache!.oval!, paint));
      }
      if (!hidden && cache?.line != null) {
        final (x0, y0, x1, y1) = cache!.line!;
        return _asSourcePath(
          path,
          () => drawLine(ui.Offset(x0, y0), ui.Offset(x1, y1), paint),
        );
      }
      if (!_pathsMatch || cache?.contours == null || (hidden && !fill)) {
        blocker = SceneCanvasFallback.shape;
      } else if (!fill) {
        if (_strokeContours(path, cache!, paint)) {
          if (_mirroring) _mirror(source);
          return;
        }
        blocker = SceneCanvasFallback.segments;
      } else {
        final triangles = _fillTriangles(
          cache!,
          _deviceScale,
          path.fillType == ui.PathFillType.evenOdd,
        );
        if (triangles == null) {
          blocker = SceneCanvasFallback.shape;
        } else {
          final bounds = path.getBounds();
          _localBounds(bounds.left, bounds.top, bounds.right, bounds.bottom);
          // A pixel of slack for edge samples.
          _bLeft -= 1;
          _bTop -= 1;
          _bRight += 1;
          _bBottom += 1;
          _clipBounds();
          if (_bRight <= _bLeft || _bBottom <= _bTop) return;
          var triangleCount = 0;
          for (final list in triangles) {
            triangleCount += list.length ~/ 3;
          }
          if (_admitGpu(triangleCount)) {
            final color = paint.color;
            final polygons = cache.fillVertices!;
            var records = 0;
            for (var i = 0; i < polygons.length; i++) {
              _list.drawTrianglesComponents(
                polygons[i],
                triangles[i],
                color.r,
                color.g,
                color.b,
                color.a,
              );
              records += triangles[i].length ~/ 3;
            }
            stats.gpuCalls++;
            stats.gpuRecords += records;
            if (_mirroring) _mirror(source);
            return;
          }
          blocker = SceneCanvasFallback.segments;
        }
      }
    }
    _fallbackDraw(path.getBounds(), paint);
    if (!_fallback(blocker, name)) return;
    source(_wrappedCanvas);
  }

  @override
  void drawImageNine(
    ui.Image image,
    ui.Rect center,
    ui.Rect dst,
    ui.Paint paint,
  ) {
    var blocker = _gpuBlocker(paint);
    final texture = blocker == null ? _textureFor(image) : null;
    if (blocker == null && texture == null) {
      blocker = SceneCanvasFallback.image;
    }
    if (blocker == null) {
      if (_top.emptyClip || dst.isEmpty) return;
      _localBounds(dst.left, dst.top, dst.right, dst.bottom);
      _clipBounds();
      if (_bRight <= _bLeft || _bBottom <= _bTop) return;
      if (_admitGpu()) {
        // As the engine does: the center rounds to whole texels, and each
        // patch draws as a strict image rect, sampling no neighbor's texels.
        final xs = _nineSlices(
          center.left.roundToDouble(),
          center.right.roundToDouble(),
          image.width.toDouble(),
          dst.left,
          dst.right,
        );
        final ys = _nineSlices(
          center.top.roundToDouble(),
          center.bottom.roundToDouble(),
          image.height.toDouble(),
          dst.top,
          dst.bottom,
        );
        // The engine samples nine-patches at most linearly, never mipmapped.
        final filter = paint.filterQuality == ui.FilterQuality.none
            ? CanvasFilter.nearest
            : CanvasFilter.linear;
        for (var yi = 0; yi < ys.length; yi += 4) {
          for (var xi = 0; xi < xs.length; xi += 4) {
            // An empty patch draws nothing, as an empty image rect does.
            if (xs[xi + 2] <= xs[xi] ||
                ys[yi + 2] <= ys[yi] ||
                xs[xi + 3] <= xs[xi + 1] ||
                ys[yi + 3] <= ys[yi + 1]) {
              continue;
            }
            _list.drawTextureRectComponents(
              texture!,
              xs[xi],
              ys[yi],
              xs[xi + 2],
              ys[yi + 2],
              xs[xi + 1],
              ys[yi + 1],
              xs[xi + 3],
              ys[yi + 3],
              a: paint.color.a,
              premultiplied: true,
              filter: filter,
              strict: true,
            );
            stats.gpuRecords++;
          }
        }
        stats.gpuCalls++;
        if (_mirroring) {
          _mirror((canvas) => canvas.drawImageNine(image, center, dst, paint));
        }
        return;
      }
      blocker = SceneCanvasFallback.segments;
    }
    _fallbackDraw(dst, paint);
    if (!_fallback(blocker, 'drawImageNine')) return;
    _wrappedCanvas.drawImageNine(image, center, dst, paint);
  }

  // One axis of a nine-patch as the engine slices it: (source start,
  // destination start, source end, destination end) per slice, the image
  // edges [center0] and [center1] from its 0 to [size] mapped onto [dst0]
  // to [dst1]. One slice when the sizes match, two when the edges fill the
  // destination (scaled to meet), else three with the middle stretched.
  static List<double> _nineSlices(
    double center0,
    double center1,
    double size,
    double dst0,
    double dst1,
  ) {
    final destination = dst1 - dst0;
    if (size == destination) return [0, dst0, size, dst1];
    final edge0 = center0, edge1 = size - center1;
    final edges = edge0 + edge1;
    if (edges >= destination) {
      final middle = dst0 + destination * edge0 / edges;
      return [0, dst0, center0, middle, center1, middle, size, dst1];
    }
    final middle0 = dst0 + edge0, middle1 = dst1 - edge1;
    return [
      0, dst0, center0, middle0, //
      center0, middle0, center1, middle1, //
      center1, middle1, size, dst1, //
    ];
  }

  @override
  void drawPicture(ui.Picture picture) {
    _fallbackBounds(null);
    if (!_fallback(SceneCanvasFallback.call, 'drawPicture')) return;
    _wrappedCanvas.drawPicture(picture);
  }

  @override
  void drawParagraph(ui.Paragraph paragraph, ui.Offset offset) {
    // Empty text draws nothing, and reports the lowest float as its longest
    // line, which is no width to size a box by.
    final longestLine = paragraph.longestLine;
    if (longestLine < -1e30) return;
    // Glyphs can overhang the line box, so pad by half a line.
    final pad = (paragraph.height / 2).ceilToDouble();
    final width = paragraph.width.isFinite
        ? paragraph.width
        : math.max(0.0, longestLine);
    if (_gpuBlocker(null) == null &&
        !_top.emptyClip &&
        _drawCachedText(paragraph, offset, width, pad)) {
      if (_mirroring) {
        _mirror((canvas) => canvas.drawParagraph(paragraph, offset));
      }
      return;
    }
    _fallbackBounds(
      ui.Rect.fromLTWH(offset.dx, offset.dy, width, paragraph.height),
      pad,
    );
    if (!_fallback(SceneCanvasFallback.call, 'drawParagraph')) return;
    _wrappedCanvas.drawParagraph(paragraph, offset);
  }

  static final Expando<_ParagraphCache> _paragraphCaches = Expando(
    'SceneCanvas paragraph cache',
  );

  // A text raster's longest side, where the device's largest texture allows
  // it, and its most pixels. A long line is wide and short, so the side
  // limit alone would turn away text that costs little.
  static const int _maxTextSide = 8192;
  static const int _maxTextArea = 2048 * 2048;
  static final int _textSideLimit = math.min(
    _maxTextSide,
    gpu.gpuContext.maxTextureSize,
  );
  static const int _maxTextRasters = 4;
  static const int _maxTextSightings = 8;

  // Draws [paragraph] from a cached rasterization inside the open segment.
  // Returns false when no rasterization is ready yet, so the call falls back.
  //
  // Text is rasterized with the device-space transform and subpixel phase it
  // is drawn at, and drawn back pixel for pixel when those still match, which
  // reproduces drawing it directly, rotated text included. Otherwise it draws
  // resampled from its latest rasterization, and is rasterized again once the
  // new transform and phase have held for two frames (so moving labels do not
  // cost a rasterization every frame), or sooner when the scale has drifted
  // far enough that resampling would blur or alias.
  bool _drawCachedText(
    ui.Paragraph paragraph,
    ui.Offset offset,
    double width,
    double pad,
  ) {
    if (!_affine || !width.isFinite) return false;
    var cache = _paragraphCaches[paragraph];
    if (cache == null ||
        cache.width != width ||
        cache.height != paragraph.height) {
      cache?.dispose();
      // The lines' own extents, which are narrower than a paragraph laid
      // out to fill a column and wider than one whose text overflows it.
      var left = double.infinity, right = double.negativeInfinity;
      for (final line in paragraph.computeLineMetrics()) {
        left = math.min(left, line.left);
        right = math.max(right, line.left + line.width);
      }
      if (!(left <= right && left.isFinite && right.isFinite)) {
        left = 0;
        right = width;
      }
      cache = _paragraphCaches[paragraph] = _ParagraphCache(
        width,
        paragraph.height,
        left,
        right,
      );
    }
    final units = _areaUnits(cache.right - cache.left, paragraph.height);
    final m = _top.matrix;
    final dpr = _pixelRatio;
    final a = m[0] * dpr, b = m[1] * dpr, c = m[4] * dpr, d = m[5] * dpr;
    final tx = m[12] * dpr, ty = m[13] * dpr;
    final det = a * d - b * c;
    if (det == 0) return false;
    // The padded box in device pixels.
    final l = offset.dx + cache.left - pad, t = offset.dy - pad;
    final r = offset.dx + cache.right + pad;
    final bt = offset.dy + paragraph.height + pad;
    var minX = double.infinity, minY = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (var corner = 0; corner < 4; corner++) {
      final x = corner.isEven ? l : r;
      final y = corner < 2 ? t : bt;
      final px = a * x + c * y + tx;
      final py = b * x + d * y + ty;
      minX = math.min(minX, px);
      maxX = math.max(maxX, px);
      minY = math.min(minY, py);
      maxY = math.max(maxY, py);
    }
    final originX = minX.floorToDouble(), originY = minY.floorToDouble();
    // Quantized so float noise does not read as movement.
    final phaseX = ((minX - originX) * 64).round() / 64;
    final phaseY = ((minY - originY) * 64).round() / 64;
    // Also turns away a box that is not finite, which has no whole size.
    final spanX = maxX - originX, spanY = maxY - originY;
    final side = _textSideLimit - 1;
    if (!(spanX <= side &&
        spanY <= side &&
        (spanX + 1) * (spanY + 1) <= _maxTextArea)) {
      return false;
    }
    final pixelWidth = spanX.ceil() + 1;
    final pixelHeight = spanY.ceil() + 1;

    final rasters = cache.rasters;

    // Adopt finished rasterizations. One becomes adoptable only after the
    // raster thread has drawn it, so never in the frame it was made.
    for (var i = rasters.length - 1; i >= 0; i--) {
      final raster = rasters[i];
      if (raster.texture != null || raster.frame == _frame) continue;
      final texture = _textureOf(raster.image);
      if (texture != null) {
        raster.texture = texture;
      } else if (_unwrappable[raster.image] == true) {
        // Neither wrapped nor copied.
        raster.image.dispose();
        rasters.removeAt(i);
      }
    }

    // How long this transform and phase have held.
    _TextSighting? sighting;
    for (final candidate in cache.sightings) {
      if (candidate.a == a &&
          candidate.b == b &&
          candidate.c == c &&
          candidate.d == d &&
          candidate.phaseX == phaseX &&
          candidate.phaseY == phaseY) {
        sighting = candidate;
        break;
      }
    }
    if (sighting == null) {
      if (cache.sightings.length < _maxTextSightings) {
        sighting = _TextSighting();
        cache.sightings.add(sighting);
      } else {
        sighting = cache.sightings.reduce(
          (x, y) => x.lastFrame <= y.lastFrame ? x : y,
        )..lastFrame = -1;
      }
      sighting
        ..a = a
        ..b = b
        ..c = c
        ..d = d
        ..phaseX = phaseX
        ..phaseY = phaseY;
    }
    if (sighting.lastFrame != _frame) {
      sighting.streak = sighting.lastFrame == _frame - 1
          ? sighting.streak + 1
          : 0;
      sighting.lastFrame = _frame;
    }

    _TextRaster? exact;
    _TextRaster? latest;
    var keyed = false;
    for (final raster in rasters) {
      if (raster.matches(a, b, c, d, phaseX, phaseY)) {
        keyed = true;
        if (raster.texture != null) exact = raster;
      }
      if (raster.texture != null &&
          (latest == null || raster.frame > latest.frame)) {
        latest = raster;
      }
    }

    if (!keyed) {
      var rasterize = latest == null || sighting.streak >= 2;
      if (!rasterize && _frame - cache.lastRasterFrame >= 8) {
        // Resampling across a large scale change blurs or aliases.
        final ratio = math.sqrt(
          det.abs() / (latest.a * latest.d - latest.b * latest.c).abs(),
        );
        rasterize = ratio > 1.5 || ratio < 1 / 1.5;
      }
      if (rasterize) {
        if (rasters.length >= _maxTextRasters) {
          final oldest = rasters.reduce(
            (x, y) => x.lastUsed <= y.lastUsed ? x : y,
          );
          oldest.image.dispose();
          rasters.remove(oldest);
          if (identical(oldest, latest)) latest = null;
        }
        final rasterStart = _watch.elapsedMicroseconds;
        _watch.start();
        final rasterX = tx - originX, rasterY = ty - originY;
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder)
          ..transform(
            Float64List.fromList([
              a, b, 0, 0, //
              c, d, 0, 0, //
              0, 0, 1, 0, //
              rasterX, rasterY, 0, 1, //
            ]),
          )
          ..drawParagraph(paragraph, offset);
        final picture = recorder.endRecording();
        rasters.add(
          _TextRaster(
            image: picture.toImageSync(pixelWidth, pixelHeight),
            a: a,
            b: b,
            c: c,
            d: d,
            phaseX: phaseX,
            phaseY: phaseY,
            tx: rasterX,
            ty: rasterY,
            offsetX: offset.dx,
            offsetY: offset.dy,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            frame: _frame,
          )..lastUsed = _frame,
        );
        picture.dispose();
        cache.lastRasterFrame = _frame;
        stats.textRasterMicros += _watch.elapsedMicroseconds - rasterStart;
      }
    }

    final source = exact ?? latest;
    if (source == null) return false;
    source.lastUsed = _frame;
    final pw = source.pixelWidth.toDouble();
    final ph = source.pixelHeight.toDouble();
    // Raster pixel q maps to local p = linear^-1 (q - t), moves by the change
    // in offset, then goes to base space through the current transform.
    final double ma, mb, mc, md, mx, my;
    if (exact != null) {
      // Pixel for pixel, at the whole-pixel corner.
      ma = 1 / dpr;
      mb = 0;
      mc = 0;
      md = 1 / dpr;
      mx = originX / dpr;
      my = originY / dpr;
    } else {
      final sd = source.a * source.d - source.b * source.c;
      final ia = source.d / sd, ib = -source.b / sd;
      final ic = -source.c / sd, id = source.a / sd;
      // K = L * inverse(linear), in device pixels.
      final ka = a * ia + c * ib, kb = b * ia + d * ib;
      final kc = a * ic + c * id, kd = b * ic + d * id;
      ma = ka / dpr;
      mb = kb / dpr;
      mc = kc / dpr;
      md = kd / dpr;
      // The raster holds the paragraph at its own offset; move it to this
      // draw's offset in local space before the current transform.
      final shiftX = offset.dx - source.offsetX;
      final shiftY = offset.dy - source.offsetY;
      mx =
          (tx - (ka * source.tx + kc * source.ty) + a * shiftX + c * shiftY) /
          dpr;
      my =
          (ty - (kb * source.tx + kd * source.ty) + b * shiftX + d * shiftY) /
          dpr;
    }
    // The quad's box in base space.
    _bLeft = double.infinity;
    _bTop = double.infinity;
    _bRight = double.negativeInfinity;
    _bBottom = double.negativeInfinity;
    for (var corner = 0; corner < 4; corner++) {
      final x = corner.isEven ? 0.0 : pw;
      final y = corner < 2 ? 0.0 : ph;
      final bx = ma * x + mc * y + mx;
      final by = mb * x + md * y + my;
      _bLeft = math.min(_bLeft, bx);
      _bRight = math.max(_bRight, bx);
      _bTop = math.min(_bTop, by);
      _bBottom = math.max(_bBottom, by);
    }
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    if (!_admitGpu(units)) return false;
    _list
      ..setTransform(ma, mb, mc, md, mx, my)
      ..drawTextureRectComponents(
        source.texture!,
        0,
        0,
        pw,
        ph,
        0,
        0,
        pw,
        ph,
        premultiplied: true,
        filter: exact != null ? CanvasFilter.nearest : CanvasFilter.linear,
      );
    stats.gpuCalls++;
    stats.gpuRecords++;
    stats.cachedText++;
    return true;
  }

  @override
  void drawPoints(
    ui.PointMode pointMode,
    List<ui.Offset> points,
    ui.Paint paint,
  ) {
    // As the canvas draws them: dots, separate lines between pairs, or a
    // run of separate lines.
    switch (pointMode) {
      case ui.PointMode.points:
        if (_gpuBlocker(paint) == null && _pathsMatch) {
          if (_top.emptyClip) return;
          if (_drawDots(points, paint)) {
            if (_mirroring) {
              _mirror((canvas) => canvas.drawPoints(pointMode, points, paint));
            }
            return;
          }
        }
        var left = double.infinity, top = double.infinity;
        var right = double.negativeInfinity, bottom = double.negativeInfinity;
        for (final p in points) {
          left = math.min(left, p.dx);
          top = math.min(top, p.dy);
          right = math.max(right, p.dx);
          bottom = math.max(bottom, p.dy);
        }
        if (left > right) return;
        _fallbackBounds(
          ui.Rect.fromLTRB(left, top, right, bottom),
          math.max(paint.strokeWidth, 1.0),
        );
        if (!_fallback(SceneCanvasFallback.call, 'drawPoints')) return;
        _wrappedCanvas.drawPoints(pointMode, points, paint);
      case ui.PointMode.lines:
        for (var i = 0; i + 1 < points.length; i += 2) {
          drawLine(points[i], points[i + 1], paint);
        }
      case ui.PointMode.polygon:
        for (var i = 0; i + 1 < points.length; i++) {
          drawLine(points[i], points[i + 1], paint);
        }
    }
  }

  // Draws dots as the engine's point field does (PointFieldGeometry): a
  // circle tessellated like its filled circles for round caps, else a
  // square, at least half a device pixel in radius, as one multisampled
  // strip that blends overlapping dots twice, as the engine does. Returns
  // false when it has to fall back.
  bool _drawDots(List<ui.Offset> points, ui.Paint paint) {
    final scale = _deviceScale;
    // A dot without width draws nothing on the engine.
    if (points.isEmpty || scale == 0 || paint.strokeWidth <= 0) return true;
    final xy = Float64List(points.length * 2);
    for (var i = 0; i < points.length; i++) {
      xy[i * 2] = points[i].dx;
      xy[i * 2 + 1] = points[i].dy;
    }
    final strip = dotStrip(
      xy,
      math.max(paint.strokeWidth / 2, 0.5 / scale),
      round: paint.strokeCap == ui.StrokeCap.round,
      scale: scale,
    );
    return _drawStrip(strip, paint.color, paint.color.a, false);
  }

  @override
  void drawRawPoints(
    ui.PointMode pointMode,
    Float32List points,
    ui.Paint paint,
  ) {
    drawPoints(pointMode, [
      for (var i = 0; i + 1 < points.length; i += 2)
        ui.Offset(points[i], points[i + 1]),
    ], paint);
  }

  @override
  void drawVertices(
    ui.Vertices vertices,
    ui.BlendMode blendMode,
    ui.Paint paint,
  ) {
    _fallbackBounds(null);
    if (!_fallback(SceneCanvasFallback.call, 'drawVertices')) return;
    _wrappedCanvas.drawVertices(vertices, blendMode, paint);
  }

  // The engine draws a shadow as its path filled in a tonal color, moved
  // down by the occluder's height and blurred by a Gaussian as wide
  // (DlDispatcherBase::drawShadow). For a rect, a round rect with one corner
  // radius and a circle that blur is a closed form this renderer draws too.
  // Any other path's shadow is a mesh of the engine's own and falls back.
  @override
  void drawShadow(
    ui.Path path,
    ui.Color color,
    double elevation,
    bool transparentOccluder,
  ) {
    var blocker = SceneCanvasFallback.call;
    if (_gpuBlocker(null) == null && _engineShadows == true) {
      if (_top.emptyClip) return;
      final drew = _drawShadowShape(path, color, elevation);
      if (drew == true) {
        if (_mirroring) {
          _mirror(
            (canvas) =>
                canvas.drawShadow(path, color, elevation, transparentOccluder),
          );
        }
        return;
      }
      if (drew == false) blocker = SceneCanvasFallback.segments;
    }
    _fallbackBounds(null);
    if (!_fallback(blocker, 'drawShadow')) return;
    _wrappedCanvas.drawShadow(path, color, elevation, transparentOccluder);
  }

  // The device pixel ratio the engine scales a shadow's height by, which is
  // the implicit view's whatever the canvas draws into.
  static double get _shadowPixelRatio =>
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0;

  // The color the engine draws a shadow of [color] in, straight alpha: a
  // quarter of its alpha, toned by its luminance (SkShadowUtils'
  // ComputeTonalColors, as the engine ports it).
  static Rgba _shadowColor(ui.Color color) {
    final argb = color.toARGB32();
    final r = ((argb >> 16) & 0xFF) / 255, g = ((argb >> 8) & 0xFF) / 255;
    final b = (argb & 0xFF) / 255;
    final a = ((argb >> 24) & 0xFF) / 255 * 0.25;
    final highest = math.max(math.max(r, g), b);
    final lowest = math.min(math.min(r, g), b);
    final luminance = (lowest + highest) * 0.5;
    final alphaAdjust = (2.6 + (-2.66667 + 1.06667 * a) * a) * a;
    final colorAlpha =
        (alphaAdjust *
                (3.544762 + (-4.891428 + 2.3466 * luminance) * luminance) *
                luminance)
            .clamp(0.0, 1.0);
    final greyscaleAlpha = (a * (1 - 0.4 * luminance)).clamp(0.0, 1.0);
    final colorScale = colorAlpha * (1 - greyscaleAlpha);
    final tonalAlpha = colorScale + greyscaleAlpha;
    final scale = tonalAlpha != 0 ? colorScale / tonalAlpha : 0.0;
    return Rgba(scale * r, scale * g, scale * b, tonalAlpha);
  }

  // The standard deviation, in local units, of the blur the engine gives a
  // shadow [occluderZ] high where one local unit along y is [scaleY] device
  // pixels and [maxSigma] is the widest it draws, or null when the engine
  // would not blur it.
  static double? _shadowSigma(
    double occluderZ,
    double scaleY,
    double maxSigma,
  ) {
    if (!(scaleY > 0)) return null;
    // The engine takes the height over the scale as a blur radius.
    final radius = occluderZ / scaleY;
    if (!(radius > 1e-3)) return null;
    final sigma = radius / 1.73205080757 + 0.5;
    return math.min(sigma, math.max(maxSigma, 1e-3));
  }

  // Draws a shadow on the GPU when [path] is a shape whose blur has a closed
  // form. Returns null when it is not one (or not recovered yet), and false
  // when no segment would take it.
  bool? _drawShadowShape(ui.Path path, ui.Color color, double elevation) {
    final cache = _contoursOf(path);
    if (cache == null || cache.hidesContours) return null;
    final ui.Rect rect;
    final double radius;
    if (cache.rect != null) {
      // An open rect is a path to the engine.
      if (cache.fingerprint[6] != 1) return null;
      rect = cache.rect!;
      radius = 0;
    } else if (cache.roundRect != null) {
      final r = _sortedRRect(cache.roundRect!).scaleRadii();
      bool near(double a, double b) => (a - b).abs() <= 1e-3;
      if (!(near(r.tlRadiusX, r.tlRadiusY) &&
          near(r.tlRadiusX, r.trRadiusX) &&
          near(r.tlRadiusX, r.trRadiusY) &&
          near(r.tlRadiusX, r.brRadiusX) &&
          near(r.tlRadiusX, r.brRadiusY) &&
          near(r.tlRadiusX, r.blRadiusX) &&
          near(r.tlRadiusX, r.blRadiusY))) {
        return null;
      }
      rect = r.outerRect;
      radius = r.tlRadiusX;
    } else if (cache.oval != null) {
      rect = cache.oval!;
      // An oval that is no circle is a path to the engine.
      if ((rect.width - rect.height).abs() > 1e-3) return null;
      radius = rect.width / 2;
    } else {
      return null;
    }
    if (rect.isEmpty || !rect.isFinite) return null;

    final device = _deviceBasis();
    if (device == null) return true;
    final occluderZ = _shadowPixelRatio * elevation;
    final sigma = _shadowSigma(
      occluderZ,
      math.sqrt(device.c * device.c + device.d * device.d),
      device.maxSigma,
    );
    if (sigma == null) return null;
    // The engine moves the shadow down the screen by the occluder's height
    // in device pixels, whichever way the canvas is turned. Here that is a
    // move in the wrapped canvas's space.
    final base = _baseTransform;
    final down = occluderZ / device.outer;
    return _admitBlurredRRect(
      rect,
      radius,
      sigma,
      _shadowColor(color),
      moveX: -base[4] * down / device.baseDet,
      moveY: base[0] * down / device.baseDet,
    );
  }

  // The linear part of the transform to device pixels as the engine will
  // hold it when it draws (this canvas's, under the wrapped canvas's own,
  // scaled by whatever lies outside the picture), the scale outside the
  // wrapped canvas, the wrapped canvas's determinant, and the widest blur
  // the engine draws under it, which is 500 device pixels along either
  // axis. Null when the transform flattens everything.
  ({
    double a,
    double b,
    double c,
    double d,
    double outer,
    double baseDet,
    double maxSigma,
  })?
  _deviceBasis() {
    final m = _top.matrix;
    final base = _baseTransform;
    final baseScale = math.max(
      math.sqrt(base[0] * base[0] + base[1] * base[1]),
      math.sqrt(base[4] * base[4] + base[5] * base[5]),
    );
    final outer = baseScale > 0 ? _pixelRatio / baseScale : _pixelRatio;
    final a = outer * (base[0] * m[0] + base[4] * m[1]);
    final b = outer * (base[1] * m[0] + base[5] * m[1]);
    final c = outer * (base[0] * m[4] + base[4] * m[5]);
    final d = outer * (base[1] * m[4] + base[5] * m[5]);
    final det = (a * d - b * c).abs();
    final baseDet = base[0] * base[5] - base[1] * base[4];
    if (det == 0 || baseDet == 0) return null;
    return (
      a: a,
      b: b,
      c: c,
      d: d,
      outer: outer,
      baseDet: baseDet,
      maxSigma:
          500 *
          math.min(math.sqrt(d * d + b * b), math.sqrt(c * c + a * a)) /
          det,
    );
  }

  // Draws [rect] with [radius] corners blurred by [sigma], moved by
  // ([moveX], [moveY]) in the wrapped canvas's space. Returns null when the
  // blur has no closed form here, and false when no segment would take it.
  bool? _admitBlurredRRect(
    ui.Rect rect,
    double radius,
    double sigma,
    Rgba color, {
    double moveX = 0,
    double moveY = 0,
  }) {
    final blur = BlurredRoundRect.of(rect.width, rect.height, radius, sigma);
    if (blur == null) return null;
    _localBounds(
      rect.left - blur.pad,
      rect.top - blur.pad,
      rect.right + blur.pad,
      rect.bottom + blur.pad,
    );
    // A pixel of slack.
    _bLeft += moveX - 1;
    _bTop += moveY - 1;
    _bRight += moveX + 1;
    _bBottom += moveY + 1;
    _clipBounds();
    if (_bRight <= _bLeft || _bBottom <= _bTop) return true;
    if (!_admitGpu()) return false;
    final m = _top.matrix;
    _list
      ..setTransform(m[0], m[1], m[4], m[5], m[12] + moveX, m[13] + moveY)
      ..drawBlurredRRect(_rect2D(rect), radius, sigma, color);
    stats.gpuCalls++;
    stats.gpuRecords++;
    return true;
  }

  // dart:ui shows a mask filter's blur only in its description, to one
  // decimal, so the standard deviation is read from there and confirmed by
  // equality: as shown, or as a box shadow's for a blur radius in quarters
  // (Shadow.convertRadiusToSigma). Null for any other style or value, which
  // the wrapped canvas draws.
  // TODO(scene-canvas-mask-blur): read the style and sigma once dart:ui
  // exposes them.
  static final RegExp _normalBlur = RegExp(
    r'^MaskFilter\.blur\(BlurStyle\.normal, ([0-9.]+)\)$',
  );
  static final Map<String, double?> _blurSigmas = {};

  static final Float32List _single = Float32List(1);

  static double? _blurSigmaOf(ui.MaskFilter filter) {
    final text = filter.toString();
    // A paint keeps the value in single precision, so candidates compare as
    // that.
    bool isIt(double sigma) =>
        ui.MaskFilter.blur(ui.BlurStyle.normal, sigma) == filter;
    double single(double sigma) {
      _single[0] = sigma;
      return _single[0];
    }

    final known = _blurSigmas[text];
    if (known != null && isIt(known)) return known;
    final match = _normalBlur.firstMatch(text);
    final shown = match == null ? null : double.tryParse(match.group(1)!);
    if (shown == null) return null;
    double? found;
    if (isIt(shown)) {
      found = shown;
    } else if (isIt(single(shown))) {
      found = single(shown);
    } else {
      final radius = (shown - 0.5) / 0.57735;
      final last = ((radius + 0.1) * 4).floor();
      for (var q = ((radius - 0.1) * 4).ceil(); q <= last; q++) {
        final sigma = q / 4 * 0.57735 + 0.5;
        if (isIt(sigma)) {
          found = sigma;
          break;
        }
        if (isIt(single(sigma))) {
          found = single(sigma);
          break;
        }
      }
    }
    if (found != null) {
      if (_blurSigmas.length >= 64) _blurSigmas.clear();
      _blurSigmas[text] = found;
    }
    return found;
  }

  // Draws a fill whose paint has a blur mask on the GPU, when the shape is
  // one the engine blurs in closed form ([rect] with [radius] corners) and
  // the blur can be read. Returns false when the call should go on as it
  // would without this, which falls back.
  bool _drawBlurredFill(
    ui.Rect rect,
    double radius,
    ui.Paint paint,
    void Function(ui.Canvas canvas) source,
  ) {
    final filter = paint.maskFilter;
    if (filter == null ||
        _engineShadows != true ||
        paint.style != ui.PaintingStyle.fill ||
        rect.isEmpty ||
        !rect.isFinite ||
        _gpuBlocker(paint, masked: true) != null) {
      return false;
    }
    final sigma = _blurSigmaOf(filter);
    // Under half a pixel the engine draws the shape unblurred.
    if (sigma == null || (sigma - 0.5) * 1.73205080757 <= 1e-3) return false;
    if (_top.emptyClip) return true;
    final device = _deviceBasis();
    if (device == null) return true;
    final drew = _admitBlurredRRect(
      rect,
      radius,
      math.min(sigma, math.max(device.maxSigma, 1e-3)),
      _rgba(paint.color),
    );
    if (drew != true) return false;
    if (_mirroring) _mirrorShape(paint, source);
    return true;
  }

  // Whether the engine draws a round rect's shadow as the blur this renderer
  // draws, null until probed. An engine that draws shadows another way keeps
  // them.
  static bool? _engineShadows;

  /// Whether shadows draw on the GPU, once probed, for diagnostics. They do
  /// when the engine's own match this renderer's.
  static bool get engineShadowsMatch => _engineShadows ?? false;

  // Draws a round rect's shadow through the engine and compares it with the
  // closed form, pixel for pixel.
  static Future<bool> _probeEngineShadows() async {
    const size = 64;
    final dpr = _shadowPixelRatio;
    const occluderZ = 4.0;
    final shape = ui.RRect.fromLTRBXY(14, 12, 50, 34, 6, 6);
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawShadow(
      ui.Path()..addRRect(shape),
      const ui.Color(0xFF000000),
      occluderZ / dpr,
      false,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(size, size);
    picture.dispose();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    image.dispose();
    if (bytes == null) return false;
    final sigma = _shadowSigma(occluderZ, 1, 500);
    final blur = sigma == null
        ? null
        : BlurredRoundRect.of(shape.width, shape.height, 6, sigma);
    if (blur == null) return false;
    final alpha = _shadowColor(const ui.Color(0xFF000000)).a;
    final centerX = shape.center.dx, centerY = shape.center.dy + occluderZ;
    var inked = 0;
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final dx = x + 0.5 - centerX, dy = y + 0.5 - centerY;
        final inside =
            dx.abs() <= shape.width / 2 + blur.pad &&
            dy.abs() <= shape.height / 2 + blur.pad;
        final expected = inside ? alpha * blur.coverageAt(dx, dy) * 255 : 0.0;
        final actual = bytes.getUint8((y * size + x) * 4 + 3);
        if ((actual - expected).abs() > 2) return false;
        if (actual > 8) inked++;
      }
    }
    // A shadow that drew nothing matches nothing.
    if (inked <= 200) return false;

    // A blur mask is the same blur, its standard deviation as given.
    const maskSigma = 3.0;
    final maskRecorder = ui.PictureRecorder();
    ui.Canvas(maskRecorder).drawRRect(
      shape,
      ui.Paint()
        ..color = const ui.Color(0xFF000000)
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, maskSigma),
    );
    final maskPicture = maskRecorder.endRecording();
    final maskImage = await maskPicture.toImage(size, size);
    maskPicture.dispose();
    final maskBytes = await maskImage.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    maskImage.dispose();
    final maskBlur = BlurredRoundRect.of(
      shape.width,
      shape.height,
      6,
      maskSigma,
    );
    if (maskBytes == null || maskBlur == null) return false;
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final dx = x + 0.5 - shape.center.dx, dy = y + 0.5 - shape.center.dy;
        final inside =
            dx.abs() <= shape.width / 2 + maskBlur.pad &&
            dy.abs() <= shape.height / 2 + maskBlur.pad;
        final expected = inside ? maskBlur.coverageAt(dx, dy) * 255 : 0.0;
        final actual = maskBytes.getUint8((y * size + x) * 4 + 3);
        if ((actual - expected).abs() > 3) return false;
      }
    }
    return true;
  }

  static ui.Paint _copyPaint(ui.Paint paint) => ui.Paint.from(paint);
}
