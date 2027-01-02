// Vertex shader for skinned moving objects rendering deformation velocity.
//
// Reads the current and previous frame's joint matrices to compute current
// and previous deformed clip positions.

uniform VelocityFrameInfo {
  mat4 current_view_projection;
  mat4 previous_view_projection;
  vec4 current_previous_jitter; // xy: current jitter NDC, zw: previous jitter NDC
  vec4 camera_position;         // xyz: world-space eye
  // xyz: normalized world-space forward. w: 1 to draw only where linear_depth
  // holds this surface.
  vec4 camera_forward;
} frame_info;

uniform VelocitySkinnedModelInfo {
  float current_joint_texture_size;
  float previous_joint_texture_size;
  float enable_skinning;
  float padding;
} model_info;

#include <velocity_morph.glsl>

// Two palettes share this stage's uniform budget, so each holds fewer joints
// than the color pass's, and fewer still beside morph targets.
#ifdef FLUTTER_SCENE_MORPH_TARGETS
#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY 52
#else
#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY 56
#endif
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
out float v_view_depth;

void main() {
  vec4 cur_world = vec4(MorphedPosition(position), 1.0);
  vec4 prev_world = vec4(PreviousMorphedPosition(position), 1.0);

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

    // The joints already place the vertices in the world.
    cur_world = cur_skin * cur_world;
    prev_world = prev_skin * prev_world;
  }

  v_current_clip = frame_info.current_view_projection * cur_world;
  v_previous_clip = frame_info.previous_view_projection * prev_world;
  v_static_clip = frame_info.previous_view_projection * cur_world;

  v_view_depth = dot(cur_world.xyz - frame_info.camera_position.xyz,
                     frame_info.camera_forward.xyz);
  gl_Position = v_current_clip;
}
