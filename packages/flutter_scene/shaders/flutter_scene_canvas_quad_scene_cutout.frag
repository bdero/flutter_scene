// Shades 2D canvas quad records in a scene-referred cutout layer: cut out as
// in flutter_scene_canvas_quad_cutout.frag, then decoded to linear light as
// in flutter_scene_canvas_quad_scene.frag.

precision highp float;

#define CANVAS_QUAD_CUTOUT
#include <canvas_quad.glsl>

out vec4 frag_color;

void main() {
  frag_color = CanvasQuadLinear(CanvasQuadCutout(CanvasQuadColor()));
}
