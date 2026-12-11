// The vertex side of 2D canvas quad records, shared by the quad vertex
// shader and the motion vector one so both place a corner identically.
// Include after the precision statement.

uniform CanvasInfo {
  // Layer space to clip space.
  mat4 view_transform;
  // x 1 to take depth from view_transform (a layer placed in the 3D world)
  // rather than from the record, y 1 to snap axis-aligned quads to the
  // target's pixel grid, zw the target's size in pixels.
  vec4 view_params;
  // Maps a layer-space point (x, y, 0, 1) to its planar view depth, for a
  // world layer drawn into the depth prepass.
  vec4 depth_row;
}
canvas_info;

// The shared unit quad (slot 0), corners in [0, 1].
in vec2 corner;

// The record (slot 1, per instance).
in vec4 i_axes;   // xy the quad's x edge, zw its y edge, in layer units
in vec4 i_origin; // xy the corner at uv xy, z flags, w depth
in vec4 i_uv;     // xy the uv at the origin corner, zw the opposite corner
in vec4 i_color;  // premultiplied RGBA multiplied into the texel

out vec2 v_uv;
out vec4 v_color;
// x is 1 for a solid quad (texture ignored), y is 1 for a straight-alpha
// texture that needs premultiplying, z is 1 to sample mipmapped, w the
// coverage an edge ramp fades to (1 elsewhere), or -1 and -2 for a coverage
// atlas texture filled non-zero and even-odd.
out vec4 v_mode;
// Planar view depth, read only by the depth prepass fragment. Declared after
// the varyings every fragment reads so theirs keep their locations.
out float v_view_depth;
// The uv rect a strict record samples within (min xy, max zw), or an
// unbounded one.
out vec4 v_uv_rect;

#ifdef CANVAS_MATERIAL
// What a material reads beyond the above. See canvas_quad.glsl.
out vec2 v_corner;
out vec4 v_uv_span;
out vec2 v_layer_position;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item_vertex.glsl>
#endif
#endif

// Places the quad's corner, sets its varyings, and returns the layer-space
// point it placed.
vec2 CanvasQuadVertex() {
  // Flag bits decoded arithmetically; the value is a small exact integer.
  float flags = i_origin.z;
  vec2 p = i_origin.xy + i_axes.xy * corner.x + i_axes.zw * corner.y;
  // A triangle record holds its three vertices as positions (origin, x, y)
  // so triangles sharing a vertex place it identically, and the quad's
  // fourth corner collapses onto the second, leaving one triangle.
  vec2 triangle_vertex =
      corner.y > 0.5 && corner.x < 0.5 ? i_axes.zw
      : corner.x > 0.5 ? i_axes.xy : i_origin.xy;
  float triangle = mod(floor(flags * 0.125), 2.0);
  p = mix(p, triangle_vertex, triangle);
  mat4 view = canvas_info.view_transform;
  // An edge ramp pushes its outer side one device pixel out along the
  // mitered normals (uv) at its two ends, measured through the view's
  // derivative at the edge so it holds under perspective.
  float ramp = mod(floor(flags * 0.03125), 2.0);
  if (ramp > 0.5) {
    vec2 base = i_origin.xy + i_axes.xy * corner.x;
    vec2 normal = mix(i_uv.xy, i_uv.zw, corner.x);
    vec2 direction = normal / max(length(normal), 1e-12);
    vec4 at = view * vec4(base, 0.0, 1.0);
    vec4 along = view * vec4(direction, 0.0, 0.0);
    vec2 slope = (along.xy * at.w - at.xy * along.w) / (at.w * at.w);
    float pixels =
        length(slope * 0.5 * canvas_info.view_params.zw);
    p = base + normal * (corner.y / max(pixels, 1e-6));
  }
  gl_Position = view * vec4(p, 0.0, 1.0);

  // Pixel snapping moves each corner of an axis-aligned quad to the nearest
  // pixel corner, so neighbors keep sharing edges and nearest-sampled art
  // stays crisp. A rotated or skewed quad is left alone, since snapping its
  // corners apart would warp it as it turns.
  vec2 target = canvas_info.view_params.zw;
  vec2 x_edge = (view * vec4(i_axes.xy, 0.0, 0.0)).xy * target;
  vec2 y_edge = (view * vec4(i_axes.zw, 0.0, 0.0)).xy * target;
  float skew = min(abs(x_edge.y) + abs(y_edge.x),
                   abs(x_edge.x) + abs(y_edge.y));
  if (canvas_info.view_params.y > 0.5 && triangle < 0.5 && ramp < 0.5 &&
      skew < 1e-3) {
    vec2 pixel = (gl_Position.xy / gl_Position.w * 0.5 + 0.5) * target;
    pixel = floor(pixel + 0.5);
    gl_Position.xy = (pixel / target * 2.0 - 1.0) * gl_Position.w;
  }

  // A layer in the 3D world keeps its projected depth, tested against the
  // scene's. Otherwise a depth-tested run keeps a translucent shape from
  // blending a sample twice where it overlaps itself.
  gl_Position.z = mix(i_origin.w, gl_Position.z,
                      step(0.5, canvas_info.view_params.x));
  v_view_depth = dot(canvas_info.depth_row, vec4(p, 0.0, 1.0));
  v_uv = mix(i_uv.xy, i_uv.zw, corner);
  v_color = i_color;
  float coverage = mod(floor(flags * 0.015625), 2.0) *
                   (1.0 + mod(floor(flags * 0.0078125), 2.0));
  v_mode = vec4(mod(flags, 2.0),
                mod(floor(flags * 0.5), 2.0) +
                    2.0 * mod(floor(flags * 0.00390625), 2.0),
                mod(floor(flags * 0.25), 2.0),
                coverage > 0.5 ? -coverage : 1.0 - ramp * corner.y);
  v_uv_rect = mod(floor(flags * 0.0625), 2.0) > 0.5
                  ? vec4(min(i_uv.xy, i_uv.zw), max(i_uv.xy, i_uv.zw))
                  : vec4(-1e9, -1e9, 1e9, 1e9);
#ifdef CANVAS_MATERIAL
  v_corner = corner;
  v_uv_span = i_uv;
  v_layer_position = p;
#ifdef CANVAS_MATERIAL_ITEM
  CanvasItemVertex();
#endif
#endif
  return p;
}
