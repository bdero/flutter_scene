// Shades curve-lane glyph records (canvas_glyph.glsl).

precision highp float;

#include <canvas_glyph.glsl>
#include <canvas_linear.glsl>

out vec4 frag_color;

void main() {
  frag_color =
      CanvasLinearIf(CanvasCutoutIf(CanvasGlyphColor(), v_cutout), v_scene);
}
