// Object mask for points, cut to each sprite. As an element id image it
// writes part of the point's index.

precision highp float;

#include <points_sprite.glsl>
#include <pick_id.glsl>

out vec4 frag_color;

void main() {
  vec4 sprite = PointSprite();
  if (sprite.a < frag_info.params.y) {
    discard;
  }
  frag_color = MaskOrElementId(v_pick_id, frag_info.params.w - 1.0);
}
