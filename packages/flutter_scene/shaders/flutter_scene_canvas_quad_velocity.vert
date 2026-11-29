// Motion vectors for 2D canvas quad records in a cut out world layer. Places
// each corner exactly as the quad vertex shader does, where the depth
// prepass drew it, and carries where it was last frame and where it is now
// through last frame's camera, for VelocityPass's object motion.

precision highp float;

#include <canvas_quad_vertex.glsl>

uniform CanvasMotionInfo {
  // Layer space last frame to clip space through last frame's camera.
  mat4 previous_transform;
  // Layer space now to clip space through last frame's camera.
  mat4 still_transform;
  // x 1 when no record moved within the layer since last frame, so the
  // records stand where they did.
  vec4 params;
}
motion_info;

// The record's corners last frame (slot 2, per instance), laid out as its
// axes and origin are.
in vec4 i_previous_axes;
in vec4 i_previous_origin;

out vec4 v_previous_clip;
out vec4 v_still_clip;

void main() {
  vec2 p = CanvasQuadVertex();
  vec2 previous = i_previous_origin.xy + i_previous_axes.xy * corner.x +
                  i_previous_axes.zw * corner.y;
  vec2 previous_triangle =
      corner.y > 0.5 && corner.x < 0.5 ? i_previous_axes.zw
      : corner.x > 0.5 ? i_previous_axes.xy : i_previous_origin.xy;
  previous = mix(previous, previous_triangle,
                 mod(floor(i_origin.z * 0.125), 2.0));
  previous = mix(previous, p, step(0.5, motion_info.params.x));
  v_previous_clip = motion_info.previous_transform * vec4(previous, 0.0, 1.0);
  v_still_clip = motion_info.still_transform * vec4(p, 0.0, 1.0);
}
