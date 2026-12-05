#ifndef FLUTTER_SCENE_FIBER_SCATTERING_GLSL
#define FLUTTER_SCENE_FIBER_SCATTERING_GLSL

vec3 StrandUnit(vec3 direction, vec3 fallback) {
  float squared_length = dot(direction, direction);
  return squared_length > 0.00001
      ? direction * inversesqrt(squared_length) : fallback;
}

vec3 FiberRadial(vec3 axis, vec3 view) {
  vec3 guide = abs(axis.y) < 0.9 ? vec3(0.0, 1.0, 0.0)
                                : vec3(1.0, 0.0, 0.0);
  return StrandUnit(view - axis * dot(view, axis), normalize(cross(axis, guide)));
}

// Pigment tint used by the legacy two-lobe approximation.
vec3 FiberTint(vec3 pigment) {
  return pow(clamp(pigment, vec3(0.0), vec3(1.0)), vec3(0.55));
}

// These are circular-cylinder lobes with normalized azimuthal distributions.
// A cosine distribution broadens reflection and internal reflection smoothly
// as radial roughness increases, without singularities at grazing angles.
float FiberAzimuth(float cosine, float concentration) {
  return (1.0 + concentration * cosine) * (0.5 / 3.14159265);
}

float FiberLongitudinal(float angle, float shift, float width) {
  float x = (angle - shift) / width;
  return exp(-0.5 * x * x) * (0.39894228 / width);
}

// Approximate absorption from eumelanin and pheomelanin concentrations.
vec3 FiberMelaninAbsorption(float concentration, float redness) {
  float pigment = -log(max(1.0 - clamp(concentration, 0.0, 1.0), 0.0001));
  vec3 eumelanin = vec3(0.506, 0.841, 1.653);
  vec3 pheomelanin = vec3(0.343, 0.733, 1.924);
  return pigment * mix(eumelanin, pheomelanin, clamp(redness, 0.0, 1.0));
}

vec3 FiberPigmentAbsorption(vec3 pigment) {
  return -log(clamp(pigment, vec3(0.001), vec3(1.0))) * 0.58;
}

// R, TT, and TRT lobes for a cylindrical fiber. Angles are in radians.
// Illumination, coat transmittance, and coverage belong to the caller.
vec3 EvaluateCylinderFiber(
    vec3 axis, vec3 view, vec3 source, vec3 attenuation,
    float roughness, float radial_roughness, float cuticle_tilt,
    float index_of_refraction, float transmission_strength, float medulla_scatter) {
  float cos_angle = clamp(dot(axis, source), -1.0, 1.0);
  float angle = asin(cos_angle) + asin(clamp(dot(axis, view), -1.0, 1.0));
  float azimuth = dot(FiberRadial(axis, view),
                      FiberRadial(axis, source));
  float longitudinal = clamp(roughness, 0.08, 0.95);
  float radial = clamp(radial_roughness, 0.04, 1.0);
  float cuticle = clamp(cuticle_tilt, -0.3, 0.3);
  float ior = clamp(index_of_refraction, 1.01, 2.5);
  float f0 = (ior - 1.0) / (ior + 1.0);
  f0 *= f0;
  float grazing = 1.0 - sqrt(max(1.0 - cos_angle * cos_angle, 0.0));
  float fresnel = f0 + (1.0 - f0) * pow(grazing, 5.0);
  float passage = (1.0 - fresnel) * (1.0 - fresnel) *
                  clamp(transmission_strength, 0.0, 1.0);
  float reflection = FiberLongitudinal(angle, -2.0 * cuticle, longitudinal) *
                     FiberAzimuth(azimuth, 1.0 - radial);
  float transmission = FiberLongitudinal(angle, cuticle, longitudinal * 0.75) *
                       FiberAzimuth(-azimuth, 1.0 - radial * 0.7);
  float medulla = clamp(medulla_scatter, 0.0, 1.0);
  float core_scatter = FiberLongitudinal(angle, 0.0, longitudinal * 2.0) *
                       FiberAzimuth(-azimuth, 0.16);
  transmission = mix(transmission, core_scatter, medulla);
  float internal = FiberLongitudinal(angle, 4.0 * cuticle, longitudinal * 1.5) *
                   FiberAzimuth(azimuth, (1.0 - radial) * 0.75);

  float across = sqrt(max(1.0 - cos_angle * cos_angle, 0.0));
  return across * (vec3(fresnel * reflection) + passage * attenuation *
                   (transmission + fresnel * attenuation * internal));
}

#endif
