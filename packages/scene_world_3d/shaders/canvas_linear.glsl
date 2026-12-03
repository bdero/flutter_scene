// Decodes display-encoded canvas colors to linear light, for layers drawn
// before tone mapping, and cuts colors out for cut out layers.

vec3 SrgbToLinear(vec3 c) {
  return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)),
             greaterThan(c, vec3(0.04045)));
}

// [color], premultiplied and display-encoded, decoded to linear light. The
// sRGB curve extends past 1, so a color above 1 decodes into HDR.
vec4 CanvasLinear(vec4 color) {
  vec3 straight = color.a > 0.0 ? color.rgb / color.a : vec3(0.0);
  return vec4(SrgbToLinear(straight) * color.a, color.a);
}

// [color] decoded when [scene] is 1, else as is. [scene] is uniform across
// a draw.
vec4 CanvasLinearIf(vec4 color, float scene) {
  return scene > 0.5 ? CanvasLinear(color) : color;
}

// [color], premultiplied, cut out when [cutoff] is 0 or more: discarded
// below it, else drawn opaque. A negative [cutoff] leaves it as is.
// [cutoff] is uniform across a draw.
vec4 CanvasCutoutIf(vec4 color, float cutoff) {
  if (cutoff >= 0.0) {
    if (color.a < cutoff) {
      discard;
    }
    return vec4(color.rgb / max(color.a, 1e-6), 1.0);
  }
  return color;
}
