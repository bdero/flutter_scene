uniform CoatVisibilityInfo {
  highp mat4 model_to_clip;
  highp mat4 model_to_world;
  highp vec4 eye_ortho;
  highp vec4 forward_scale;
  highp vec4 resolution;
  highp vec4 light;
} coat;

in vec3 segment_start;
in vec3 segment_end;
in vec4 segment_corner; // world radii, along, across
out highp vec4 sample_info; // depth, coverage, across, tangent/light

void main() {
  vec4 a = coat.model_to_clip * vec4(segment_start, 1.0);
  vec4 b = coat.model_to_clip * vec4(segment_end, 1.0);
  float t = segment_corner.z;
  vec4 clip = mix(a, b, t);
  highp vec3 p = (coat.model_to_world *
                 vec4(mix(segment_start, segment_end, t), 1.0)).xyz;
  float z = dot(p - coat.eye_ortho.xyz, coat.forward_scale.xyz);
  if (a.w < 1e-4 || b.w < 1e-4 || z <= 0.0) {
    gl_Position = vec4(3.0, 3.0, 0.0, 1.0);
    sample_info = vec4(0.0);
    return;
  }
  vec2 step_px = (b.xy / b.w - a.xy / a.w) * coat.resolution.xy;
  vec2 n = vec2(-step_px.y, step_px.x) * inversesqrt(max(dot(step_px, step_px), 1e-8));
  float units = mix(z, 1.0, coat.eye_ortho.w);
  float radius = mix(segment_corner.x, segment_corner.y, t);
  float projected = radius * coat.resolution.y /
                    max(2.0 * units * coat.forward_scale.w, 1e-4);
  float raster = max(projected, 0.65);
  clip.xy += n * (2.0 * segment_corner.w * raster) / coat.resolution.xy * clip.w;
  vec3 tangent = mat3(coat.model_to_world) * (segment_end - segment_start);
  float light_angle = dot(tangent, coat.light.xyz) *
                      inversesqrt(max(dot(tangent, tangent), 1e-8));
  sample_info = vec4(z, projected / raster, segment_corner.w,
                     sqrt(max(1.0 - light_angle * light_angle, 0.0)));
  gl_Position = clip;
}
