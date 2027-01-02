// The depth prepass, shadow and motion vector outputs of a 2D canvas record
// kind in a cut out world layer: cut out exactly as the color draw is, then
// written as flutter_scene_linear_depth_normal.frag,
// flutter_scene_depth_only.frag and flutter_scene_velocity.frag write theirs.
// Define CANVAS_KIND_COLOR as the kind's color function and one of
// CANVAS_OUTPUT_DEPTH, CANVAS_OUTPUT_SHADOW and CANVAS_OUTPUT_VELOCITY, then
// include after the kind's fragment include.

uniform CutoutInfo {
  // x the alpha below which a sample is discarded. For the depth prepass, yz
  // the layer's eye-facing view-space normal, octahedral encoded, and w its
  // roughness.
  vec4 cutout;
}
cutout_info;

#ifdef CANVAS_OUTPUT_VELOCITY
uniform MotionJitter {
  // zw last frame's jitter in normalized device coordinates.
  vec4 jitter;
}
motion_jitter;

// After the kind's varyings, as the motion vertex stage writes them.
in vec4 v_previous_clip;
in vec4 v_still_clip;
#endif

out vec4 frag_color;

void main() {
  if (CANVAS_KIND_COLOR().a < cutout_info.cutout.x) {
    discard;
  }
#if defined(CANVAS_OUTPUT_DEPTH)
  frag_color = vec4(v_view_depth, cutout_info.cutout.yzw);
#elif defined(CANVAS_OUTPUT_SHADOW)
  frag_color = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0);
#else
  vec2 previous = v_previous_clip.xy / max(v_previous_clip.w, 1e-6) -
                  motion_jitter.jitter.zw;
  vec2 still =
      v_still_clip.xy / max(v_still_clip.w, 1e-6) - motion_jitter.jitter.zw;
  frag_color = vec4((still.x - previous.x) * 0.5,
                    -(still.y - previous.y) * 0.5, 1.0, 1.0);
#endif
}
