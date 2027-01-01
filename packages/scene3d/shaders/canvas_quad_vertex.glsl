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
  // A ramp's depth pass writes its coverage to depth and leaves the color.
  float depth_pass = mod(floor(flags * 0.001953125), 2.0);
  float world = step(0.5, canvas_info.view_params.x);
  if (ramp > 0.5) {
    vec2 base = i_origin.xy + i_axes.xy * corner.x;
    vec2 normal = mix(i_uv.xy, i_uv.zw, corner.x);
    vec2 direction = normal / max(length(normal), 1e-12);
    vec4 at = view * vec4(base, 0.0, 1.0);
    vec4 along = view * vec4(direction, 0.0, 0.0);
    vec2 slope = (along.xy * at.w - at.xy * along.w) / (at.w * at.w);
    vec2 pixel_slope = slope * 0.5 * canvas_info.view_params.zw;
    float pixels = max(length(pixel_slope), 1e-6);
    // A centered ramp straddles its edge and is as wide as a square pixel
    // is across along the normal, one pixel on an axis and root two on a
    // diagonal, so its coverage is the pixel's area inside the edge.
    float centered = mod(floor(flags * 0.0009765625), 2.0);
    float footprint = (abs(pixel_slope.x) + abs(pixel_slope.y)) / pixels;
    float across = (corner.y - 0.5 * centered) * mix(1.0, footprint, centered);
    // A world layer resolves overlap in the stencil, where a depth pass
    // would take the samples its color pass needs, so it draws nothing.
    across *= 1.0 - depth_pass * world;
    p = base + normal * (across / pixels);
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
  // blending a sample twice where it overlaps itself. Record depths sit in
  // [0.75, 1) in steps of 2^-24, which a 24 bit and a float depth buffer
  // both hold exactly. A ramp adds its coverage in 115 levels from the
  // second up, and its color pass two more, so after the depth pass only
  // the fragment covering a sample most passes. Two, since interpolation
  // may round a pass a level either way, and one apart could tie and leave
  // the sample undrawn. A ramp with no depth pass sits at one level above
  // those, so a sample takes the first such ramp to reach it. Scaled by w
  // so a view with perspective keeps the depth through its divide.
  float single_pass = mod(floor(flags * 0.00048828125), 2.0);
  float level = ramp * mix((1.0 - corner.y) * 115.0 + 4.0 - 2.0 * depth_pass,
                           123.0, single_pass);
  float record_depth = 0.75 + i_origin.w + level * 5.9604644775390625e-8;
  gl_Position.z = mix(record_depth * gl_Position.w, gl_Position.z, world);
  v_view_depth = dot(canvas_info.depth_row, vec4(p, 0.0, 1.0));
  v_uv = mix(i_uv.xy, i_uv.zw, corner);
  v_color = i_color * (1.0 - depth_pass);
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
