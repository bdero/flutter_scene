// Expands 2D canvas quad records (64 bytes each, one per instance) from a
// shared unit quad. See lib/src/canvas/quad_records.dart for the layout.

precision highp float;

#include <canvas_quad_vertex.glsl>

void main() {
  CanvasQuadVertex();
}
