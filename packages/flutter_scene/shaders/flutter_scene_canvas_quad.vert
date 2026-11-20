// Expands 2D canvas quad records (64 bytes each, one per instance) from a
// shared unit quad. See lib/src/canvas/quad_records.dart for the layout.

precision highp float;

uniform CanvasInfo {
  // Layer space to clip space.
  mat4 view_transform;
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
// texture that needs premultiplying, z is 1 to sample mipmapped.
out vec3 v_mode;

void main() {
  // Flag bits decoded arithmetically; the value is a small exact integer.
  float flags = i_origin.z;
  vec2 p = i_origin.xy + i_axes.xy * corner.x + i_axes.zw * corner.y;
  // A triangle record holds its three vertices as positions (origin, x, y)
  // so triangles sharing a vertex place it identically, and the quad's
  // fourth corner collapses onto the second, leaving one triangle.
  vec2 triangle_vertex =
      corner.y > 0.5 && corner.x < 0.5 ? i_axes.zw
      : corner.x > 0.5 ? i_axes.xy : i_origin.xy;
  p = mix(p, triangle_vertex, mod(floor(flags * 0.125), 2.0));
  gl_Position = canvas_info.view_transform * vec4(p, 0.0, 1.0);
  // A depth-tested run keeps a translucent shape from blending a sample
  // twice where it overlaps itself.
  gl_Position.z = i_origin.w;
  v_uv = mix(i_uv.xy, i_uv.zw, corner);
  v_color = i_color;
  v_mode = vec3(mod(flags, 2.0), mod(floor(flags * 0.5), 2.0),
                mod(floor(flags * 0.25), 2.0));
}
