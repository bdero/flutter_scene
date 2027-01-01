// Darkens the image between evenly spaced horizontal lines, like the gaps
// between the rows of a tube display.

uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// x: line spacing in pixels. y: how dark the gaps get, 0 to 1. z: scroll
// speed in lines per second.
uniform EffectInfo {
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 source = textureLod(input_color, v_uv, 0.0);
  float row = v_uv.y * frame.resolution.y / max(effect.params.x, 1.0) +
               frame.time * effect.params.z;
  // 1 along the middle of a line, 0 in the gap.
  float lit = 0.5 - 0.5 * cos(row * 6.2831853);
  float gain = 1.0 - clamp(effect.params.y, 0.0, 1.0) * (1.0 - lit);
  frag_color = vec4(source.rgb * gain, source.a);
}
