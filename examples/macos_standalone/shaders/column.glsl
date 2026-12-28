uniform Camera { mat4 transform; vec4 planes[6]; vec4 frame; } camera;
out vec3 v_color;
out vec2 v_uv;
out float v_distance;

void main() {
  vec4 column = COLUMN_DATA;
  int index = gl_VertexIndex;
  bool cap = index < 7;
  int side = cap ? 0 : (index - 7) / 4;
  int corner = cap ? index : side + (index - 7) % 2;
  float angle = 1.04719755 * (float(corner) + 0.5);
  vec2 xy = vec2(cos(angle), sin(angle));
  if (index == 6) xy = vec2(0.0);
  float top = cap || (index - 7) % 4 >= 2 ? 1.0 : 0.0;
  vec3 world = vec3(column.x, -3.0 + top * (1.0 + 5.0 * column.z), column.y);
  world.xz += xy * 0.55;
  gl_Position = camera.transform * vec4(world, 1.0);
  v_distance = gl_Position.w;
  vec3 tint = mix(vec3(0.065, 0.10, 0.30), vec3(0.05, 0.85, 0.86),
                  smoothstep(0.08, 0.78, column.z));
  tint = mix(tint, vec3(1.0, 0.72, 0.25), smoothstep(0.73, 0.92, column.z));
  float light = 0.35 + 0.22 * cos(float(side) * 1.04719755 - 0.45);
  v_color = tint * (cap ? 1.0 : light);
  v_uv = vec2(top, cap ? 1.0 : 0.0);
}
