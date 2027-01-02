import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/motion_blur.dart';
import 'package:scene_3d/src/post_process/color_lut.dart';
import 'package:scene_3d/src/post_process/post_effect.dart';

/// Built-in post-processing settings for a [Scene].
///
/// Reachable through `Scene.postProcess`. Every effect is off by default,
/// so a fresh scene does no extra post-processing work. Turn an effect on
/// and adjust its fields to change the final image.
/// {@category Rendering}
class PostProcessSettings {
  /// Color grading before or after tone mapping, as selected by
  /// [ColorGradingSettings.workingSpace].
  final ColorGradingSettings colorGrading = ColorGradingSettings();

  /// Channel separation toward the edges, sampled before grading.
  final ChromaticAberrationSettings chromaticAberration =
      ChromaticAberrationSettings();

  /// Edge darkening applied after tone mapping.
  final VignetteSettings vignette = VignetteSettings();

  /// Animated noise applied after tone mapping.
  final FilmGrainSettings filmGrain = FilmGrainSettings();

  /// Whether to apply a 1-LSB triangular-PDF dither before 8-bit UNorm output
  /// (when [filmGrain] is off) to reduce banding on smooth gradients. Off by
  /// default so resolved output stays deterministic and bit-exact.
  bool dither = false;

  /// Bright areas blooming into their surroundings, added in HDR before
  /// tone mapping.
  final BloomSettings bloom = BloomSettings();

  /// Blur along the motion of the camera, and optionally of moving objects,
  /// during the exposure.
  final MotionBlurSettings motionBlur = MotionBlurSettings();

  /// Custom effects, your own and the stylized ones the engine ships
  /// (`PixelationEffect`, `HalftoneEffect` and the rest), run in list order
  /// at their chosen insertion point (see [PostEffect]).
  final List<PostEffect> customEffects = [];
}

/// Working space used for contrast and tonal curves in [ColorGradingSettings].
/// {@category Rendering}
enum ColorGradingSpace {
  /// Linear scene-referred HDR space, applied before tone mapping. The default.
  linear,

  /// Log-encoded HDR space around [ColorGradingSettings.contrastPivot], applied
  /// before tone mapping for filmic highlight roll-off without clipping bright
  /// speculars.
  log,

  /// Display-referred sRGB space, applied after tone mapping and sRGB encoding
  /// (and before any 3D grading LUT). Contrast pivots around perceptual
  /// mid-gray (`0.5` by default when [ColorGradingSettings.contrastPivot] is
  /// null), and saturation acts directly on tone-mapped display colors.
  srgb,
}

/// Rgba grading applied either to linear/log HDR color before tone mapping or
/// to display-referred sRGB color after tone mapping (see [workingSpace]), with
/// optional post-tonemap split toning.
///
/// The defaults are neutral: with [enabled] off, or every field left at
/// its default, the image is unchanged.
/// {@category Rendering}
class ColorGradingSettings {
  /// Whether color grading runs. Off by default.
  bool enabled = false;

  /// Working space for contrast shaping; see [ColorGradingSpace].
  ColorGradingSpace workingSpace = ColorGradingSpace.linear;

  /// Overall color multiplier. `1.0` is neutral.
  double brightness = 1.0;

  /// Contrast around [contrastPivot]. `1.0` is neutral. Higher values raise
  /// contrast, lower values flatten it.
  double contrast = 1.0;

  /// Luminance pivot for [contrast]. When null, defaults to `0.18` in linear
  /// and log working spaces and `0.5` in [ColorGradingSpace.srgb].
  double? contrastPivot;

  /// Rgba saturation. `1.0` is neutral, `0.0` is grayscale, higher
  /// values are more saturated.
  double saturation = 1.0;

  /// Adaptive saturation (`-1` to `1`) that boosts muted colors more than
  /// already-saturated colors. `0.0` is neutral.
  double vibrance = 0.0;

  /// White-balance temperature, from `-1` to `1`. Positive is warmer,
  /// negative is cooler (applied via luminance-normalized LMS adaptation).
  double temperature = 0.0;

  /// White-balance tint, from `-1` to `1`. Positive shifts toward green,
  /// negative toward magenta.
  double tint = 0.0;

  /// Per-channel shadow offset (lift). `(0, 0, 0)` is neutral.
  Vector3 lift = Vector3.zero();

  /// Per-channel midtone power (gamma). `(1, 1, 1)` is neutral.
  Vector3 gamma = Vector3.all(1.0);

  /// Per-channel highlight scale (gain). `(1, 1, 1)` is neutral.
  Vector3 gain = Vector3.all(1.0);

  /// Per-channel luminance-band shadow tint multiplier. `(1, 1, 1)` is neutral.
  Vector3 shadows = Vector3.all(1.0);

  /// Per-channel luminance-band midtone tint multiplier. `(1, 1, 1)` is neutral.
  Vector3 midtones = Vector3.all(1.0);

  /// Per-channel luminance-band highlight tint multiplier. `(1, 1, 1)` is neutral.
  Vector3 highlights = Vector3.all(1.0);

  /// Luminance where the shadows band is full strength.
  double shadowsStart = 0.0;

  /// Luminance where the shadows band fades out into midtones.
  double shadowsEnd = 0.3;

  /// Luminance where the highlights band begins fading in from midtones.
  double highlightsStart = 0.55;

  /// Luminance where the highlights band reaches full strength.
  double highlightsEnd = 1.0;

  /// Post-tonemap chroma-only split-toning tint for shadows (linear RGB).
  /// `(0.5, 0.5, 0.5)` is neutral.
  Vector3 splitToningShadows = Vector3.all(0.5);

