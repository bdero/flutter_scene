// Math for light scattered by the air, shared by the god rays shaders.

#ifndef FLUTTER_SCENE_SCATTERING_GLSL
#define FLUTTER_SCENE_SCATTERING_GLSL

// Henyey-Greenstein phase for scattering through an angle of cosine
// [cos_theta] with asymmetry [g].
float Phase(float cos_theta, float g) {
  float denom = 1.0 + g * g - 2.0 * g * cos_theta;
  return (1.0 - g * g) / (4.0 * 3.14159265359 * pow(max(denom, 1e-4), 1.5));
}

// The error function, within 2e-7 (Abramowitz and Stegun 7.1.26).
highp float Erf(highp float x) {
  highp float a = abs(x);
  highp float t = 1.0 / (1.0 + 0.3275911 * a);
  highp float poly =
      t * (0.254829592 +
           t * (-0.284496736 +
                t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
  highp float y = 1.0 - poly * exp(-a * a);
  return x < 0.0 ? -y : y;
}

// The inverse hyperbolic sine, written out so every backend agrees on it.
highp float Asinh(highp float x) {
  highp float a = abs(x);
  highp float y = log(a + sqrt(a * a + 1.0));
  return x < 0.0 ? -y : y;
}

#endif
