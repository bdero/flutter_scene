// Camera depth prepass for points. Writes the planar view-space depth of
// the point's center over its sprite, like LinearDepthFragment.

precision highp float;

#include <points_sprite.glsl>

uniform DepthInfo {
  // xyz: normalized world-space camera forward. w: unused.
  vec4 camera_forward;
}
depth_info;

out vec4 frag_color;

void main() {
  vec4 sprite = PointSprite();
  if (sprite.a < frag_info.params.y) {
    discard;
  }
  float view_depth = -dot(v_viewvector, depth_info.camera_forward.xyz);
  frag_color = vec4(view_depth, 0.0, 0.0, 1.0);
}
