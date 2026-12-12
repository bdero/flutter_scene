#include <depth_bias.glsl>
#include <strand_corner.glsl>

uniform VelocityFrameInfo {
  highp mat4 current_view_projection;
  highp mat4 previous_view_projection;
  highp vec4 current_previous_jitter;
  highp vec4 camera_position;
} frame_info;

uniform StrandVelocityModelInfo {
  highp mat4 current_model;
  highp mat4 previous_model;
  highp vec4 depth_offset;
  highp vec4 draw_info; // depth bias and joint texture width
  highp vec4 previous_eye;
} model_info;

#ifdef STRAND_SKINNED
#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY 55
#include <flutter_scene_joint_palette.glsl>
#ifdef FLUTTER_SCENE_JOINT_PALETTE
uniform JointPalette {
  vec4 rows[3 * FLUTTER_SCENE_JOINT_PALETTE_CAPACITY];
} joint_palette;
uniform PreviousJointPalette {
  vec4 rows[3 * FLUTTER_SCENE_JOINT_PALETTE_CAPACITY];
} previous_joint_palette;
#else
uniform sampler2D current_joints_texture;
uniform sampler2D previous_joints_texture;
#endif
in vec4 joints;
in vec4 weights;
#endif

in vec3 position;
in vec2 texture_coords;
in vec2 texture_coords_1;
in vec4 tangent;

out vec4 v_current_clip;
out vec4 v_previous_clip;
out vec4 v_static_clip;

vec3 RibbonPoint(mat4 model, mat4 projection, vec3 eye) {
  float coverage;
  return StrandCorner((model * vec4(position, 1.0)).xyz,
                      mat3(model) * tangent.xyz, eye,
                      texture_coords, texture_coords_1, projection,
                      mat3(model), vec3(0.0), coverage);
}

void main() {
  mat4 current = model_info.current_model;
  mat4 previous = model_info.previous_model;
#ifdef STRAND_SKINNED
  vec4 w = NormalizedSkinWeights(weights);
#ifdef FLUTTER_SCENE_JOINT_PALETTE
  uvec4 rows = JointRowIndices(joints);
  current *= FLUTTER_SCENE_PALETTE_SKIN_MATRIX(joint_palette, rows, w);
  previous *= FLUTTER_SCENE_PALETTE_SKIN_MATRIX(previous_joint_palette, rows, w);
#else
  float size = model_info.draw_info.y;
  current *= JointFromTexture(current_joints_texture, size, joints.x) * w.x +
             JointFromTexture(current_joints_texture, size, joints.y) * w.y +
             JointFromTexture(current_joints_texture, size, joints.z) * w.z +
             JointFromTexture(current_joints_texture, size, joints.w) * w.w;
  previous *= JointFromTexture(previous_joints_texture, size, joints.x) * w.x +
              JointFromTexture(previous_joints_texture, size, joints.y) * w.y +
              JointFromTexture(previous_joints_texture, size, joints.z) * w.z +
              JointFromTexture(previous_joints_texture, size, joints.w) * w.w;
#endif
#endif
  mat4 current_projection = frame_info.current_view_projection;
  mat4 previous_projection = frame_info.previous_view_projection;
  vec3 eye = frame_info.camera_position.xyz;
  vec3 point = RibbonPoint(current, current_projection, eye);
  vec3 last_point = RibbonPoint(previous, previous_projection, model_info.previous_eye.xyz);
  v_current_clip = current_projection * vec4(point, 1.0);
  v_previous_clip = previous_projection * vec4(last_point, 1.0);
  v_static_clip = previous_projection * vec4(point, 1.0);
  vec3 biased = ApplyDepthBias(point, current_projection, eye, model_info.draw_info.x);
  gl_Position = ApplyDepthOffset(
      current_projection * vec4(biased, 1.0), model_info.depth_offset,
      model_info.current_model[3].xyz, current_projection, biased, eye);
}
