// Leaves a fading trail behind anything bright that moves. Each frame keeps
// the brighter of the new image and a dimmed copy of the last result.

uniform sampler2D input_color;
uniform sampler2D previous_color;

// x: how much of the last result survives a frame, 0 to 1.
uniform EffectInfo {
  vec4 params;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 now = textureLod(input_color, v_uv, 0.0);
  vec4 before = textureLod(previous_color, v_uv, 0.0);
  // The step down keeps an 8 bit trail from stalling where the scale alone
  // rounds back to the same value.
  before = max(before * clamp(effect.params.x, 0.0, 1.0) - 1.0 / 255.0, 0.0);
  frag_color = max(now, before);
}
