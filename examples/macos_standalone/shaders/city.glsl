// Two stacked hexagonal prisms per lot. Each tier uses 31 vertices.
uniform Camera { mat4 transform; vec4 planes[6]; vec4 frame; } camera;
out vec4 v_facade;
out vec4 v_uv;
out float v_distance;

void main() {
  vec4 tower = COLUMN_DATA;
  vec2 p = tower.xy;
  bool upper = gl_VertexIndex >= 31;
  int index = gl_VertexIndex % 31;
  bool cap = index < 7;
  int side = cap ? 0 : (index - 7) / 4;
  int corner = cap ? index : side + (index - 7) % 2;
  float angle = 1.04719755 * (float(corner) + 0.5);
  vec2 xy = vec2(cos(angle), sin(angle));
  if (index == 6) xy = vec2(0.0);
  float top = cap || (index - 7) % 4 >= 2 ? 1.0 : 0.0;
  vec2 block = fract((p + 0.2) / vec2(11.0, 9.52628));
  bool road = min(block.x, block.y) < 0.115;
  vec3 h = fract(p.xyx * vec3(.1031, .1030, .0973));
  h += dot(h, h.yzx + 33.33);
  float seed = fract((h.x + h.y) * h.z);
  float district = 0.5 + 0.25 * sin(p.x * .22) + 0.25 * cos(p.y * .31);
  float levels = road ? 0.0 : floor(4.0 + 51.0 * district * seed * seed);
  float podium = floor(levels * .60) * .19;
  float height = upper ? levels * .19 : podium;
  float base = upper ? podium : -1.0;
  vec3 world = vec3(p.x, mix(base, height, top), p.y);
  world.xz += xy * (road ? .57 : (upper ? .31 : .46));
  if (road && upper) world = vec3(p.x, 0., p.y);
  gl_Position = camera.transform * vec4(world, 1.0);
  v_distance = gl_Position.w;
  v_facade = vec4(tower.z, seed, height, float(side));
  v_uv = vec4(cap ? xy : vec2(float((index - 7) % 2), world.y), cap ? 1.0 : 0.0, road ? 1.0 : 0.0);
}
