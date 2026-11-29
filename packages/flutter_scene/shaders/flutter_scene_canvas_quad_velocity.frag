// Motion vectors for 2D canvas quad records in a cut out world layer (see
// flutter_scene_velocity.frag): cut out exactly as the color draw is, then
// writes the motion beyond the camera's in uv, with the mask in blue.

precision highp float;

#define CANVAS_QUAD_CUTOUT
#include <canvas_quad.glsl>

uniform MotionJitter {
  // zw last frame's jitter in normalized device coordinates.
  vec4 jitter;
}
motion_jitter;

// Declared so the clips below keep their locations.
in float v_view_depth;
in vec4 v_previous_clip;
in vec4 v_still_clip;

out vec4 frag_color;

void main() {
  CanvasQuadCutout(CanvasQuadColor());
  vec2 previous = v_previous_clip.xy / max(v_previous_clip.w, 1e-6) -
                  motion_jitter.jitter.zw;
  vec2 still =
      v_still_clip.xy / max(v_still_clip.w, 1e-6) - motion_jitter.jitter.zw;
  frag_color = vec4((still.x - previous.x) * 0.5,
                    -(still.y - previous.y) * 0.5, 1.0, 1.0);
}
