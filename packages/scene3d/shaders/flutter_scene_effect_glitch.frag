// A signal fault: on each tick a few bands of rows jump sideways and the red
// and blue channels pull apart.

uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// x: strength, 0 to 1. y: bands down the image. z: ticks per second. w:
// widest channel split, in image widths.
uniform EffectInfo {
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

float Hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

void main() {
  float strength = clamp(effect.params.x, 0.0, 1.0);
  float tick = floor(frame.time * max(effect.params.z, 0.0));
  float band = floor(v_uv.y * max(effect.params.y, 1.0));
  // More bands jump, and farther, as the strength rises.
  float jump = Hash(vec2(band, tick)) < strength * 0.5
      ? (Hash(vec2(tick, band)) - 0.5) * 0.25 * strength
      : 0.0;
  vec2 uv = vec2(v_uv.x + jump, v_uv.y);
  float split = effect.params.w * strength * (0.5 + Hash(vec2(tick, 3.0)));
  vec4 center = textureLod(input_color, uv, 0.0);
  vec4 red = textureLod(input_color, uv + vec2(split, 0.0), 0.0);
  vec4 blue = textureLod(input_color, uv - vec2(split, 0.0), 0.0);
  frag_color =
      vec4(red.r, center.g, blue.b, max(center.a, max(red.a, blue.a)));
}
