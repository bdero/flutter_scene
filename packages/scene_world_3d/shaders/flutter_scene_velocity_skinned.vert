// Vertex shader for skinned moving objects rendering deformation velocity.
//
// Reads the current and previous frame's joint matrices to compute current
// and previous deformed clip positions.

uniform VelocityFrameInfo {
  mat4 current_view_projection;
  mat4 previous_view_projection;
  vec4 current_previous_jitter; // xy: current jitter NDC, zw: previous jitter NDC
  vec4 camera_position;         // xyz: world-space eye
} frame_info;

uniform VelocitySkinnedModelInfo {
  mat4 current_model_transform;
  mat4 previous_model_transform;
  float current_joint_texture_size;
  float previous_joint_texture_size;
  float enable_skinning;
  float depth_bias; // Material.depthBias
  // The material's depth-layer offset, matching the depth prepass (see
  // ApplyDepthOffset).
  vec4 depth_offset;
} model_info;

#include <depth_bias.glsl>

// Two palettes share this stage's uniform budget, so each holds fewer joints
// than the color pass's.
#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY 56
#include <flutter_scene_joint_palette.glsl>

#ifdef FLUTTER_SCENE_JOINT_PALETTE
uniform JointPalette {
  vec4 rows[3 * FLUTTER_SCENE_JOINT_PALETTE_CAPACITY];
}
joint_palette;
uniform PreviousJointPalette {
  vec4 rows[3 * FLUTTER_SCENE_JOINT_PALETTE_CAPACITY];
}
previous_joint_palette;
#else
uniform sampler2D current_joints_texture;
uniform sampler2D previous_joints_texture;
#endif

in vec3 position;
in vec4 joints;
in vec4 weights;

out vec4 v_current_clip;
out vec4 v_previous_clip;
out vec4 v_static_clip;

void main() {
  vec4 pos = vec4(position, 1.0);
  vec4 cur_deformed = pos;
  vec4 prev_deformed = pos;

  if (model_info.enable_skinning > 0.5) {
    // Normalized as in flutter_scene_skinned_body.glsl so both passes deform
    // to the same positions.
    vec4 w = NormalizedSkinWeights(weights);
#ifdef FLUTTER_SCENE_JOINT_PALETTE
    uvec4 joint_rows = JointRowIndices(joints);
    mat4 cur_skin =
        FLUTTER_SCENE_PALETTE_SKIN_MATRIX(joint_palette, joint_rows, w);
    mat4 prev_skin = FLUTTER_SCENE_PALETTE_SKIN_MATRIX(previous_joint_palette,
                                                       joint_rows, w);
#else
    float cur_size = model_info.current_joint_texture_size;
    float prev_size = model_info.previous_joint_texture_size;
    mat4 cur_skin =
        JointFromTexture(current_joints_texture, cur_size, joints.x) * w.x +
        JointFromTexture(current_joints_texture, cur_size, joints.y) * w.y +
        JointFromTexture(current_joints_texture, cur_size, joints.z) * w.z +
        JointFromTexture(current_joints_texture, cur_size, joints.w) * w.w;
    mat4 prev_skin =
        JointFromTexture(previous_joints_texture, prev_size, joints.x) * w.x +
        JointFromTexture(previous_joints_texture, prev_size, joints.y) * w.y +
        JointFromTexture(previous_joints_texture, prev_size, joints.z) * w.z +
        JointFromTexture(previous_joints_texture, prev_size, joints.w) * w.w;
#endif

    cur_deformed = cur_skin * pos;
    prev_deformed = prev_skin * pos;
  }

  vec4 cur_world = model_info.current_model_transform * cur_deformed;
  vec4 prev_world = model_info.previous_model_transform * prev_deformed;

  v_current_clip = frame_info.current_view_projection * cur_world;
  v_previous_clip = frame_info.previous_view_projection * prev_world;
  v_static_clip = frame_info.previous_view_projection * cur_world;

  // Rasterize exactly where the depth prepass did (see the unskinned stage).
  vec3 draw_position = ApplyDepthBias(
      cur_world.xyz, frame_info.current_view_projection,
      frame_info.camera_position.xyz, model_info.depth_bias);
  vec4 clip_position =
      frame_info.current_view_projection * vec4(draw_position, 1.0);
  gl_Position = ApplyDepthOffset(
      clip_position, vec4(model_info.depth_offset.xy, 0.0, 0.0), vec3(0.0),
      frame_info.current_view_projection, draw_position,
      frame_info.camera_position.xyz);
}
