// Shades atlas-lane glyph quads (canvas_text_atlas.glsl).

precision highp float;

#include <canvas_text_atlas.glsl>
#include <canvas_linear.glsl>

out vec4 frag_color;

void main() {
  frag_color = CanvasLinearIf(
      CanvasCutoutIf(CanvasTextAtlasColor(), text_info.params.w),
      text_info.params.z);
}
