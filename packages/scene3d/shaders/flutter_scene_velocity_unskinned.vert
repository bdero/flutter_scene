// Vertex shader for unskinned moving objects rendering velocity.
//
// Computes current NDC position, previous NDC position under previous world
// transform and camera projection, and static previous NDC position under
// current world transform and previous camera projection.

uniform VelocityFrameInfo {
  mat4 current_view_projection;
  mat4 previous_view_projection;
  vec4 current_previous_jitter; // xy: current jitter NDC, zw: previous jitter NDC
  vec4 camera_position;         // xyz: world-space eye
  // xyz: normalized world-space forward. w: 1 to draw only where linear_depth
  // holds this surface.
  vec4 camera_forward;
} frame_info;

#include <velocity_morph.glsl>

in vec3 position;

in vec4 model_transform_0;
in vec4 model_transform_1;
in vec4 model_transform_2;
in vec4 model_transform_3;
in vec4 prev_model_transform_0;
in vec4 prev_model_transform_1;
in vec4 prev_model_transform_2;
in vec4 prev_model_transform_3;

out vec4 v_current_clip;
out vec4 v_previous_clip;
out vec4 v_static_clip;
out float v_view_depth;

void main() {
  mat4 cur_model = mat4(model_transform_0, model_transform_1,
                        model_transform_2, model_transform_3);
  mat4 prev_model = mat4(prev_model_transform_0, prev_model_transform_1,
                         prev_model_transform_2, prev_model_transform_3);
  vec4 cur_world = cur_model * vec4(MorphedPosition(position), 1.0);
  vec4 prev_world = prev_model * vec4(PreviousMorphedPosition(position), 1.0);

  v_current_clip = frame_info.current_view_projection * cur_world;
  v_previous_clip = frame_info.previous_view_projection * prev_world;
  v_static_clip = frame_info.previous_view_projection * cur_world;

  v_view_depth = dot(cur_world.xyz - frame_info.camera_position.xyz,
                     frame_info.camera_forward.xyz);
  gl_Position = v_current_clip;
}
