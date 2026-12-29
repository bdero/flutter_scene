in vec4 position;
in vec4 instanceData;
uniform Camera { mat4 transform; vec4 planes[6]; vec4 eye; } camera;
uniform Palette { vec4 rows[32]; } palette;
out vec4 v_color;
out vec3 v_world;
void main() {
  vec3 world = position.xyz * vec3(1., instanceData.z, 1.);
  world.xz += instanceData.xy;
  gl_Position = camera.transform * vec4(world, 1.);
  v_world = world;
  vec4 material = palette.rows[int(instanceData.w)];
  v_color = vec4(material.rgb * position.w, material.w);
}
