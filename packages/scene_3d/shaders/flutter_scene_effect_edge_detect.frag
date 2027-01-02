// Draws a line wherever the image's brightness changes sharply (a Sobel
// filter), over the image itself or over a flat color.

uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// edge_color and background_color are premultiplied. params x: the gradient
// where a line starts. y: the gradient range it fades in over. z: tap
// spacing in pixels. w: how much of the image background_color replaces.
uniform EffectInfo {
  vec4 edge_color;
  vec4 background_color;
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

float Brightness(vec2 uv) {
  return dot(textureLod(input_color, uv, 0.0).rgb,
             vec3(0.2126, 0.7152, 0.0722));
}

void main() {
  vec2 d = frame.texel_size * max(effect.params.z, 0.5);
  float top_left = Brightness(v_uv + vec2(-d.x, -d.y));
  float top = Brightness(v_uv + vec2(0.0, -d.y));
  float top_right = Brightness(v_uv + vec2(d.x, -d.y));
  float left = Brightness(v_uv + vec2(-d.x, 0.0));
  float right = Brightness(v_uv + vec2(d.x, 0.0));
  float bottom_left = Brightness(v_uv + vec2(-d.x, d.y));
  float bottom = Brightness(v_uv + vec2(0.0, d.y));
  float bottom_right = Brightness(v_uv + vec2(d.x, d.y));
  float across = (top_right + 2.0 * right + bottom_right) -
                 (top_left + 2.0 * left + bottom_left);
  float down = (bottom_left + 2.0 * bottom + bottom_right) -
               (top_left + 2.0 * top + top_right);
  float edge = smoothstep(effect.params.x,
                          effect.params.x + max(effect.params.y, 1e-4),
                          length(vec2(across, down)));
  vec4 source = textureLod(input_color, v_uv, 0.0);
  vec4 base = mix(source, effect.background_color,
                  clamp(effect.params.w, 0.0, 1.0));
  vec4 stroke = effect.edge_color * edge;
  frag_color = stroke + base * (1.0 - stroke.a);
}
