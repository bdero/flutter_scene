// A light profile's intensity by direction (see light_profile.dart), shared by
// the lit shader, the shadow catcher and traced global illumination. The
// including shader defines
//   highp vec4 LightProfileTexel(int first, int texel)
// which reads four samples of the profile that starts at `first`.
//
// A profile is one column of samples along the polar angle, or several evenly
// spaced around the axis when it is not round.

#ifndef LIGHT_PROFILE_GLSL_
#define LIGHT_PROFILE_GLSL_

// Keep in sync with the constants of the same names in light_profile.dart.
const int kProfilePolarSamples = 96;
const int kProfileAzimuthSamples = 32;

highp float LightProfileSample(int first, int i) {
  int texel = i / 4;
  int comp = i - texel * 4;
  highp vec4 t = LightProfileTexel(first, texel);
  return comp == 0 ? t.x : (comp == 1 ? t.y : (comp == 2 ? t.z : t.w));
}

// Column `column`'s relative intensity at `x` samples along it, interpolated by
// hand (an RGBA32F texture need not filter).
highp float LightProfileColumn(int first, int column, highp float x) {
  int i = min(int(x), kProfilePolarSamples - 2);
  int base = column * kProfilePolarSamples + i;
  return mix(LightProfileSample(first, base),
             LightProfileSample(first, base + 1), x - float(i));
}

// The relative intensity toward `to_receiver` (unit), from the light's `axis`
// and the direction of its azimuth 0, `front` (zero for a round profile).
highp float LightProfileIntensity(int first, highp vec3 axis, highp vec3 front,
                                  highp vec3 to_receiver) {
  highp float polar = acos(clamp(dot(axis, to_receiver), -1.0, 1.0));
  // The samples crowd toward both ends of the axis. Keep in sync with
  // profilePolarAngle in light_profile.dart.
  highp float from_end = min(polar, 3.14159265 - polar) / 1.57079633;
  highp float u = 0.5 * pow(clamp(from_end, 0.0, 1.0), 0.66666667);
  highp float x = (polar < 1.57079633 ? u : 1.0 - u) *
                  float(kProfilePolarSamples - 1);
  highp float intensity;
  if (dot(front, front) > 0.5) {
    const int last = kProfileAzimuthSamples - 1;
    const highp float columns = float(kProfileAzimuthSamples);
    highp float ahead = dot(to_receiver, front);
    highp float aside = dot(to_receiver, cross(front, axis));
    // atan is undefined on the axis itself.
    highp float turn = abs(ahead) + abs(aside) > 1e-6
                           ? atan(aside, ahead) * (columns / 6.28318531)
                           : 0.0;
    turn = turn < 0.0 ? turn + columns : turn;
    // A Catmull-Rom curve through the four nearest columns. Straight lines
    // between two would show as folds on a nearby wall.
    int a1 = min(int(turn), last);
    int a0 = a1 == 0 ? last : a1 - 1;
    int a2 = a1 == last ? 0 : a1 + 1;
    int a3 = a2 == last ? 0 : a2 + 1;
    highp float c0 = LightProfileColumn(first, a0, x);
    highp float c1 = LightProfileColumn(first, a1, x);
    highp float c2 = LightProfileColumn(first, a2, x);
    highp float c3 = LightProfileColumn(first, a3, x);
    highp float t = turn - float(a1);
    intensity = c1 + 0.5 * t *
                         (c2 - c0 +
                          t * (2.0 * c0 - 5.0 * c1 + 4.0 * c2 - c3 +
                               t * (3.0 * (c1 - c2) + c3 - c0)));
    intensity = max(intensity, 0.0);
  } else {
    intensity = LightProfileColumn(first, 0, x);
  }
  return intensity;
}

#endif  // LIGHT_PROFILE_GLSL_
