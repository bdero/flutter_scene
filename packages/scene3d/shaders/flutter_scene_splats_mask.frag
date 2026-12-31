// Object mask for Gaussian splats, cut to where a splat is solid enough to
// count as the surface under a pixel. As an element id image it writes part
// of the splat's index.

precision highp float;

#include <pick_id.glsl>

uniform SplatMaskInfo {
  // x: the coverage a fragment needs. y: 1 and 2 for the two element id
  // images, 0 for a plain mask.
  vec4 params;
}
splat_mask;

// The varyings of the splat vertex stage, in its order.
in vec2 v_quad;
in vec4 v_color;
flat in float v_splat_index;

out vec4 frag_color;

void main() {
  float alpha = v_color.a * exp(-0.5 * dot(v_quad, v_quad));
  if (alpha < splat_mask.params.x) {
    discard;
  }
  frag_color = MaskOrElementId(v_splat_index, splat_mask.params.y);
}
