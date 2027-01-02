// Fragment shader for VelocityPass.
//
// Outputs object-space motion delta beyond camera motion in RG, and 1.0 mask in B.

// Mirrors the vertex stage's block member for member and in precision;
// WebGL2 refuses to link the program otherwise.
uniform VelocityFrameInfo {
  highp mat4 current_view_projection;
  highp mat4 previous_view_projection;
  highp vec4 current_previous_jitter; // xy: current jitter NDC, zw: previous jitter NDC
  highp vec4 camera_position;         // xyz: world-space eye
  highp vec4 camera_forward;
} frame_info;

// The view depth the prepass drew, at the size of this target.
uniform highp sampler2D linear_depth;

in vec4 v_current_clip;
in vec4 v_previous_clip;
in vec4 v_static_clip;
in highp float v_view_depth;

out vec4 frag_color;

void main() {
  // The prepass may round the same position differently, so its depth is matched
  // within a tolerance instead of by an equal depth test.
  if (frame_info.camera_forward.w > 0.5) {
    highp float drawn = texelFetch(linear_depth, ivec2(gl_FragCoord.xy), 0).r;
    if (abs(drawn - v_view_depth) > 0.001 * abs(v_view_depth)) discard;
  }

  vec2 cur_ndc = (v_current_clip.xy / max(v_current_clip.w, 1e-6)) - frame_info.current_previous_jitter.xy;
  vec2 prev_ndc = (v_previous_clip.xy / max(v_previous_clip.w, 1e-6)) - frame_info.current_previous_jitter.zw;
  vec2 static_ndc = (v_static_clip.xy / max(v_static_clip.w, 1e-6)) - frame_info.current_previous_jitter.zw;

  // Object motion delta in UV:
  // In UV space, delta_uv.x = delta_ndc.x * 0.5, delta_uv.y = -delta_ndc.y * 0.5
  vec2 object_delta_uv = vec2((static_ndc.x - prev_ndc.x) * 0.5, -(static_ndc.y - prev_ndc.y) * 0.5);

  frag_color = vec4(object_delta_uv, 1.0, 1.0);
}
