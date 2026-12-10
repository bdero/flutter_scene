import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/environment_settings.dart';
import 'package:scene_world_3d/src/material/environment.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/render/render_layers.dart';
import 'package:scene_world_3d/src/render/sky_bake.dart'
    show ProbeCaptureTargets;
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';

/// When a [ReflectionProbeComponent] captures the scene into its cubemap.
/// {@category Lighting and environment}
enum ReflectionProbeRefreshMode {
  /// Captures once before the probe's first rendered frame, and again only
  /// when `requestCapture()` is called. The default.
  onActivate,

  /// Never captures automatically; waits for explicit `requestCapture()` calls.
  onDemand,

  /// Continuously refreshes the probe across rendered frames. Pair with
  /// [ReflectionProbeComponent.timeSlice] to spread the six cube faces across
  /// frames instead of rendering all six in one frame.
  everyFrame,
}

/// A [Component] that captures the scene's lighting at its node into a local
/// [EnvironmentMap] and feeds it to nearby reflections with
/// parallax-corrected sampling.
///
/// The probe's box (half-size [extents], centered on the node's world
/// position) plays two roles: it is the influence volume the camera blends
/// the probe in over (full inside, fading across [blendDistance] outside),
/// and it is the parallax proxy reflections intersect so they track the
/// captured surfaces instead of floating at infinity. Size it to the room or
/// area the probe represents. The box is world-axis-aligned; the node's
/// rotation is ignored.
///
/// The capture renders the scene's linear HDR lighting from the box center
/// into a cubemap (six faces at [faceResolution]) and prefilters it through
/// the same machinery as any other environment. It happens once when the
/// probe first renders ([captureOnActivate]) and again on [requestCapture];
/// there is no automatic re-capture, so moving geometry is not tracked.
/// {@category Lighting and environment}
class ReflectionProbeComponent extends Component {
  /// Creates a reflection probe over a box of half-size [extents].
  ReflectionProbeComponent({
    Vector3? extents,
    this.blendDistance = 1.0,
    this.priority = 10.0,
    this.weight = 1.0,
    this.faceResolution = 128,
    this.captureOnActivate = true,
    ReflectionProbeRefreshMode? refreshMode,
    this.timeSlice = true,
    this.affectDiffuse = true,
    this.layerMask = kRenderLayerAll,
    this.excludeNodes,
    this.near = 0.1,
    this.far = 100.0,
  }) : extents = extents ?? Vector3.all(5.0),
       refreshMode =
           refreshMode ??
           (captureOnActivate
               ? ReflectionProbeRefreshMode.onActivate
               : ReflectionProbeRefreshMode.onDemand) {
    markSceneEntryPoint(SceneEntryPoint.reflectionProbe);
  }

  /// The unnamed constructor with every default, for content the engine reads
  /// from a file, which does not tell the build the app turns this on.
  @internal
  ReflectionProbeComponent.unmarked()
    : extents = Vector3.all(5.0),
      blendDistance = 1.0,
      priority = 10.0,
      weight = 1.0,
      faceResolution = 128,
      captureOnActivate = true,
      refreshMode = ReflectionProbeRefreshMode.onActivate,
      timeSlice = true,
      affectDiffuse = true,
      layerMask = kRenderLayerAll,
      near = 0.1,
      far = 100.0;

  /// World-space half-size of the probe's box (influence volume and
  /// parallax proxy).
  Vector3 extents;

  /// World-space fade band outside the box over which the probe's influence
  /// falls from full to zero. `0` is a hard edge.
  double blendDistance;

  /// Cross-fade order against environment volumes and other probes; higher
  /// applies later (on top). Defaults above the volume default so a probe
  /// wins inside its box.
  double priority;

  /// Master contribution scale, `0`..`1`.
  double weight;

  /// Resolution of each captured cube face, in pixels.
  int faceResolution;

  /// Whether the probe captures automatically before its first rendered
  /// frame. Kept for compatibility; prefer [refreshMode].
  bool captureOnActivate;

  /// Controls automatic capture cadence; see [ReflectionProbeRefreshMode].
  ReflectionProbeRefreshMode refreshMode;

  /// When [refreshMode] is [ReflectionProbeRefreshMode.everyFrame], renders
  /// one cube face per frame into a persistent face ring and prefilters once
  /// all six faces complete, avoiding six-face frame stalls. Ignored for
  /// one-shot captures (which finish in one frame).
  bool timeSlice;

