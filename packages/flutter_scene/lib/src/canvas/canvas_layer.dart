import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/camera.dart';
import 'package:flutter_scene/src/canvas/canvas_order.dart';
import 'package:flutter_scene/src/canvas/node_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/components/camera_component.dart'
    show CameraComponent;
import 'package:flutter_scene/src/components/component.dart';
import 'package:flutter_scene/src/material/physically_based_material.dart'
    show AlphaMode;
import 'package:vector_math/vector_math.dart';

/// A component that draws 2D content into its canvas layer, in the order its
/// node holds there (see [Node2D.zIndex]).
///
/// It writes its quad records each frame, relative to the layer and with the
/// node's inherited modulate applied.
///
/// {@category 2D}
// TODO(canvas-retained-upload): keep a drawable's records between frames
// and rewrite only what changed, uploading a static layer once.
abstract class CanvasDrawable extends Component {
  @override
  void onMount() {
    super.onMount();
    node.internalRenderScene?.canvas.drawables.add(this);
  }

  @override
  void onUnmount() {
    node.internalRenderScene?.canvas.drawables.remove(this);
    super.onUnmount();
  }

  /// Appends this drawable's records to [records]. [toLayer] maps the node's
  /// local space to the layer's, and [modulate] is the RGBA the node and its
  /// ancestors multiply in.
  @internal
  void writeRecords(QuadRecordList records, Matrix4 toLayer, Vector4 modulate);

  /// Whether this drawable covers [localPosition], a point in its node's
  /// local space, for 2D picks. Draws nothing pickable by default.
  bool hitTest(Vector2 localPosition) => false;

  /// Whether this drawable would write different records than it last did,
  /// apart from its node's transform and modulate. A layer keeps its records
  /// while every drawable in it says no. True unless a drawable can tell.
  @internal
  bool get recordsChanged => true;

  /// Called after [writeRecords], so [recordsChanged] can compare against
  /// what was written.
  @internal
  void recordsWritten() {}

  /// This drawable's place in its layer's order last frame, where the next
  /// sort starts from.
  @internal
  int canvasRank = -1;

  /// The 2D affine map (a, b, c, d, tx, ty) from this drawable's node to its
  /// layer when its records were last written while motion was tracked.
  @internal
  Float64List? previousToLayer;
}

/// Where a [CanvasLayer] draws.
///
/// {@category 2D}
enum CanvasSpace {
  /// Over the finished image, through a [Camera2D], after anti-aliasing and
  /// post processing, with no depth test and colors blended as authored.
  /// The default, for 2D games and heads-up displays.
  overlay,

  /// In the 3D world, on its node's XY plane, through each view's 3D camera
  /// and tested against the 3D content's depth, so 3D geometry in front
  /// hides it. For 2D in a 3D set, and 2D content that should take bloom
  /// and tone mapping (see [CanvasLayer.sceneReferred]).
  world,
}

/// How a world [CanvasLayer] turns toward the camera it is seen through.
///
/// {@category 2D}
enum CanvasBillboard {
  /// The layer keeps its node's orientation.
  none,

  /// The layer takes the camera's orientation, facing it square on with its
  /// x along the view's right and y along its up, as labels and markers do.
  view,

  /// The layer stays upright, its y on world up, and turns about it to face
  /// the camera, as characters and trees standing in a 3D set do.
  upright,
}

/// A component whose node's subtree forms one canvas layer: its 2D content
/// sorts among itself and draws together.
///
/// An [CanvasSpace.overlay] layer (the default) draws over the scene's 3D
/// view after its anti-aliasing, with colors blended as authored. A
/// [CanvasSpace.world] layer stands in the 3D world instead (see [space]).
///
/// Overlay layers draw in order of [layer], lowest first. 2D content with no
/// `CanvasLayer` above it belongs to an implicit overlay layer 0 at the
/// world's origin. The node's transform moves the whole layer.
///
/// {@category 2D}
class CanvasLayer extends Component {
  /// Creates a layer drawn at [layer] in the layer order, following the
  /// camera by [followFactor], in [space].
  CanvasLayer({
    this.layer = 0,
    this.followFactor = 1.0,
    this.camera,
    this.space = CanvasSpace.overlay,
    this.sceneReferred = false,
    this.depthTest = true,
    this.alphaMode = AlphaMode.blend,
    this.alphaCutoff = 0.5,
    this.billboard = CanvasBillboard.none,
    this.castsShadow = true,
  });

