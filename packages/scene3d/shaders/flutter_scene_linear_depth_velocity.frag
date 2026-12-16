#version 460 core

// Fragment shader for the merged camera depth + velocity prepass.
//
// Writes planar view-space depth to location 0 (matching LinearDepthFragment)
// and object-space motion delta beyond camera motion to location 1 (matching
// VelocityFragment for moving draws, zero for static draws).

precision highp float;

// Mirrors the vertex stage's block member for member and in precision;
// WebGL2 refuses to link the program otherwise.
uniform DepthVelocityFrameInfo {
  highp mat4 current_view_projection;
  highp mat4 previous_view_projection;
  highp vec4 current_previous_jitter; // xy: current jitter NDC, zw: previous jitter NDC
  highp vec4 camera_position;         // xyz: world-space eye
  highp vec4 camera_forward;          // xyz: normalized world-space forward
} frame_info;

in float v_view_depth;
in vec4 v_previous_clip;
in vec4 v_static_clip;
in float v_is_moving;

layout(location = 0) out vec4 frag_depth;
layout(location = 1) out vec4 frag_velocity;

void main() {
  frag_depth = vec4(v_view_depth, 0.0, 0.0, 1.0);
  if (v_is_moving > 0.5) {
    vec2 prev_ndc = (v_previous_clip.xy / max(v_previous_clip.w, 1e-6)) -
                    frame_info.current_previous_jitter.zw;
    vec2 static_ndc = (v_static_clip.xy / max(v_static_clip.w, 1e-6)) -
                      frame_info.current_previous_jitter.zw;
    vec2 object_delta_uv = vec2((static_ndc.x - prev_ndc.x) * 0.5,
                                -(static_ndc.y - prev_ndc.y) * 0.5);
    frag_velocity = vec4(object_delta_uv, 1.0, 1.0);
  } else {
    frag_velocity = vec4(0.0);
  }
}