  /// Whether this probe supplies diffuse spherical harmonics in addition to
  /// specular reflections. Set false for specular-only box-projected probes so
  /// lightmaps, irradiance fields, or scene ambient lighting are not
  /// double-counted (and skips the probe's diffuse SH projection pass).
  bool affectDiffuse;

  /// Bitmask selecting which node layers render into this probe's capture.
  int layerMask;

  /// Optional nodes (and their subtrees) excluded from this probe's capture.
  Set<Node>? excludeNodes;

  /// Near clip plane for the probe's cube-face cameras.
  double near;

  /// Far clip plane for the probe's cube-face cameras.
  double far;

  /// The captured local environment, or null before the first capture
  /// completes. Carries the parallax box in
  /// [EnvironmentMap.parallaxBoxCenter]/[EnvironmentMap.parallaxBoxHalfExtents].
  EnvironmentMap? get environment => _environment;
  EnvironmentMap? _environment;

  bool _capturePending = false;

  /// Persistent GPU textures reused across captures (faces, equirect, SH,
  /// and prefiltered radiance) so live probes avoid per-frame allocations.
  @internal
  ProbeCaptureTargets? internalCaptureTargets;

  /// Next cube face index (`0..5`) to capture when time-slicing.
  @internal
  int internalTimeSliceFaceIndex = 0;

  /// Whether a capture (or next time-sliced face) will run before the next
  /// frame renders.
  bool get capturePending =>
      _capturePending ||
      refreshMode == ReflectionProbeRefreshMode.everyFrame ||
      (refreshMode == ReflectionProbeRefreshMode.onActivate &&
          captureOnActivate &&
          _environment == null);

  /// Schedules a fresh capture before the next frame renders, replacing the
  /// previous one when it completes.
  void requestCapture() {
    _capturePending = true;
    if (isAttached) {
      node.internalRenderScene?.notifySceneMutated();
    }
  }

  /// World-space center of the probe box (the owning node's position).
  Vector3 get worldCenter => node.globalTransform.getTranslation();

  /// The probe's coverage at [cameraPosition], `1` inside the box fading to
  /// `0` across [blendDistance] outside (before [weight]).
  double coverage(Vector3 cameraPosition) {
    final center = worldCenter;
    final dx = (cameraPosition.x - center.x).abs() - extents.x;
    final dy = (cameraPosition.y - center.y).abs() - extents.y;
    final dz = (cameraPosition.z - center.z).abs() - extents.z;
    final ox = dx > 0 ? dx : 0.0;
    final oy = dy > 0 ? dy : 0.0;
    final oz = dz > 0 ? dz : 0.0;
    final dist = math.sqrt(ox * ox + oy * oy + oz * oz);
    if (dist <= 0) return 1.0;
    if (blendDistance <= 0) return 0.0;
    return (1.0 - dist / blendDistance).clamp(0.0, 1.0);
  }

  /// Stores a completed [capture] (called by the renderer), stamping the
  /// parallax box from the probe's current placement.
  @internal
  void internalStoreCapture(EnvironmentMap capture) {
    capture.setParallaxBoxUnmarked(worldCenter, Vector3.copy(extents));
    _environment = capture;
    _crossfadeSettings = EnvironmentSettings(environment: capture);
    _capturePending = false;
  }

  /// Drops references to captured environment textures and marks the probe for
  /// recapture (called when capture targets are disposed or resized so the
  /// renderer never samples released GPU textures).
  @internal
  void internalClearCapture() {
    _environment = null;
    _crossfadeSettings = null;
    _capturePending = true;
  }

  /// The probe's contribution to the image-based-lighting cross-fade: a
  /// settings carrier holding only the captured environment (so the probe
  /// never drags the scene's look fields). Null before the first capture.
  @internal
  EnvironmentSettings? get internalCrossfadeSettings => _crossfadeSettings;
  EnvironmentSettings? _crossfadeSettings;

  @override
  void onMount() {
    node.internalRenderScene?.addReflectionProbeComponent(this);
  }

  @override
  void onUnmount() {
    if (internalCaptureTargets != null) {
      internalCaptureTargets!.dispose();
      internalCaptureTargets = null;
      internalClearCapture();
    }
    internalTimeSliceFaceIndex = 0;
    if (isAttached) {
      node.internalRenderScene?.removeReflectionProbeComponent(this);
    }
  }
}
