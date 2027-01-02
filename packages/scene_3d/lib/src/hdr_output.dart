import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// Extended range output, highlights brighter than the display's standard
/// white on a display that can show them.
///
/// Reachable through `Scene.hdrOutput`. With it [enabled], the tone curve
/// leaves [headroom] above display white in place of rolling everything off
/// into it, and the frame is shown in half-float. The sun, a flame or a
/// glint then comes out brighter than a white page beside it.
///
/// ```dart
/// if (HdrOutputSettings.isAvailable) {
///   scene.hdrOutput.enabled = true;
/// }
/// ```
///
/// It takes effect where the frame goes straight to a page canvas on the
/// WebGPU backend, which is a `BrowserSceneView` or a `SceneView` with
/// `ScenePresentation.domCanvas`. Everywhere else the scene draws in
/// standard range and this changes nothing. Turn it on before the view's
/// first frame, since a canvas keeps the range it started in.
///
/// Below display white, PBR Neutral, Reinhard and linear tone mapping look
/// as they do in standard range. ACES and AgX shift, since their curves bend
/// the whole range. The sRGB grading space and a grading LUT clip to
/// standard range, so leave them off.
/// {@category Rendering}
// TODO(hdr-native): native output waits on Flutter exposing an extended
// range surface to Flutter GPU.
class HdrOutputSettings {
  /// Whether screen views draw in extended range where they can. Off by
  /// default.
  bool enabled = false;

  /// The brightest the image may go, as a multiple of display white. The
  /// display clips whatever it cannot reach.
  double headroom = 4.0;

  /// Whether to draw in extended range only on a display that reports one
  /// ([displayHasExtendedRange]). With it off the scene draws in extended
  /// range wherever the backend can, and a standard display clips it.
  bool requireExtendedRangeDisplay = true;

  /// Whether the GPU backend can show extended range on a page canvas.
  static bool get isSupported => gpu.gpuHost.capabilities.extendedRangeCanvas;

  /// Whether the display reports a range past standard white.
  static bool get displayHasExtendedRange =>
      gpu.gpuHost.displayHasExtendedRange;

  /// Whether extended range output would show here, which takes a backend
  /// that supports it and a display with the range.
  static bool get isAvailable => isSupported && displayHasExtendedRange;

  /// The headroom a view shown on a page canvas draws with, 1 for standard
  /// range.
  double get activeHeadroom {
    if (!enabled || headroom <= 1.0 || !isSupported) return 1.0;
    if (requireExtendedRangeDisplay && !displayHasExtendedRange) return 1.0;
    return headroom;
  }
}
