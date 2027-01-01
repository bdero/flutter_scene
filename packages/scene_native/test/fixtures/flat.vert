uniform FrameInfo {
  mat4 transform;
}
frame_info;

in vec2 position;
in vec4 color;

out vec4 v_color;

void main() {
  v_color = color;
  gl_Position = frame_info.transform * vec4(position, 0.0, 1.0);
}
