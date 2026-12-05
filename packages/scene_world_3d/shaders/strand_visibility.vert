#include <strand_visibility_info.glsl>

in vec2 corner;
in vec3 segment_start;
in vec3 segment_end;
in vec2 radii;
in vec3 root_normal;
in vec3 pigment_start;
in vec3 pigment_end;
#ifdef STRAND_WET_POSE
in vec4 wet_start;
in vec4 wet_end;
#endif

out highp vec3 world_position;
out highp vec3 strand_normal;
out highp vec3 strand_tangent;
out highp vec3 pigment;
out highp vec2 profile; // Authored coverage fraction and signed ribbon width.
out highp float moisture;

out highp vec4 current_strand_clip;
out highp vec4 previous_strand_clip;

void main() {
  vec3 start = segment_start, end = segment_end;
  vec3 previous_local = mix(start, end, corner.x);
  moisture = 0.0;
#ifdef STRAND_WET_POSE
  previous_local = mix(previous_local, mix(wet_start.xyz, wet_end.xyz, corner.x),
                       groom.wetness.y);
  start = mix(start, wet_start.xyz, groom.wetness.x);
  end = mix(end, wet_end.xyz, groom.wetness.x);
  moisture = mix(wet_start.w, wet_end.w, corner.x) * groom.wetness.x;
#endif
  vec4 a = groom.model_to_clip * vec4(start, 1.0);
  vec4 b = groom.model_to_clip * vec4(end, 1.0);
  vec2 resolution = groom.resolution_population_layers.xy;
  vec3 local = mix(start, end, corner.x);
  world_position = (groom.model_to_world * vec4(local, 1.0)).xyz;
  strand_normal = mat3(groom.model_to_world) * root_normal;
  strand_tangent = mat3(groom.model_to_world) * (end - start);
  pigment = mix(pigment_start, pigment_end, corner.x);
  profile = vec2(0.0);
  current_strand_clip = groom.current_unjittered_clip * vec4(local, 1.0);
  previous_strand_clip = groom.previous_unjittered_clip * vec4(previous_local, 1.0);
  if (a.w < 1e-4 || b.w < 1e-4) {
    gl_Position = vec4(3.0, 3.0, 0.0, 1.0);
    return;
  }
  vec2 step_px = (b.xy / b.w - a.xy / a.w) * resolution;
  float step_squared = dot(step_px, step_px);
  if (step_squared < 1e-8) {
    gl_Position = vec4(3.0, 3.0, 0.0, 1.0);
    return;
  }
  vec2 perpendicular = vec2(-step_px.y, step_px.x) * inversesqrt(step_squared);
  float z = dot(world_position - groom.eye_radius.xyz, groom.forward_depth.xyz);
  float units = mix(z, 1.0, groom.scatter_projection.y);
  float radius = mix(radii.x, radii.y, corner.x) * groom.eye_radius.w;
  float projected = radius * resolution.y /
                    max(2.0 * units * groom.scatter_projection.z, 1e-4);
  float raster = max(projected, .72);
  vec4 clip = mix(a, b, corner.x);
  clip.xy += perpendicular * (2.0 * corner.y * raster) / resolution * clip.w;
  profile = vec2(projected / raster, corner.y);
  gl_Position = clip;
}
