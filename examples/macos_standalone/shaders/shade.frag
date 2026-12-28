in vec3 v_color;
in vec2 v_uv;
in float v_distance;
out vec4 frag_color;

void main() {
  vec3 color = v_color * (0.25 + 0.75 * v_uv.x);
  color += vec3(0.09, 0.22, 0.26) * (1.0 - v_uv.y) * smoothstep(0.97, 1.0, v_uv.x);
  float fog = smoothstep(24.0, 81.0, v_distance);
  frag_color = vec4(mix(color, vec3(0.025, 0.035, 0.105), fog), 1.0);
}
