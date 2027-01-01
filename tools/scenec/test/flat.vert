uniform FrameInfo {
  mat4 mvp;
  vec4 tint;
}
frame_info;

in vec3 position;

out vec4 v_color;

void main() {
  gl_Position = frame_info.mvp * vec4(position, 1.0);
  v_color = frame_info.tint;
}
