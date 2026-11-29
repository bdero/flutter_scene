// Shades 2D canvas quad records. Display-referred: texels and colors are
// display-encoded and blend as authored, with no linearization.

precision highp float;

#include <canvas_quad.glsl>

out vec4 frag_color;

void main() {
  frag_color = CanvasQuadColor();
}
