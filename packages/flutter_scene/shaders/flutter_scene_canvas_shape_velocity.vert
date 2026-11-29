// Motion vectors for 2D canvas shape records in a cut out world layer,
// placed as the shape vertex shader places them.

precision highp float;

#include <canvas_shape_vertex.glsl>
#include <canvas_motion_vertex.glsl>

void main() {
  vec4 placed = CanvasShapeVertex();
  CanvasMotion(placed.xy, i_previous_origin.xy +
                              mat2(i_previous_axes.xy, i_previous_axes.zw) *
                                  placed.zw);
}
