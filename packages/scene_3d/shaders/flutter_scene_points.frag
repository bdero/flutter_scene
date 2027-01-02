// Point cloud fragment stage. Outputs linear HDR premultiplied by alpha, as
// an opaque cutout or blended in the translucent pass.

precision highp float;

#include <points_sprite.glsl>

out vec4 frag_color;

void main() {
  vec4 sprite = PointSprite();
  if (frag_info.params.z < 0.5) {
    if (sprite.a < frag_info.params.y) {
      discard;
    }
    frag_color = vec4(sprite.rgb, 1.0);
  } else {
    // A zero output alpha under premultiplied source-over adds the color.
    frag_color = vec4(sprite.rgb * sprite.a,
                      mix(sprite.a, 0.0, frag_info.params.w));
  }
}
