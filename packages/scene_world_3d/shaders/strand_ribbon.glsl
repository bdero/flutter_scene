// The visible pass binds the real viewport in pixels. Other passes use the
// authored width so subpixel inflation does not thicken the shadow caster.
uniform StrandViewInfo {
  vec4 viewport;
}
strand_view_info;

void ExpandStrandRibbon(inout VertexInputs vertex, mat4 camera_transform,
                       mat3 object_to_world) {
  vec3 axis = vertex.world_tangent.xyz;
  if (dot(axis, axis) < 1e-8) axis = vec3(0.0, 1.0, 0.0);

  vec3 w_axis = vec3(camera_transform[0].w, camera_transform[1].w,
                     camera_transform[2].w);
  vec3 view = vertex.camera_position - vertex.world_position;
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
  float radius_scale = vertex.uv1.y > 0.5
      ? 1.0 : length(transpose(object_to_world) * side);
  float diameter = max(vertex.uv1.x, 0.0) * 2.0 * radius_scale;
  float raster_width = diameter;
  vec4 clip = camera_transform * vec4(vertex.world_position, 1.0);
  if (clip.w > 1e-4 && strand_view_info.viewport.z > 0.0) {
    vec4 delta = camera_transform * vec4(side, 0.0);
    // Differentiate the perspective divide along the billboard's width.
    // Converts a world-space displacement to pixels at this particular point.
    vec2 ndc_slope = (delta.xy - (clip.xy / clip.w) * delta.w) / clip.w;
    float pixels_per_unit = length(ndc_slope * strand_view_info.viewport.xy * 0.5);
    if (pixels_per_unit > 1e-4) {
      raster_width = max(diameter, strand_view_info.viewport.z / pixels_per_unit);
    }
  }
  vertex.uv1.y = diameter / max(raster_width, 1e-7);
  vertex.world_position += side * (vertex.uv.x - 0.5) * raster_width;
}
