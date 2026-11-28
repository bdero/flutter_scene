#ifndef FLUTTER_SCENE_MOTION_VECTORS_GLSL_
#define FLUTTER_SCENE_MOTION_VECTORS_GLSL_

// Shared screen-space motion vector helpers for post-processing, temporal
// accumulation, and custom render passes.
//
// Pair with RenderPassContext.cameraPrevInfo (bound as PostCameraPrevInfo)
// and RenderPassContext.velocityTexture (when RenderInput.velocity is
// requested).
//
// Expected PostCameraPrevInfo std140 block layout:
//   uniform PostCameraPrevInfo {
//     mat4 current_to_previous_view_projection;
//     vec4 projection_params; // xy: projection scale, z: far, w: near
//     vec4 jitter_params;     // xy: current jitter NDC, zw: previous jitter NDC
//     vec4 projection_offset; // xy: NDC view axis offset, z: 1 ortho, w: has velocity tex
//   } prev_info;

#include <view_projection.glsl>

// Computes screen-space UV motion (current_uv - previous_uv) from analytical
// camera reprojection and linear planar depth. Returns vec2(0.0) when the
// reprojected point falls behind the previous camera plane.
vec2 ComputeCameraMotionVector(
    vec2 uv,
    float linear_depth,
    mat4 current_to_prev_vp,
    vec4 projection_params,
    vec4 jitter_params,
    vec4 projection_offset,
    out float prev_expected_depth,
    out bool reprojection_valid) {
  vec2 screen_ndc = vec2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
  vec2 unjittered_ndc = screen_ndc - jitter_params.xy;
  vec2 unjittered_uv =
      vec2(unjittered_ndc.x * 0.5 + 0.5, 0.5 - unjittered_ndc.y * 0.5);

  bool is_surface =
      linear_depth >= projection_params.w && linear_depth < projection_params.z;
  vec4 prev_clip;
  if (is_surface) {
    vec3 view_pos = ViewPositionFromNdc(
        unjittered_ndc, linear_depth, projection_params.xy, projection_offset.xyz);
    prev_clip = current_to_prev_vp * vec4(view_pos, 1.0);
  } else if (projection_offset.z > 0.5) {
    vec3 far_pos = ViewPositionFromNdc(
        unjittered_ndc, projection_params.z, projection_params.xy,
        projection_offset.xyz);
    prev_clip = current_to_prev_vp * vec4(far_pos, 1.0);
  } else {
    vec3 view_dir = ViewPositionFromNdc(
        unjittered_ndc, 1.0, projection_params.xy, projection_offset.xyz);
    prev_clip = current_to_prev_vp * vec4(view_dir, 0.0);
  }

  if (prev_clip.w <= 1e-6) {
    prev_expected_depth = projection_params.z;
    reprojection_valid = false;
    return vec2(0.0);
  }

  vec2 prev_ndc = prev_clip.xy / prev_clip.w;
  vec2 prev_uv = vec2(prev_ndc.x * 0.5 + 0.5, 0.5 - prev_ndc.y * 0.5);
  prev_expected_depth = projection_offset.z > 0.5
      ? prev_clip.z * (projection_params.z - projection_params.w) +
            projection_params.w
      : prev_clip.w;
  reprojection_valid = true;
  return unjittered_uv - prev_uv;
}

// Samples total screen-space UV motion (current_uv - previous_uv) at [uv],
// combining analytical camera reprojection with dynamic object velocity from
// [velocity_tex] when the object velocity mask (b > 0.5) is populated.
vec2 SampleMotionVector(
    vec2 uv,
    float linear_depth,
    sampler2D velocity_tex,
    mat4 current_to_prev_vp,
    vec4 projection_params,
    vec4 jitter_params,
    vec4 projection_offset) {
  float prev_depth_unused;
  bool valid;
  vec2 camera_motion = ComputeCameraMotionVector(
      uv,
      linear_depth,
      current_to_prev_vp,
      projection_params,
      jitter_params,
      projection_offset,
      prev_depth_unused,
      valid);
  if (!valid) {
    return vec2(0.0);
  }
  vec2 object_delta = vec2(0.0);
  if (projection_offset.w > 0.5) {
    vec4 obj_vel = textureLod(velocity_tex, uv, 0.0);
    if (obj_vel.b > 0.5) {
      object_delta = obj_vel.rg;
    }
  }
  return camera_motion + object_delta;
}

// Reprojects [uv] into the previous frame using a motion vector returned by
// SampleMotionVector.
vec2 ReprojectUv(vec2 uv, vec2 motion_uv) {
  return uv - motion_uv;
}

// Returns true when [prev_uv] lies inside the normalized [0, 1] image bounds.
bool IsValidReprojectionUv(vec2 prev_uv) {
  return prev_uv.x >= 0.0 && prev_uv.x <= 1.0 && prev_uv.y >= 0.0 &&
         prev_uv.y <= 1.0;
}

#endif  // FLUTTER_SCENE_MOTION_VECTORS_GLSL_
