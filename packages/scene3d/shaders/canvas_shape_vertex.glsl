// The vertex side of 2D canvas shape records, shared by the shape vertex
// shader and the motion vector one so both place a corner identically.
// Include after the precision statement.
//
// Expands 2D canvas shape records (128 bytes each, one per instance) into
// bounds quads for the analytic shape fragment shader. The device pixel size,
// the stroke and antialiasing padding, and the one-pixel minimum follow
// Impeller's signed distance shapes (impeller/entity/geometry/
// uber_sdf_geometry.cc and impeller/display_list/canvas.cc), so edges match
// Flutter's canvas. See lib/src/canvas/quad_records.dart for the layout.


uniform ShapeInfo {
  // Layer space to clip space.
  mat4 view_transform;
  // xy the target size in pixels, z 1 in a layer placed in the 3D world, w
  // 1 when its colors are scene-referred.
  vec4 viewport;
  // x the alpha below which a sample of a cut out layer is discarded, or -1
  // to blend.
  vec4 cutout;
  // Maps a layer-space point (x, y, 0, 1) to its planar view depth, for a
  // world layer drawn into the depth prepass.
  vec4 depth_row;
}
shape_info;

// The shared unit quad (slot 0), corners in [0, 1].
in vec2 corner;

// The record (slot 1, per instance).
in vec4 i_axes;   // the local x axis (xy) and y axis (zw) in layer units
in vec4 i_origin; // xy the origin in layer units, z flags (bit 0: round caps
                  // sized after the pixel minimum, bits 1 and 2: a
                  // superellipse quadrant's index), w shape type
in vec4 i_color;  // straight-alpha RGBA
in vec4 i_shape;  // xy the center, zw the half extents, local units
in vec4 i_radii;  // corner radii, bottom right, top right, bottom left, top
                  // left; a gradient triangle's third corner and focal point;
                  // a blurred round rect's adjust (xy), radius and exponent
in vec4 i_stroke; // x width, y join, z stroked, w pixel minimum mode; a
                  // superellipse quadrant's splits instead
in vec4 i_gradient; // x kind (0 none, 1 linear, 2 radial), y ramp row, z
                    // tile mode
in vec4 i_gradient_points; // a linear gradient's ends, or a radial one's
                           // center and radius, local units

out vec2 v_position;   // relative to the shape center, local units
out vec4 v_color;      // straight-alpha RGBA after the pixel minimum fade
out vec4 v_shape;      // x type, y superellipse quadrant, zw half extents
out vec4 v_radii;
out vec4 v_stroke;     // x width, y join, z stroked
out vec2 v_pixel_size; // one device pixel in local units, per axis
// 1 to decode the color to linear light. Declared last so the other
// varyings keep their locations.
out float v_scene;
out float v_cutout;
out vec4 v_gradient;        // as i_gradient
out vec4 v_gradient_points; // as i_gradient_points, relative to the center
// Planar view depth, read only by the depth prepass output.
out float v_view_depth;

#ifdef CANVAS_MATERIAL
// What a material reads beyond the above. See canvas_shape.glsl.
out vec4 v_material;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item_vertex.glsl>
#endif
#endif

