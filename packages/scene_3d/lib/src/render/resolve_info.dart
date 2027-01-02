import 'dart:typed_data';
import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/post_process/post_process.dart';
import 'package:scene_3d/src/tone_mapping.dart';

/// Number of floats in the `ResolveInfo` uniform block: 21 std140 rows
/// of four floats each.
const int kResolveInfoFloatCount = 84;

/// Computes a luminance-normalized Bradford/LMS chromatic-adaptation RGB gain
/// from white-balance [temperature] and [tint] in `[-1, 1]`.
///
/// At `(0, 0)`, returns `(1, 1, 1)` exactly.
Vector3 computeWhiteBalanceGains(double temperature, double tint) {
  if (temperature == 0.0 && tint == 0.0) {
    return Vector3.all(1.0);
  }
  final t1 = temperature.clamp(-1.0, 1.0) * 0.6;
  final t2 = tint.clamp(-1.0, 1.0) * 0.6;
  // Standard CIE D65 chromaticity (0.31271, 0.32902) shifted by temperature
  // and tint along the Planckian/duv axes. Lowering source y shifts adapted
  // white toward green, matching the positive-tint-is-green convention.
  final x = (0.31271 - t1 * (t1 < 0.0 ? 0.1 : 0.05)).clamp(0.1, 0.6);
  final y = (2.87 * x - 3.0 * x * x - 0.27509507 - t2 * 0.05).clamp(0.1, 0.6);

  // Reference D65 XYZ -> Bradford LMS cone response.
  const d65X = 0.95047;
  const d65Y = 1.0;
  const d65Z = 1.08883;
  final srcX = x / y;
  const srcY = 1.0;
  final srcZ = (1.0 - x - y) / y;

  Vector3 xyzToLms(double cx, double cy, double cz) => Vector3(
    0.8951 * cx + 0.2664 * cy - 0.1614 * cz,
    -0.7502 * cx + 1.7135 * cy + 0.0367 * cz,
    0.0389 * cx - 0.0685 * cy + 1.0296 * cz,
  );

  final lmsRef = xyzToLms(d65X, d65Y, d65Z);
  final lmsSrc = xyzToLms(srcX, srcY, srcZ);
  final scaleL = lmsRef.x / math.max(lmsSrc.x, 1e-4);
  final scaleM = lmsRef.y / math.max(lmsSrc.y, 1e-4);
  final scaleS = lmsRef.z / math.max(lmsSrc.z, 1e-4);

  // Diagonal Bradford gain applied to Rec.709 white (1, 1, 1) -> XYZ -> LMS ->
  // scaled LMS -> XYZ -> linear Rec.709 RGB.
  final adaptedL = lmsRef.x * scaleL;
  final adaptedM = lmsRef.y * scaleM;
  final adaptedS = lmsRef.z * scaleS;
  // Inverse Bradford LMS -> XYZ.
  final outX =
      0.9869929 * adaptedL - 0.1470543 * adaptedM + 0.1599627 * adaptedS;
  final outY =
      0.4323053 * adaptedL + 0.5183603 * adaptedM + 0.0492912 * adaptedS;
  final outZ =
      -0.0085287 * adaptedL + 0.0400428 * adaptedM + 0.9684867 * adaptedS;
  // XYZ -> linear Rec.709 RGB.
  var r = math.max(
    3.2404542 * outX - 1.5371385 * outY - 0.4985314 * outZ,
    0.05,
  );
  var g = math.max(
    -0.9692660 * outX + 1.8760108 * outY + 0.0415560 * outZ,
    0.05,
  );
  var b = math.max(
    0.0556434 * outX - 0.2040259 * outY + 1.0572252 * outZ,
    0.05,
  );
  // Normalize by Rec.709 luminance so white balance does not shift exposure.
  final luma = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  if (luma > 1e-5) {
    r /= luma;
    g /= luma;
    b /= luma;
  }
  return Vector3(r, g, b);
}

/// Whether the packed `ResolveInfo` [info] turns on anything that
/// `ResolvePlainFragment` is built without.
///
/// Reads the flags `flutter_scene_resolve.frag` branches on, so the plain entry
/// is picked only where the full one would take none of those branches.
bool resolveInfoHasEffects(Float32List info) =>
    info[3] > 0.5 || // grading_enabled
    info[24] > 0.5 || // chromatic_aberration_enabled
    info[28] > 0.5 || // vignette_enabled
    info[32] > 0.5 || // grain_enabled
    info[34] > 0.5 || // dither_enabled
    info[36] > 0.5 || // bloom_enabled
    info[38] > 0.5 || // debug_view_active
    info[44] > 0.0; // lut_params.x

