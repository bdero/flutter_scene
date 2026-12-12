#include <strand_visibility_info.glsl>
#include <strand_fragment_coverage.glsl>

layout(location = 0) in highp vec3 world_position;
layout(location = 4) in highp vec2 profile;
layout(location = 0) out float front_depth;

void main() {
  float z = dot(world_position - groom.eye_radius.xyz, groom.forward_depth.xyz);
  // Tiny antialiasing fringes still contribute to opacity during accumulation,
  // but they should not choose the split for the whole pixel.
  if (StrandCoverage(z, profile) < 0.025) discard;
  front_depth = z;
}
