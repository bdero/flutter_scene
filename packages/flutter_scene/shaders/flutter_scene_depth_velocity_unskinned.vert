// Position-only vertex shader for the merged camera depth + velocity prepass.
//
// Reads vertex position (slot 0) and per-instance current + previous model
// matrices (slot 1, 128 bytes/instance) so static and moving opaque meshes
// batch into instanced draws in a single geometry pass.

precision highp float;

uniform DepthVelocityFrameInfo {
  highp mat4 current_view_projection;
  highp mat4 previous_view_projection;
  highp vec4 current_previous_jitter; // xy: current jitter NDC, zw: previous jitter NDC
  highp vec4 camera_position;         // xyz: world-space eye
  highp vec4 camera_forward;          // xyz: normalized world-space forward
} frame_info;

uniform DepthVelocityDrawInfo {
  // The draw's depth-layer offset (xy) and tie-break rank (zw).
  highp vec4 depth_offset;
  // x: Material.depthBias, y: 1.0 when this batch moves, 0.0 when static.
  highp vec4 depth_bias_and_moving;
} draw_info;

#include <depth_bias.glsl>

in vec3 position;

in vec4 model_transform_0;
in vec4 model_transform_1;
in vec4 model_transform_2;
in vec4 model_transform_3;
in vec4 prev_model_transform_0;
in vec4 prev_model_transform_1;
in vec4 prev_model_transform_2;
in vec4 prev_model_transform_3;

out float v_view_depth;
out vec4 v_previous_clip;
out vec4 v_static_clip;
out float v_is_moving;

void main() {
  mat4 cur_model = mat4(model_transform_0, model_transform_1,
                        model_transform_2, model_transform_3);
  mat4 prev_model = mat4(prev_model_transform_0, prev_model_transform_1,
                         prev_model_transform_2, prev_model_transform_3);
  vec4 cur_world = cur_model * vec4(position, 1.0);
  vec4 prev_world = prev_model * vec4(position, 1.0);

  v_view_depth = dot(cur_world.xyz - frame_info.camera_position.xyz,
                     frame_info.camera_forward.xyz);
  v_previous_clip = frame_info.previous_view_projection * prev_world;
  v_static_clip = frame_info.previous_view_projection * cur_world;
  v_is_moving = draw_info.depth_bias_and_moving.y;

  vec3 draw_position = ApplyDepthBias(
      cur_world.xyz, frame_info.current_view_projection,
      frame_info.camera_position.xyz, draw_info.depth_bias_and_moving.x);
  vec4 clip_position =
      frame_info.current_view_projection * vec4(draw_position, 1.0);
  gl_Position = ApplyDepthOffset(
      clip_position, draw_info.depth_offset, model_transform_3.xyz,
      frame_info.current_view_projection, draw_position,
      frame_info.camera_position.xyz);
}
