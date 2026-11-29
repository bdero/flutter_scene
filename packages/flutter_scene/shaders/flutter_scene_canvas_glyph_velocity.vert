// Motion vectors for 2D canvas glyph records in a cut out world layer,
// placed as the glyph vertex shader places them. The dilation moves with
// the glyph unturned, a sub-pixel difference.

precision highp float;

#include <canvas_glyph_vertex.glsl>
#include <canvas_motion_vertex.glsl>

void main() {
  vec4 placed = CanvasGlyphVertex();
  vec2 em = placed.zw;
  vec2 dilation =
      placed.xy - (i_origin.xy + i_axes.xy * em.x + i_axes.zw * em.y);
  CanvasMotion(placed.xy, i_previous_origin.xy + i_previous_axes.xy * em.x +
                              i_previous_axes.zw * em.y + dilation);
}
