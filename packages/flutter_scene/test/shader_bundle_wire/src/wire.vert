uniform FrameInfo {
  mat4 mvp;
  vec4 tint;
  vec2 offsets[3];
  float time;
}
frame_info;

in vec3 position;
in vec2 texture_coords;
in vec4 color;

out vec2 v_texture_coords;
out vec4 v_color;

void main() {
  v_texture_coords = texture_coords + frame_info.offsets[1] * frame_info.time;
  v_color = color * frame_info.tint;
  gl_Position = frame_info.mvp * vec4(position, 1.0);
}
