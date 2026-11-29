// Shades 2D canvas quad records in a scene-referred layer: the color a
// display-referred layer would draw, decoded to linear light, so the layer
// takes exposure, bloom and tone mapping with the 3D content. A color above
// 1 decodes past 1, into HDR.

precision highp float;

#include <canvas_quad.glsl>

out vec4 frag_color;

void main() {
  frag_color = CanvasQuadLinear(CanvasQuadColor());
}
