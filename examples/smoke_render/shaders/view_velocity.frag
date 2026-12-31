// Paints a left to right color ramp where the engine's velocity buffer holds
// motion to the right, and leaves the scene as drawn elsewhere.

uniform sampler2D input_color;
uniform sampler2D input_velocity;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 scene = texture(input_color, v_uv);
  vec4 velocity = texture(input_velocity, v_uv);
  // The mask in blue, and more than a tenth of a pixel of motion in red.
  float moving = step(0.5, velocity.b) * step(0.0004, velocity.r);
  vec3 ramp = mix(vec3(0.1, 0.8, 0.2), vec3(0.9, 0.8, 0.1), v_uv.x);
  frag_color = vec4(mix(scene.rgb, ramp * scene.a, moving), scene.a);
}