  /// Where this layer draws among the others, lowest first.
  ///
  /// World layers order apart from overlay layers, which always draw over
  /// them: among world layers of one color contract, lower [layer] draws
  /// first and equal ones draw farthest first, by their node's distance
  /// along the view direction.
  int layer;

  /// How far this layer moves with its [Camera2D]: 1 for the world, 0 for a
  /// heads-up display that stays on screen, and fractions for parallax.
  ///
  /// A world layer shifts by the part of the 2D camera's movement it does
  /// not follow, so through the 2D camera's own 3D view it matches an
  /// overlay layer with the same factor.
  double followFactor;

  /// The camera this layer is viewed through, or null for the scene's
  /// current [Camera2D] (or, with none, a view centered on the origin at the
  /// default pixels per unit).
  ///
  /// A world layer is drawn by each view's own 3D camera, and takes only its
  /// [followFactor] offset from this one.
  Camera2D? camera;

  /// Whether this layer draws over the finished image or stands in the 3D
  /// world.
  ///
  /// A world layer is placed by its node's full 3D transform: its content
  /// lies on the node's XY plane, faces +z, and reads correctly seen along
  /// -z, as through a [Camera2D]. How it hides and is hidden by other content
  /// depends on its [alphaMode].
  CanvasSpace space;

  /// Whether a world layer's colors are scene-referred: decoded to linear
  /// light and drawn before tone mapping, so the layer takes exposure,
  /// bloom, depth of field and tone mapping with the 3D content, and colors
  /// above 1 glow. Blending then happens in linear light, so translucent art
  /// looks different than in a paint program.
  ///
  /// False (the default) keeps authored colors exactly, as overlay layers
  /// do, compositing the layer after tone mapping. Overlay layers are always
  /// display-referred.
  bool sceneReferred;

  /// Whether a world layer is hidden by 3D content in front of it. False
  /// draws it over the 3D content wherever it lands, as for markers that
  /// show through walls, and a cut out layer then writes no depth either.
  bool depthTest;

  /// How a world layer treats alpha.
  ///
  /// [AlphaMode.blend] (the default) blends the layer over what is behind it,
  /// placed among the 3D content's translucent draws as one unit by its
  /// node's depth along the view, so glass in front of it covers it and
  /// glass behind it does not. It writes no depth, so it hides other 2D
  /// content only by draw order, and never hides 3D content.
  ///
  /// [AlphaMode.mask] cuts the layer out instead: samples whose alpha is
  /// below [alphaCutoff] are discarded and the rest drawn opaque, with the 3D
  /// content's opaque surfaces, writing depth. Cut out layers hide and are
  /// hidden by 3D content and each other per pixel whatever their order, may
  /// intersect them, show through 3D glass in front, and take depth-reading
  /// effects such as depth of field, ambient occlusion and fog by depth. The
  /// layer's own records still draw in order, since they share its plane.
  /// [AlphaMode.opaque] draws every sample opaque.
  ///
  /// Shapes and text in a cut out layer cut out too, but join only its color
  /// and depth draws, not the depth prepass, shadows or motion vectors.
  /// Overlay layers always blend.
  // TODO(canvas-world-cutout-kinds): draw cut out shapes and text into the
  // depth prepass, shadow maps and motion vectors, which needs a depth row
  // and their own outputs in the shape and glyph shaders.
  // TODO(canvas-world-velocity): motion vectors for cut out layers, so TAA
  // with object motion reprojects a moving sprite rather than smearing it.
  AlphaMode alphaMode;

  /// The alpha below which a sample of an [AlphaMode.mask] layer is
  /// discarded.
  double alphaCutoff;

  /// Whether a cut out world layer casts shadows from lights that cast
  /// them, shaped by its cutout. Blended layers never do.
  bool castsShadow;

  /// Whether a world layer turns to face each camera it is seen through,
  /// about its node's origin and keeping its node's scale. Its node's own
  /// rotation is then ignored.
  CanvasBillboard billboard;

  /// This layer's records in draw order, rebuilt each frame.
  @internal
  final QuadRecordList records = QuadRecordList();

  /// Where the layer stood in the world when its motion vectors were last
  /// drawn, or null before.
  @internal
  Matrix4? previousLayerToWorld;

  /// The order entries this layer's walk fills, reused across frames.
  @internal
  final CanvasOrder order = CanvasOrder();

  @override
  void onMount() {
    super.onMount();
    node.internalRenderScene?.canvas.layers.add(this);
  }

