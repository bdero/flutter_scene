// Carries a 2D canvas record's point where it was last frame and where it is
// now through last frame's camera, for VelocityPass's object motion. Include
// after the record kind's vertex include.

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

// The record's axes and origin last frame (slot 2, per instance).
in vec4 i_previous_axes;
in vec4 i_previous_origin;

out vec4 v_previous_clip;
out vec4 v_still_clip;

// Writes the motion of the layer-space point [p], which stood at [previous]
// last frame.
void CanvasMotion(vec2 p, vec2 previous) {
  previous = mix(previous, p, step(0.5, motion_info.params.x));
  v_previous_clip = motion_info.previous_transform * vec4(previous, 0.0, 1.0);
  v_still_clip = motion_info.still_transform * vec4(p, 0.0, 1.0);
}
