vec3 StrandCorner(vec3 center, vec3 axis, vec3 camera_position,
                  vec2 corner, vec2 radius, mat4 camera_transform,
                  mat3 object_to_world, vec3 viewport, out float coverage) {
  if (dot(axis, axis) < 1e-8) axis = vec3(0.0, 1.0, 0.0);

  vec3 w_axis = vec3(camera_transform[0].w, camera_transform[1].w,
                     camera_transform[2].w);
  vec3 view = camera_position - center;
  if (dot(w_axis, w_axis) < 1e-10) {
    vec3 screen_x = vec3(camera_transform[0].x, camera_transform[1].x,
                         camera_transform[2].x);
    vec3 screen_y = vec3(camera_transform[0].y, camera_transform[1].y,
                         camera_transform[2].y);
    vec3 parallel_view = cross(screen_x, screen_y);
    view = dot(parallel_view, view) < 0.0 ? -parallel_view : parallel_view;
  }
  vec3 side = cross(axis, view);
  if (dot(side, side) < 1e-10) {
    vec3 fallback = abs(axis.y) < 0.9 ? vec3(0.0, 1.0, 0.0)
                                       : vec3(1.0, 0.0, 0.0);
    side = cross(axis, fallback);
  }
  side = normalize(side);
  float radius_scale = radius.y > 0.5
      ? 1.0 : length(transpose(object_to_world) * side);
  float diameter = max(radius.x, 0.0) * 2.0 * radius_scale;
  float raster_width = diameter;
  vec4 clip = camera_transform * vec4(center, 1.0);
  if (clip.w > 1e-4 && viewport.z > 0.0) {
    vec4 delta = camera_transform * vec4(side, 0.0);
    // Differentiate the perspective divide along the billboard's width.
    // Converts a world-space displacement to pixels at this particular point.
    vec2 ndc_slope = (delta.xy - (clip.xy / clip.w) * delta.w) / clip.w;
    float pixels_per_unit = length(ndc_slope * viewport.xy * 0.5);
    if (pixels_per_unit > 1e-4) {
      raster_width = max(diameter, viewport.z / pixels_per_unit);
    }
  }
  coverage = diameter / max(raster_width, 1e-7);
  return center + side * (corner.x - 0.5) * raster_width;
}