  @override
  void onUnmount() {
    node.internalRenderScene?.canvas.layers.remove(this);
    super.onUnmount();
  }
}

/// A 2D view of the canvas: what its node's position centers on screen, at
/// [zoom] and [pixelsPerUnit].
///
/// The first mounted camera whose [current] is true views every layer that
/// names no camera of its own, and is the scene's camera (`Scene.camera`)
/// while no [CameraComponent] or explicit camera claims it, so 3D content
/// renders through [camera] lined up with the 2D content. Its node's
/// rotation turns the view only with [followsRotation].
///
/// {@category 2D}
class Camera2D extends Component {
  /// Creates a camera at [zoom], with [pixelsPerUnit] or the default, whose
  /// 3D view stands [eyeDistance] in front of its plane and reaches [far].
  Camera2D({
    this.zoom = 1.0,
    this.pixelsPerUnit,
    this.current = true,
    this.eyeDistance = 10.0,
    this.far = 1000.0,
    this.pixelSnap = false,
    this.subpixelScroll = false,
    this.followsRotation = false,
  });

  /// Whether this camera keeps pixel art crisp by snapping to the render
  /// target's pixel grid, for pixel art drawn with nearest filtering.
  ///
  /// The camera's center snaps so the world's origin lands on a pixel
  /// corner, in its 2D layers and its 3D [camera] alike, so the view moves
  /// in whole pixels. Each corner of every axis-aligned sprite seen through
  /// it snaps to the nearest pixel corner too, so neighboring tiles keep
  /// sharing an edge at any zoom. Rotated and skewed sprites are left
  /// alone, since snapping their corners apart would warp them as they
  /// turn. The grid is the render target's, so with `Scene.renderScale`
  /// set to draw at the art's own resolution, everything moves in whole art
  /// pixels.
  ///
  /// 2D picks are not snapped, so they can land up to a pixel from what
  /// they measure. A camera turned by [followsRotation] does not snap.
  bool pixelSnap;

  /// Whether a [pixelSnap] camera scrolls smoothly on screen while its
  /// target stays on the pixel grid: the view renders a pixel of margin on
  /// every side and is shown shifted by the part of a pixel the snap took
  /// off. Mostly for low-resolution targets (`Scene.renderScale` below 1),
  /// where a whole target pixel is several on screen and snapped motion
  /// steps visibly. Applies to screen views.
  bool subpixelScroll;

  /// Whether the view turns with its node's rotation. Layers that stay on
  /// screen ([CanvasLayer.followFactor] 0) never turn.
  bool followsRotation;

  /// The angle the view is turned by, counterclockwise in radians: its
  /// node's world rotation with [followsRotation], else 0.
  double get viewRotation {
    if (!followsRotation || !isAttached) return 0;
    final m = node.globalTransform.storage;
    return math.atan2(m[1], m[0]);
  }

  /// Whether snapping is in effect.
  bool get _snaps => pixelSnap && viewRotation == 0;

  /// The pixels per unit every 2D drawable and camera uses unless it sets
  /// its own: 100 logical pixels to a meter.
  static double defaultPixelsPerUnit = 100;

  /// The magnification, 2 showing everything twice as large.
  double zoom;

  /// Logical pixels per unit at [zoom] 1, or null for
  /// [defaultPixelsPerUnit].
  double? pixelsPerUnit;

  /// Whether this camera can be the one layers are viewed through.
  bool current;

  /// The pixels per unit in effect.
  double get effectivePixelsPerUnit => pixelsPerUnit ?? defaultPixelsPerUnit;

  /// How far in front of its node's plane (toward +z) [camera]'s eye
  /// stands, so 3D content up to this height above the plane draws.
  double eyeDistance;

  /// How far from its eye [camera] sees, so 3D content down to
  /// `far - eyeDistance` behind the plane draws.
  double far;

  /// The world position this camera centers.
  Vector2 get center {
    final m = node.globalTransform.storage;
    return Vector2(m[12], m[13]);
  }

