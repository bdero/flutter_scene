in vec4 position;
out float brightness;

void main() {
  gl_Position = vec4(position.xy, 0.0, 1.0);
  brightness = position.z;
}
