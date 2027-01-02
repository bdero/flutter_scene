// Shades color glyph records (canvas_color_glyph.glsl).

precision highp float;

#include <canvas_color_glyph.glsl>
#include <canvas_linear.glsl>

out vec4 frag_color;

void main() {
  frag_color = CanvasLinearIf(CanvasCutoutIf(CanvasColorGlyphColor(), v_cutout),
                              v_scene);
}
