// Shades atlas-lane glyph quads: coverage from the single-channel atlas page,
// gamma corrected by text luminance (text_gamma.glsl), times the record's
// premultiplied color. The vertex stage is the quad pipeline's.

precision highp float;

#include <canvas_linear.glsl>
#include <text_gamma.glsl>

uniform sampler2D glyph_coverage;

uniform TextInfo {
  // x contrast, y gamma, z 1 when colors are scene-referred, w the alpha
  // below which a sample of a cut out layer is discarded, or -1 to blend.
  vec4 params;
}
text_info;

in vec2 v_uv;
in vec4 v_color;
in vec3 v_mode;

out vec4 frag_color;

void main() {
  float coverage = texture(glyph_coverage, v_uv).r;
  frag_color = CanvasLinearIf(
      CanvasCutoutIf(
          v_color * TextPreblend(coverage, v_color, text_info.params.xy),
          text_info.params.w),
      text_info.params.z);
}
