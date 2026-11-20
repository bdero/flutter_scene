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
in vec4 i_origin; // xy the corner at uv xy, z flags, w unused
in vec4 i_uv;     // xy the uv at the origin corner, zw the opposite corner
in vec4 i_color;  // premultiplied RGBA multiplied into the texel

out vec2 v_uv;
out vec4 v_color;
// x is 1 for a solid quad (texture ignored), y is 1 for a straight-alpha
// texture that needs premultiplying, z is 1 to sample mipmapped.
out vec3 v_mode;

void main() {
  vec2 p = i_origin.xy + i_axes.xy * corner.x + i_axes.zw * corner.y;
  gl_Position = canvas_info.view_transform * vec4(p, 0.0, 1.0);
  v_uv = mix(i_uv.xy, i_uv.zw, corner);
  v_color = i_color;
  // Flag bits decoded arithmetically; the value is a small exact integer.
  float flags = i_origin.z;
  v_mode = vec3(mod(flags, 2.0), mod(floor(flags * 0.5), 2.0),
                mod(floor(flags * 0.25), 2.0));
}