  /// The world position this camera centers in a view [viewportSize]
  /// logical pixels large drawn into a target [targetSize] pixels large:
  /// [center], moved under [pixelSnap] to the nearest place that puts the
  /// world's origin on a pixel corner. [center] itself without a target.
  @internal
  Vector2 viewCenter(ui.Size viewportSize, ui.Size? targetSize) {
    final c = center;
    if (!_snaps ||
        targetSize == null ||
        viewportSize.isEmpty ||
        targetSize.isEmpty) {
      return c;
    }
    // Target pixels per world unit, and the world origin's pixel column and
    // row counted from the target's center (rows counted up, as y is), each
    // rounded the way the vertex shader rounds sprite corners.
    final ppu = effectivePixelsPerUnit * zoom;
    final sx = ppu * targetSize.width / viewportSize.width;
    final sy = ppu * targetSize.height / viewportSize.height;
    final halfWidth = targetSize.width / 2;
    final halfHeight = targetSize.height / 2;
    final column = (halfWidth - c.x * sx + 0.5).floorToDouble();
    final row = (halfHeight - c.y * sy + 0.5).floorToDouble();
    return Vector2((halfWidth - column) / sx, (halfHeight - row) / sy);
  }

  /// The 3D camera this one drives: orthographic, looking down -z at
  /// [center], at the same pixels per unit and [zoom] as the 2D layers, so a
  /// 3D point at (x, y, 0) draws where 2D content at (x, y) does. It tracks
  /// this camera live, so it is safe to hold in a `RenderView`.
  late final Camera camera = _Camera2DView(this);

  @override
  void onMount() {
    super.onMount();
    node.internalRenderScene?.canvas.cameras.add(this);
  }

  @override
  void onUnmount() {
    node.internalRenderScene?.canvas.cameras.remove(this);
    super.onUnmount();
  }
}

// Camera2D's 3D view, read from it whenever the renderer asks.
final class _Camera2DView extends Camera implements PixelSnappedCamera {
  _Camera2DView(this._camera);

  final Camera2D _camera;
  final OrthographicProjection _projection = OrthographicProjection();
  OrthographicSize? _size;

  @override
  OrthographicProjection get projection {
    final ppu = _camera.effectivePixelsPerUnit;
    final size = _size;
    if (size is! OrthographicPixelsPerUnit || size.pixelsPerUnit != ppu) {
      _size = OrthographicSize.pixelsPerUnit(ppu);
    }
    return _projection
      ..size = _size!
      ..zoom = _camera.zoom
      ..near = 0
      ..far = _camera.far;
  }

  @override
  Vector3 get position {
    if (!_camera.isAttached) return Vector3(0, 0, _camera.eyeDistance);
    final m = _camera.node.globalTransform.storage;
    return Vector3(m[12], m[13], m[14] + _camera.eyeDistance);
  }

  @override
  Vector3 get forward => Vector3(0, 0, -1);

  @override
  Vector3 get up {
    final angle = _camera.viewRotation;
    return Vector3(-math.sin(angle), math.cos(angle), 0);
  }

  @override
  Matrix4 getViewMatrix() {
    final eye = position;
    return lookAtViewMatrix(eye, eye + forward, up);
  }

  @override
  bool get snapsToPixels => _camera._snaps;

  @override
  Vector3 snappedPosition(ui.Size viewportSize, ui.Size targetSize) {
    if (!_camera.isAttached) return position;
    final center = _camera.viewCenter(viewportSize, targetSize);
    final z = _camera.node.globalTransform.storage[14];
    return Vector3(center.x, center.y, z + _camera.eyeDistance);
  }
}

/// The [Camera2D] whose 3D view [camera] is, or null.
@internal
Camera2D? camera2DOf(Camera camera) =>
    camera is _Camera2DView ? camera._camera : null;

/// For a [Camera2D.subpixelScroll] view of [viewportSize] logical pixels
/// drawn into [targetSize] pixels with one pixel of margin on every side
/// (both sizes including it), how far in target pixels the snapped view
/// sits from the unsnapped one, x right and y up, or null when [camera]
/// does not scroll that way.
@internal
ui.Offset? subpixelScrollOf(
  Camera camera,
  ui.Size viewportSize,
  ui.Size targetSize,
) {
  final camera2D = camera2DOf(camera);
  if (camera2D == null ||
      !camera2D.subpixelScroll ||
      !camera2D._snaps ||
      !camera2D.isAttached) {
    return null;
  }
  final snapped = camera2D.viewCenter(viewportSize, targetSize);
  final center = camera2D.center;
  final ppu = camera2D.effectivePixelsPerUnit * camera2D.zoom;
  return ui.Offset(
    (center.x - snapped.x) * ppu * targetSize.width / viewportSize.width,
    (center.y - snapped.y) * ppu * targetSize.height / viewportSize.height,
  );
}
