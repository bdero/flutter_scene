in vec4 v_color;
in vec3 v_world;
out vec4 fragColor;
void main() {
  vec2 pane = fract(vec2((v_world.x + v_world.z) * 7., v_world.y * 5.));
  float lit = step(.36, pane.y) * step(.25, pane.x) * v_color.a;
  fragColor = vec4(v_color.rgb + vec3(.38, .31, .19) * lit, 1.);
}
