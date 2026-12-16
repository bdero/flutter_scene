// Text coverage corrected for blending in display-encoded values: the
// coverage that, blended with encoded colors, gives the blend linear light
// would against a background of the opposite luminance, with contrast added
// for text darker than white. The luminance-keyed model is the one
// THIRD_PARTY_NOTICES.md credits under Text gamma. params.x is the contrast
// and params.y the gamma; contrast 0 and gamma 1 leave coverage unchanged.

#ifndef TEXT_GAMMA_GLSL_
#define TEXT_GAMMA_GLSL_

float TextPreblend(float coverage, vec4 premultiplied, vec2 params) {
  float contrast = params.x;
  float gamma = max(params.y, 0.01);
  vec3 color = clamp(premultiplied.rgb / max(premultiplied.a, 1.0e-4), 0.0, 1.0);
  float lin_src = dot(pow(color, vec3(gamma)), vec3(0.2126, 0.7152, 0.0722));
  float src = pow(lin_src, 1.0 / gamma);
  float dst = 1.0 - src;
  float lin_dst = pow(dst, gamma);
  float a = coverage + (1.0 - coverage) * contrast * lin_dst * coverage;
  float lin_out = lin_src * a + (1.0 - a) * lin_dst;
  float encoded = pow(max(lin_out, 0.0), 1.0 / gamma);
  float corrected = clamp((encoded - dst) / (src - dst), 0.0, 1.0);
  return abs(src - dst) < 1.0 / 256.0 ? a : corrected;
}

#endif  // TEXT_GAMMA_GLSL_