  /// Post-tonemap chroma-only split-toning tint for highlights (linear RGB).
  /// `(0.5, 0.5, 0.5)` is neutral.
  Vector3 splitToningHighlights = Vector3.all(0.5);

  /// Split-toning crossover balance, from `-1` (more highlights) to `1`
  /// (more shadows). `0.0` is centered.
  double splitToningBalance = 0.0;

  /// Strength of post-tonemap split toning (`0` to `1`). `0.0` disables it.
  double splitToningStrength = 0.0;

  /// A 3D lookup-table film look applied after tone mapping, or null for
  /// none. Applies independently of [enabled] (the parametric controls
  /// above), so a look can carry the whole grade by itself.
  ColorLut? lut;

  /// How strongly [lut] applies, from `0.0` (off) to `1.0` (the full look).
  double lutBlend = 1.0;
}

/// Splits the red and blue channels toward the edges, like a simple lens.
/// Sampled from the scene color before grading and tone mapping.
/// {@category Rendering}
class ChromaticAberrationSettings {
  /// Whether the effect runs. Off by default.
  bool enabled = false;

  /// How far the channels separate at the edges. `0` is none.
  double intensity = 0.2;
}

/// Darkens or tints the image toward the edges, after tone mapping.
/// {@category Rendering}
class VignetteSettings {
  /// Whether the vignette runs. Off by default.
  bool enabled = false;

  /// How strongly the edges blend toward [color]. `0` is none, `1` is full.
  double intensity = 0.5;

  /// Where the falloff begins, measured from [center]. Smaller values
  /// affect more of the image.
  double radius = 0.75;

  /// Softness of the falloff from clear to tinted/dark.
  double smoothness = 0.5;

  /// Normalized UV center of the vignette (`(0.5, 0.5)` is screen center).
  Vector2 center = Vector2(0.5, 0.5);

  /// Shape roundness (`1.0` circular, `0.0` boxy/squircle).
  double roundness = 1.0;

  /// Linear RGB edge tint color. `(0, 0, 0)` (black) darkens the edges.
  Vector3 color = Vector3.zero();

  /// Sets [color] from a Flutter [Rgba], decoding it from sRGB to linear.
  void setColor(Rgba value) => color = value.toLinearRgb();
}

/// Adds animated noise over the final image, after tone mapping.
/// {@category Rendering}
class FilmGrainSettings {
  /// Whether the grain runs. Off by default.
  bool enabled = false;

  /// Strength of the noise. `0` is none.
  double intensity = 0.3;
}

/// Makes bright areas bleed light into their surroundings. Computed in a
/// chain of HDR passes and added back to the scene before tone mapping.
/// {@category Rendering}
class BloomSettings {
  /// Whether bloom runs. Off by default.
  bool enabled = false;

  /// HDR brightness above which a pixel starts to bloom.
  double threshold = 1.0;

  /// How strongly the bloom is added back to the scene. `0` is none.
  double intensity = 0.15;

  /// Spread of the blur, from `0` to `1`. Higher values bloom wider.
  double scatter = 0.7;

  /// Whether an isolated extreme pixel is weighted down against its
  /// neighbors before it blooms, so a mirror glint of a small, intense light
  /// cannot flood the frame or strobe as it moves. A uniformly bright region,
  /// however intense, keeps its full bloom.
  bool fireflySuppression = true;

  /// The render size, in pixels along its larger side, that the blur's spread
  /// is measured against. Null measures each view against its own size, so
  /// the bloom covers the same fraction of whatever the view draws.
  ///
  /// Views that each show part of one picture (a header, and a taller overlay
  /// that the same character moves into) should share one value, so a glow
  /// spreads the same number of pixels in either and nothing changes as it
  /// crosses between them.
  double? referenceSize;

  /// How many levels the chain downsamples through, clamped to 3 to 6. Each
  /// level below 6 drops one downsample and one upsample pass, and the widest
  /// part of the glow with them. Brightness stays the same, so 4 gives a
  /// tighter glow in seven passes instead of eleven.
  int levels = 6;

  /// The brightness a source pixel softly compresses toward before it blooms,
  /// so an extreme highlight cannot flood the frame. Values well below it pass
  /// nearly unchanged. 0 turns compression off.
  double highlight = 1000.0;

  /// Screen-space lens flares, generated inside the bloom chain. Only run
  /// while bloom is [enabled].
  final LensFlareSettings lensFlare = LensFlareSettings();
}

/// Screen-space lens flares: a chain of ghosts mirrored through the screen
/// center and a circular halo, with radial chromatic dispersion, generated
/// from the bloom pyramid. Rides the bloom chain, so bloom must be enabled
/// and the flare brightness scales with [BloomSettings.intensity].
///
/// Reachable through `Scene.postProcess.bloom.lensFlare`.
/// {@category Rendering}
class LensFlareSettings {
  /// Whether lens flares run. Off by default.
  bool enabled = false;

  /// Strength of the flare features relative to the bloom they ride in.
  double intensity = 1.0;

  /// Number of internal-reflection ghosts along the line through the
  /// screen center. Values above 8 are clamped to 8 when rendered.
  int ghostCount = 4;

  /// Spacing between successive ghosts, as a fraction of the distance from
  /// the source's mirrored position to the screen center.
  double ghostSpacing = 0.3;

  /// Radius of the circular halo, in UV units of the screen.
  double haloRadius = 0.35;

  /// Strength of the halo relative to the ghosts. `0` disables the halo.
  double haloIntensity = 1.0;

  /// Radial chromatic dispersion of the flare features, in UV units.
  double chromaticAberration = 0.005;
}
