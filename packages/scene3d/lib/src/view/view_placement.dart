import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene3d/src/camera.dart';
import 'package:vector_math/vector_math.dart' show Vector2, Vector3;

/// Where a point in the world sits in a view for one frame, for content laid
/// over the view (a label, a hotspot).
/// {@category Widgets}
@immutable
final class ViewPlacement {
  const ViewPlacement(Vector2 this.position, this.opacity);

  const ViewPlacement._hidden() : position = null, opacity = 0.0;

  /// A point that is not shown.
  static const ViewPlacement hidden = ViewPlacement._hidden();

  /// The point in the view, in logical pixels from its top left, or null
  /// when hidden.
  final Vector2? position;

  /// How much the surface under the point faces the eye (see
  /// [facingOpacity]).
  final double opacity;

  /// Whether content at the point is drawn and takes input.
  bool get isVisible => position != null && opacity > 0.0;

  /// Half the width of the band of [facingOpacity] around edge-on.
  static const double facingBand = 0.1;

  /// The opacity of content on a surface whose normal has the dot product
  /// [facing] with the unit direction to the eye.
  ///
  /// One when the surface faces the eye by more than [facingBand], zero when
  /// it faces away by more than that, and a smooth step between.
  static double facingOpacity(double facing) {
    final t = ((facing + facingBand) / (2 * facingBand)).clamp(0.0, 1.0);
    return t * t * (3.0 - 2.0 * t);
  }

  /// Projects [worldPosition] through [camera] into a view of [viewSize].
  ///
  /// Hidden behind the camera, outside the view, and when [worldNormal]
  /// faces away from the eye. Geometry in front of the point is not
  /// considered.
  factory ViewPlacement.project({
    required Camera camera,
    required Size2D viewSize,
    required Vector3 worldPosition,
    Vector3? worldNormal,
  }) {
    if (viewSize.isEmpty) return hidden;
    final screen = camera.worldToScreen(worldPosition, viewSize);
    if (screen == null) return hidden;
    if (screen.x < 0.0 ||
        screen.y < 0.0 ||
        screen.x > viewSize.width ||
        screen.y > viewSize.height) {
      return hidden;
    }
    var opacity = 1.0;
    if (worldNormal != null) {
      final toEye = camera.position - worldPosition;
      final length = toEye.length * worldNormal.length;
      if (length > 0.0) {
        opacity = facingOpacity(worldNormal.dot(toEye) / length);
      }
    }
    if (opacity <= 0.0) return hidden;
    return ViewPlacement(screen, opacity);
  }

  @override
  bool operator ==(Object other) =>
      other is ViewPlacement &&
      other.position == position &&
      other.opacity == opacity;

  @override
  int get hashCode => Object.hash(position?.x, position?.y, opacity);
}
