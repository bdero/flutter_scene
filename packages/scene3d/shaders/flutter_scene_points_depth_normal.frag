// Camera depth prepass for points when a consumer also reads normals. A
// sprite faces the camera, so it writes the view axis as its normal and full
// roughness, which keeps reflections off it.

precision highp float;

#include <points_sprite.glsl>

// The layout of LinearDepthNormalFragment's block, which the pass fills.
uniform DepthNormalInfo {
  vec4 camera_forward;
  vec4 camera_right;
  vec4 camera_up;
  vec4 roughness_uv_transform;
  vec4 roughness_uv_rotation;
  vec4 base_color_uv_transform;
  vec4 base_color_uv_rotation;
}
info;

out vec4 frag_color;

void main() {
  vec4 sprite = PointSprite();
  if (sprite.a < frag_info.params.y) {
    discard;
  }
  float view_depth = -dot(v_viewvector, info.camera_forward.xyz);
  // The octahedral encoding of the view-space normal (0, 0, -1).
  frag_color = vec4(view_depth, 1.0, 1.0, 1.0);
}
