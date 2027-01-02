// Redraws the image as a print screen, a grid of dots whose size follows the
// brightness under each, one screen for the whole image or one per channel.

uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// x: dot spacing in pixels. y: screen angle in radians. z: 1 for a screen per
// color channel. w: strength.
uniform EffectInfo {
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

// The coverage at `pixel` of a screen turned by `angle`, its dots sized by
// the image value `weights` picks out.
float Screen(vec2 pixel, float angle, vec3 weights) {
  float s = sin(angle);
  float c = cos(angle);
  mat2 turn = mat2(c, -s, s, c);
  float spacing = max(effect.params.x, 2.0);
  vec2 grid = turn * pixel / spacing;
  vec2 center = floor(grid) + 0.5;
  vec2 center_pixel = transpose(turn) * center * spacing;
  vec4 tap = textureLod(input_color, center_pixel * frame.texel_size, 0.0);
  vec3 color = tap.a > 0.0 ? tap.rgb / tap.a : vec3(0.0);
  // A dot reaches its cell's corners at full value.
  float radius = sqrt(clamp(dot(color, weights), 0.0, 1.0)) * 0.7071;
  float edge = 1.0 / spacing;
  return 1.0 - smoothstep(radius - edge, radius + edge, length(grid - center));
}

void main() {
  vec4 source = textureLod(input_color, v_uv, 0.0);
  vec2 pixel = v_uv * frame.resolution;
  float angle = effect.params.y;
  vec3 dots;
  if (effect.params.z > 0.5) {
    dots = vec3(Screen(pixel, angle + 0.2618, vec3(1.0, 0.0, 0.0)),
                Screen(pixel, angle + 1.3090, vec3(0.0, 1.0, 0.0)),
                Screen(pixel, angle, vec3(0.0, 0.0, 1.0)));
  } else {
    dots = vec3(Screen(pixel, angle, vec3(0.2126, 0.7152, 0.0722)));
  }
  frag_color =
      vec4(mix(source.rgb, dots * source.a, effect.params.w), source.a);
}
