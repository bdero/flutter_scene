// Shades analytic 2D canvas shapes (canvas_shape.glsl).

precision highp float;

#include <canvas_shape.glsl>
#include <canvas_linear.glsl>

out vec4 frag_color;

void main() {
  frag_color =
      CanvasLinearIf(CanvasCutoutIf(CanvasShapeColor(), v_cutout), v_scene);
}