/// Packs the resolve pass's `ResolveInfo` uniform block.
///
/// The layout matches the std140 block in `flutter_scene_resolve.frag`.
/// `vec3` grading channels are stored as the first three floats of a
/// 16-byte row so the packing is straightforward. Kept as a pure function
/// so it can be unit tested without a GPU context.
///
/// [time] is a wall-clock seconds value used to animate film grain.
Float32List packResolveInfo({
  required double exposure,
  required ToneMappingMode toneMappingMode,
  double agxWhite = 16.29,
  double agxContrast = 1.25,
  required bool flipY,
  required double time,
  required PostProcessSettings settings,
  bool debugViewActive = false,
  double debugViewSplit = -1.0,
  bool? bloomEnabled,
  double hdrHeadroom = 1.0,
}) {
  final grading = settings.colorGrading;
  final aberration = settings.chromaticAberration;
  final vignette = settings.vignette;
  final grain = settings.filmGrain;
  final bloom = settings.bloom;

  final info = Float32List(kResolveInfoFloatCount);

  // Row 0: resolve controls.
  info[0] = exposure;
  info[1] = toneMappingMode.index.toDouble();
  info[2] = flipY ? 1.0 : 0.0;
  info[3] = grading.enabled ? 1.0 : 0.0;

  // Row 1: scalar grading controls.
  info[4] = grading.brightness;
  info[5] = grading.contrast;
  info[6] = grading.saturation;
  info[7] = grading.temperature;

  // Row 2: tint, the extended range headroom, then padding.
  info[8] = grading.tint;
  info[9] = math.max(hdrHeadroom, 1.0);

  // Row 3: lift (xyz), then padding.
  info[12] = grading.lift.x;
  info[13] = grading.lift.y;
  info[14] = grading.lift.z;

  // Row 4: gamma (xyz), then padding.
  info[16] = grading.gamma.x;
  info[17] = grading.gamma.y;
  info[18] = grading.gamma.z;

  // Row 5: gain (xyz), then padding.
  info[20] = grading.gain.x;
  info[21] = grading.gain.y;
  info[22] = grading.gain.z;

  // Row 6: chromatic aberration, then time.
  info[24] = aberration.enabled ? 1.0 : 0.0;
  info[25] = aberration.intensity;
  info[26] = time;

  // Row 7: vignette.
  info[28] = vignette.enabled ? 1.0 : 0.0;
  info[29] = vignette.intensity;
  info[30] = vignette.radius;
  info[31] = vignette.smoothness;

  // Row 8: film grain, opt-in 8-bit dither, then padding.
  info[32] = grain.enabled ? 1.0 : 0.0;
  info[33] = grain.intensity;
  // A float target needs no dither, and the dither's clamp to display white
  // would cut extended range highlights.
  info[34] = settings.dither && hdrHeadroom <= 1.0 ? 1.0 : 0.0;

  // Row 9: bloom, then padding.
  info[36] = (bloomEnabled ?? bloom.enabled) ? 1.0 : 0.0;
  info[37] = bloom.intensity;
  // A surface debug view wrote display-referred pixels that copy through.
  info[38] = debugViewActive ? 1.0 : 0.0;
  info[39] = debugViewActive ? debugViewSplit : 0.0;

  // Row 10: AgX curve parameters.
  const crossover = 0.18;
  const shoulderMax = 1.0 - crossover;
  final contrast = math.max(agxContrast, 0.01);
  final white = math.max(agxWhite, 2.0);
  final crossoverPower = math.pow(crossover, contrast).toDouble();
  final toeA = (1.0 / crossover - 1.0) * crossoverPower;
  final slopeDenominator = crossoverPower + toeA;
  final slope =
      contrast *
      math.pow(crossover, contrast - 1.0) *
      toeA /
      (slopeDenominator * slopeDenominator);
  final shoulderWidth = white - crossover;
  info[40] = contrast;
  info[41] = toeA;
  info[42] = slope;
  info[43] = shoulderWidth * shoulderWidth / shoulderMax * slope;

  // Row 11: the grading LUT. x is the blend (0 disables), y the cube edge
  // length.
  final lut = grading.lut;
  info[44] = lut != null ? grading.lutBlend.clamp(0.0, 1.0) : 0.0;
  info[45] = lut?.size.toDouble() ?? 0.0;

  // Row 12: Bradford/LMS white-balance gains (xyz) and vibrance (w).
  final wb = computeWhiteBalanceGains(grading.temperature, grading.tint);
  info[48] = wb.x;
  info[49] = wb.y;
  info[50] = wb.z;
  info[51] = grading.vibrance;

  // Row 13: contrast pivot, working space, split toning balance & strength.
  final defaultPivot = grading.workingSpace == ColorGradingSpace.srgb
      ? 0.5
      : 0.18;
  info[52] = math.max(grading.contrastPivot ?? defaultPivot, 1e-4);
  info[53] = grading.workingSpace.index.toDouble();
  info[54] = grading.splitToningBalance.clamp(-1.0, 1.0);
  info[55] = grading.splitToningStrength.clamp(0.0, 1.0);

  // Row 14: shadows RGB tint + shadowsStart.
  info[56] = grading.shadows.x;
  info[57] = grading.shadows.y;
  info[58] = grading.shadows.z;
  info[59] = grading.shadowsStart;

  // Row 15: midtones RGB tint + shadowsEnd.
  info[60] = grading.midtones.x;
  info[61] = grading.midtones.y;
  info[62] = grading.midtones.z;
  info[63] = grading.shadowsEnd;

  // Row 16: highlights RGB tint + highlightsStart.
  info[64] = grading.highlights.x;
  info[65] = grading.highlights.y;
  info[66] = grading.highlights.z;
  info[67] = grading.highlightsStart;

  // Row 17: split-toning shadows RGB + highlightsEnd.
  info[68] = grading.splitToningShadows.x;
  info[69] = grading.splitToningShadows.y;
  info[70] = grading.splitToningShadows.z;
  info[71] = grading.highlightsEnd;

  // Row 18: split-toning highlights RGB + unused.
  info[72] = grading.splitToningHighlights.x;
  info[73] = grading.splitToningHighlights.y;
  info[74] = grading.splitToningHighlights.z;

  // Row 19: vignette center (xy) and roundness (z).
  info[76] = vignette.center.x;
  info[77] = vignette.center.y;
  info[78] = vignette.roundness.clamp(0.0, 1.0);

  // Row 20: vignette linear RGB color (xyz).
  info[80] = vignette.color.x;
  info[81] = vignette.color.y;
  info[82] = vignette.color.z;

  return info;
}
