import 'dart:js_interop';

import 'package:scene_3d/src/browser/browser_scene_view.dart';
import 'package:scene_3d/src/browser/pointer_position.dart';
import 'package:scene_3d/src/view/scene_view_options.dart';
import 'package:vector_math/vector_math.dart' show Vector2;
import 'package:web/web.dart' as web;

/// Reports what the pointer is over on a [BrowserSceneView]'s canvas.
///
/// Each report casts a ray from the view's camera into the scene's meshes.
/// Call [dispose] with the view.
/// {@category Picking and input}
final class BrowserScenePicker {
  /// Starts listening to [view]'s canvas.
  BrowserScenePicker(this.view, {this.onClick, this.onPointerMove}) {
    _listen('pointerdown', _onPointerDown);
    _listen('pointermove', _onPointerMove);
    _listen('pointerup', _onPointerUp);
    _listen('pointercancel', (_) => _pressedAt = null);
  }

  /// The view whose canvas is listened to.
  final BrowserSceneView view;

  /// Called when the primary button or a finger is pressed and released in
  /// place. A drag is not a click.
  void Function(ScenePointerEvent event)? onClick;

  /// Called when the pointer moves over the canvas with nothing pressed.
  /// Each call casts a ray, so leave it null when nothing reads it.
  void Function(ScenePointerEvent event)? onPointerMove;

  // A press that moved farther than this many pixels is a drag.
  static const double _clickSlop = 5;

  final List<(String, JSFunction)> _listeners = [];
  Vector2? _pressedAt;
  int _pressedPointer = 0;
  bool _moved = false;

  /// What is under [position], in the view's logical pixels from its top
  /// left.
  ScenePointerEvent pick(Vector2 position) {
    final ray = view.activeCamera.screenPointToRay(position, view.viewSize);
    return ScenePointerEvent(
      position: position,
      ray: ray,
      hit: view.scene.raycast(ray),
    );
  }

  /// Stops listening.
  void dispose() {
    for (final (type, listener) in _listeners) {
      view.canvas.removeEventListener(type, listener);
    }
    _listeners.clear();
  }

  void _listen(String type, void Function(web.PointerEvent event) handler) {
    final listener = ((web.Event event) {
      handler(event as web.PointerEvent);
    }).toJS;
    view.canvas.addEventListener(type, listener);
    _listeners.add((type, listener));
  }

  Vector2 _positionOf(web.MouseEvent event) =>
      pointerPosition(view.canvas, event);

  void _onPointerDown(web.PointerEvent event) {
    if (_pressedAt != null) {
      // A second finger makes it a gesture.
      _moved = true;
      return;
    }
    _pressedAt = event.button == 0 ? _positionOf(event) : null;
    _pressedPointer = event.pointerId;
    _moved = false;
  }

  void _onPointerMove(web.PointerEvent event) {
    final position = _positionOf(event);
    final pressedAt = _pressedAt;
    if (pressedAt == null) {
      if (event.buttons == 0) onPointerMove?.call(pick(position));
      return;
    }
    if (position.distanceTo(pressedAt) > _clickSlop) _moved = true;
  }

  void _onPointerUp(web.PointerEvent event) {
    if (_pressedAt == null || event.pointerId != _pressedPointer) return;
    _pressedAt = null;
    if (!_moved) onClick?.call(pick(_positionOf(event)));
  }
}
