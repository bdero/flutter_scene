import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/math_extensions.dart';

/// Drives a camera node's transform from continuous input.
///
/// A camera controller is a [Component] you attach to the node that carries a
/// [CameraComponent]. It owns the camera's state (where it is, what it looks
/// at) and eases toward that state every frame, writing the owning node's
/// transform through [Node.lookAtFrom]. Input arrives as device-agnostic
/// intent (drag, scroll, keys) which the concrete controllers map to their own
/// motion; a view forwards the input it receives here, and application code
/// can call the same hooks (or the higher-level intent methods on each
/// subclass) directly.
///
/// Smoothing is frame-rate independent: [smoothing] is the approximate time in
/// seconds the camera takes to settle after input stops, so the feel is the
/// same at any frame rate. Concrete controllers: [OrbitCameraController],
/// [FlyCameraController], [FollowCameraController].
/// {@category Scene graph}
abstract class CameraController extends Component {
  /// Creates a controller with the given [smoothing] settle time in seconds.
  CameraController({this.smoothing = 0.12});

  /// Approximate time in seconds to settle after input stops (reach ~1% of the
  /// remaining offset). Zero moves instantly with no easing.
  double smoothing;

  /// The size of the view driving this controller, in logical pixels.
  ///
  /// Set by the view forwarding input so pixel-space input can be normalized
  /// to it. Defaults to a unit size so a controller driven only through its
  /// intent methods still behaves.
  Size2D viewportSize = const Size2D(1.0, 1.0);

  static const double _kLog100 = 4.605170185988091; // -ln(0.01)
  static const double _maxFrameSeconds = 0.1;

  /// The fraction of the remaining offset to consume this frame for a
  /// frame-rate independent exponential settle. One when [smoothing] is zero.
  @protected
  double smoothingResponse(double deltaSeconds) =>
      settleResponse(smoothing, deltaSeconds);

  /// [smoothingResponse] for an explicit [smoothingSeconds], so a controller
  /// can settle different quantities (look versus movement) at different rates.
  @protected
  double settleResponse(double smoothingSeconds, double deltaSeconds) {
    if (smoothingSeconds <= 0.0) return 1.0;
    return smoothingWeight(deltaSeconds, rate: _kLog100 / smoothingSeconds);
  }

  /// Clamps a frame delta so a stall or a paused view does not teleport the
  /// camera when it resumes.
  @protected
  double clampDeltaSeconds(double deltaSeconds) =>
      deltaSeconds.clamp(0.0, _maxFrameSeconds);

  /// Whether [value] is still easing toward [goal], for
  /// [requiresContinuousTick].
  @protected
  bool isSettling(double value, double goal) => (goal - value).abs() > 1e-4;

  /// A primary drag (one finger, or a left-button mouse drag), in logical
  /// pixels. The default rotates/looks; override to remap.
  void handleDragUpdate(Vector2 delta) {}

  /// A secondary drag (right-button mouse drag), in logical pixels. The
  /// default pans where the controller supports it.
  void handleSecondaryDragUpdate(Vector2 delta) {}

  /// A two-plus finger gesture: [scaleFactor] is the incremental pinch factor
  /// since the last update (>1 spreading, <1 pinching) and [focalDelta] is the
  /// centroid movement in logical pixels.
  void handleScaleUpdate(double scaleFactor, Vector2 focalDelta) {}

  /// A scroll/wheel notch; [scrollDelta] follows the platform sign (positive
  /// scrolling down/away).
  void handleScroll(double scrollDelta) {}

  /// The user began touching the view (a pointer went down). Controllers that
  /// run idle motion pause it here.
  void handleInteractionStart() {}

  /// The last pointer touching the view lifted.
  void handleInteractionEnd() {}

  /// The key at [usage] (a [KeyUsage], its physical position) going down or
  /// coming up; controllers that move on keys track held state here. A
  /// repeat arrives as another down. Returns true when the key is consumed
  /// (so the driver can stop it propagating and the platform does not beep
  /// at a held movement key).
  bool handleKeyEvent(int usage, {required bool isDown}) => false;

  /// Releases any held input (call when the driving view loses focus so keys
  /// released elsewhere do not stick).
  void releaseInput() {}
}
