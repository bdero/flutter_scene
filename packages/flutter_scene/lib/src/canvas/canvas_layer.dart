import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/camera.dart';
import 'package:flutter_scene/src/canvas/canvas_order.dart';
import 'package:flutter_scene/src/canvas/node_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/components/camera_component.dart'
    show CameraComponent;
import 'package:flutter_scene/src/components/component.dart';
import 'package:vector_math/vector_math.dart';

/// A component that draws 2D content into its canvas layer, in the order its
/// node holds there (see [Node2D.zIndex]).
///
/// It writes its quad records each frame, relative to the layer and with the
/// node's inherited modulate applied.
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
}

/// A component whose node's subtree forms one canvas layer: its 2D content
/// sorts among itself and draws together, over the scene's 3D view and
/// after its anti-aliasing, with colors blended as authored.
///
/// Layers draw in order of [layer], lowest first. 2D content with no
/// `CanvasLayer` above it belongs to an implicit layer 0 at the world's
/// origin. The node's transform moves the whole layer.
// TODO(canvas-world-layers): place a layer in the 3D world (drawn by the
// scene's camera, depth tested against the 3D content), and a scene-referred
// color contract drawn before tone mapping, once Camera2D drives the 3D
// camera.
class CanvasLayer extends Component {
  /// Creates a layer drawn at [layer] in the layer order, following the
  /// camera by [followFactor].
  CanvasLayer({this.layer = 0, this.followFactor = 1.0, this.camera});

  /// Where this layer draws among the others, lowest first.
  int layer;

  /// How far this layer moves with the camera: 1 for the world, 0 for a
  /// heads-up display that stays on screen, and fractions for parallax.
  double followFactor;

  /// The camera this layer is viewed through, or null for the scene's
  /// current [Camera2D] (or, with none, a view centered on the origin at the
  /// default pixels per unit).
  Camera2D? camera;

  /// This layer's records in draw order, rebuilt each frame.
  @internal
  final QuadRecordList records = QuadRecordList();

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
/// rotation is ignored.
// TODO(camera2d-rotation): an option to follow the node's rotation.
class Camera2D extends Component {
  /// Creates a camera at [zoom], with [pixelsPerUnit] or the default, whose
  /// 3D view stands [eyeDistance] in front of its plane and reaches [far].
  Camera2D({
    this.zoom = 1.0,
    this.pixelsPerUnit,
    this.current = true,
    this.eyeDistance = 10.0,
    this.far = 1000.0,
  });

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
final class _Camera2DView extends Camera {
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
  Vector3 get up => Vector3(0, 1, 0);

  @override
  Matrix4 getViewMatrix() {
    final eye = position;
    return lookAtViewMatrix(eye, eye + forward, up);
  }
}
