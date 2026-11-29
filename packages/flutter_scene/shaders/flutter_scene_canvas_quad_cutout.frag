// Shades 2D canvas quad records in a display-referred cutout layer: samples
// whose alpha is below the layer's cutoff are discarded and the rest drawn
// opaque, so the layer can write depth.

precision highp float;

#define CANVAS_QUAD_CUTOUT
#include <canvas_quad.glsl>

out vec4 frag_color;

void main() {
  frag_color = CanvasQuadCutout(CanvasQuadColor());
}
