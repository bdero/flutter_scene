// Snaps the image to square cells, each showing the color at its center.

uniform sampler2D input_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// x: cell size in pixels.
uniform EffectInfo {
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec2 cell = max(effect.params.x, 1.0) * frame.texel_size;
  // Cells grow from the middle of the view, so a resize keeps them centered.
  vec2 uv = (floor((v_uv - 0.5) / cell) + 0.5) * cell + 0.5;
  frag_color = textureLod(input_color, uv, 0.0);
}
