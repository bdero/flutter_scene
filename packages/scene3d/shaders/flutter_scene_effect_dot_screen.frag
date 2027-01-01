// A one-color dot screen, the image's brightness pushed through a rotated
// grid of soft dots, which breaks midtones into a pattern.

uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// x: dot spacing in pixels. y: screen angle in radians. z: strength.
uniform EffectInfo {
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 source = textureLod(input_color, v_uv, 0.0);
  float s = sin(effect.params.y);
  float c = cos(effect.params.y);
  vec2 pixel = (v_uv - 0.5) * frame.resolution;
  vec2 turned = vec2(c * pixel.x - s * pixel.y, s * pixel.x + c * pixel.y) *
                (6.2831853 / max(effect.params.x, 2.0));
  float pattern = sin(turned.x) * sin(turned.y) * 4.0;
  vec3 color = source.a > 0.0 ? source.rgb / source.a : vec3(0.0);
  float average = (color.r + color.g + color.b) / 3.0;
  float ink = clamp(average * 10.0 - 5.0 + pattern, 0.0, 1.0);
  frag_color =
      vec4(mix(source.rgb, vec3(ink) * source.a, effect.params.z), source.a);
}
