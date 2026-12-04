#include <strand_corner.glsl>

// The visible pass binds the real viewport in pixels. Other passes use the
// authored width so subpixel inflation does not thicken the shadow caster.
uniform StrandViewInfo {
  vec4 viewport;
}
strand_view_info;

void ExpandStrandRibbon(inout VertexInputs vertex, mat4 camera_transform,
                       mat3 object_to_world) {
  float coverage;
  vertex.world_position = StrandCorner(
      vertex.world_position, vertex.world_tangent.xyz, vertex.camera_position,
      vertex.uv, vertex.uv1, camera_transform, object_to_world,
      strand_view_info.viewport.xyz, coverage);
  vertex.uv1.y = coverage;
}