// Places the shape's corner, sets its varyings, and returns the layer-space
// point it placed (xy) and that point in the record's local frame (zw), so
// the point is origin + axes * zw.
vec4 CanvasShapeVertex() {
  mat2 axes = mat2(i_axes.xy, i_axes.zw);
  // The view's derivative at the shape's center, which a perspective view
  // divides by the center's w; a flat view's is just its linear part.
  mat4 m = shape_info.view_transform;
  vec4 center = m * vec4(axes * i_shape.xy + i_origin.xy, 0.0, 1.0);
  mat2 linear = mat2(m[0].xy, m[1].xy);
  vec2 w_slope = vec2(m[0].w, m[1].w);
  mat2 view = (linear * center.w -
               mat2(center.xy * w_slope.x, center.xy * w_slope.y)) /
              (center.w * center.w);
  mat2 to_pixels =
      mat2(0.5 * shape_info.viewport.x, 0.0, 0.0, 0.5 * shape_info.viewport.y);
  // Local units to target pixels. The sign of y does not matter below.
  mat2 device = to_pixels * view * axes;
  vec2 basis_x = device[0];
  vec2 basis_y = device[1];

  // Matrix::GetTransformedPixelSize.
  vec2 pixel_size;
  float det = basis_x.x * basis_y.y - basis_x.y * basis_y.x;
  if (basis_x.y == 0.0 && basis_y.x == 0.0) {
    pixel_size = vec2(1.0 / abs(basis_x.x), 1.0 / abs(basis_y.y));
  } else {
    pixel_size = vec2(length(basis_y), length(basis_x)) / abs(det);
  }

  vec2 half_size = i_shape.zw;
  vec4 color = i_color;
  // A superellipse quadrant has no stroke or pixel minimum, its splits
  // riding there. A gradient triangle has neither either.
  bool quadrant_shape = i_origin.w > 5.5 && i_origin.w < 6.5;
  bool triangle = i_origin.w > 6.5 && i_origin.w < 7.5;
  // A blurred round rect, which has neither either.
  bool blurred = i_origin.w > 7.5;
  // Rect::ExpandToMinTransformedSize, with the alpha scaled by the area ratio
  // unless the record keeps it (hairline lines).
  float pixel_minimum = quadrant_shape ? 0.0 : i_stroke.w;
  if (pixel_minimum > 0.5) {
    vec2 min_size = 1.0 / vec2(length(basis_x), length(basis_y));
    vec2 size = 2.0 * half_size;
    vec2 expanded = max(size, min_size);
    if (pixel_minimum < 1.5) {
      color.a *= (size.x * size.y) / (expanded.x * expanded.y);
    }
    half_size = 0.5 * expanded;
  }

  // UberSDFGeometry::GetExpandedBounds, one antialiasing pixel plus half the
  // stroke, the stroke at least one pixel wide.
  vec2 pad = pixel_size;
  if (blurred) {
    // As far as its blur reaches, which rides where a stroke's width does.
    pad = vec2(i_stroke.x);
  } else if (i_stroke.z > 0.5 && !quadrant_shape) {
    pad += 0.5 * max(vec2(i_stroke.x), pixel_size);
  }
  vec2 local = (corner * 2.0 - 1.0) * (half_size + pad);
  float quadrant = mod(floor(i_origin.z / 2.0), 4.0);
  if (quadrant_shape) {
    // The bounds, which Flutter's canvas draws without padding
    // (ComplexRoundedSuperellipseContents). Every quadrant covers all of
    // them so each sees the same interpolated position, and they agree on
    // which one a pixel on a border between them belongs to.
    local = (corner * 2.0 - 1.0) * half_size;
  }
  vec2 shape_point = i_shape.xy + local;
  if (triangle) {
    // A gradient triangle places its own corners, in the gradient's space,
    // the fourth repeating the third.
    shape_point = corner.y > 0.5   ? i_radii.xy
                  : corner.x > 0.5 ? i_shape.zw
                                   : i_shape.xy;
    local = shape_point;
  }
  vec2 layer = axes * shape_point + i_origin.xy;
  gl_Position = shape_info.view_transform * vec4(layer, 0.0, 1.0);
  // A shape that maps to a line or a point covers nothing.
  if (det == 0.0) {
    gl_Position = vec4(0.0);
  }

  v_position = local;
  v_color = color;
  v_shape = vec4(i_origin.w, quadrant, half_size);
  // A thin round-capped line's ends round over its widened thickness.
  v_radii = mix(i_radii, vec4(half_size.y), mod(i_origin.z, 2.0));
  // An analytic circle takes the local size of a pixel along the most
  // stretched axis (one over the transform's largest basis length), which
  // sizes the geometry the engine tessellates around it.
  if (i_origin.w > 4.5 && i_origin.w < 5.5) {
    v_radii.x = 1.0 / max(length(basis_x), length(basis_y));
  }
  v_stroke = i_stroke;
  v_pixel_size = pixel_size;
  v_scene = shape_info.viewport.w;
  v_gradient = i_gradient;
  // Gradient points move to the center; a superellipse's corner circle
  // centers ride here as they are, and a gradient triangle's position is
  // already in the gradient's space.
  v_gradient_points =
      i_origin.w > 3.5
          ? i_gradient_points
          : i_gradient_points - vec4(i_shape.xy,
                                     mix(i_shape.xy, vec2(0.0),
                                         step(1.5, i_gradient.x)));
  v_cutout = shape_info.cutout.x;
  v_view_depth = dot(shape_info.depth_row, vec4(layer, 0.0, 1.0));
#ifdef CANVAS_MATERIAL
  // A gradient triangle has no bounds of its own.
  // TODO(canvas-material-item-rect): pass the item's rect, so a path's
  // triangles share one uv across the path.
  v_material = vec4(
      triangle ? vec2(0.5) : local / max(2.0 * half_size, vec2(1e-12)) + 0.5,
      layer);
#ifdef CANVAS_MATERIAL_ITEM
  CanvasItemVertex();
#endif
#endif
  return vec4(layer, shape_point);
}
