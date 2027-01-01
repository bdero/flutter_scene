// Point cloud vertex stage.
//
// Each instance is one point, read from an instance-rate buffer holding its
// local position and a packed 24-bit color. The unit quad expands around the
// projected center by a size in pixels, or by a world size the projection
// shrinks with distance. Every vertex of a point carries the center's depth,
// so a sprite is flat to the camera.

uniform FrameInfo {
  mat4 camera_transform; // view-projection
  mat4 model_transform;  // node world transform
  vec4 camera_position;  // xyz world camera, w 1 when point colors are linear
  vec4 camera_up;        // xyz world up axis of the camera, w has colors (1)
  // x size, y unit (0 pixels, 1 world), z and w the pixel size clamp of the
  // world unit.
  vec4 size;
  vec4 viewport;         // xy logical pixels, z the node's scale, w unused
  vec4 tint;             // linear RGBA multiplier
  // xy: the material's depth-layer offset (see ApplyDepthOffset).
  vec4 depth_offset;
  vec4 pick;             // x the id of this draw's first point
}
frame_info;

#include <depth_bias.glsl>

// Slot 0, the unit quad, corners in [-1, 1].
in vec2 corner;
// Slot 1 (instance rate), the point's local position and its color packed as
// r * 65536 + g * 256 + b, each channel 0 to 255.
in vec3 point_position;
in float point_color;
// Slot 2 (instance rate), the point's index within its draw.
in float point_index;

// Position within the sprite in [-1, 1], the point's linear color, the
// vector from its center to the camera, and its id within the pick pass.
// points_sprite.glsl declares the same four in the same order.
out vec2 v_corner;
out vec4 v_color;
out vec3 v_viewvector;
flat out float v_pick_id;

vec3 SRGBToLinear(vec3 color) {
  return mix(color / 12.92,
             pow((color + 0.055) / 1.055, vec3(2.4)),
             step(0.04045, color));
}

void main() {
  vec3 world = (frame_info.model_transform * vec4(point_position, 1.0)).xyz;
  vec4 clip = frame_info.camera_transform * vec4(world, 1.0);

  // Half the sprite's size in logical pixels.
  float half_pixels = 0.5 * frame_info.size.x;
  if (frame_info.size.y > 0.5) {
    // Project a world offset along the camera's up axis, which holds under
    // perspective and orthographic transforms alike.
    float half_world = 0.5 * frame_info.size.x * frame_info.viewport.z;
    vec4 clip_up = frame_info.camera_transform *
                   vec4(world + frame_info.camera_up.xyz * half_world, 1.0);
    float ndc = abs(clip_up.y / max(clip_up.w, 1e-6) -
                    clip.y / max(clip.w, 1e-6));
    half_pixels = clamp(0.5 * ndc * frame_info.viewport.y,
                        0.5 * frame_info.size.z, 0.5 * frame_info.size.w);
  }

  vec2 offset = corner * half_pixels * 2.0 / frame_info.viewport.xy;
  // A point behind the eye collapses, since its quad would wrap the screen.
  float visible = clip.w > 0.0 ? 1.0 : 0.0;
  gl_Position = ApplyDepthOffset(
      vec4(clip.xy + offset * clip.w * visible, clip.zw),
      vec4(frame_info.depth_offset.xy, 0.0, 0.0), vec3(0.0),
      frame_info.camera_transform, world, frame_info.camera_position.xyz);
  if (visible < 0.5) {
    gl_Position = vec4(0.0, 0.0, 2.0, 1.0);
  }

  v_corner = corner;
  v_viewvector = frame_info.camera_position.xyz - world;
  v_pick_id = frame_info.pick.x + point_index;

  vec3 color = vec3(1.0);
  if (frame_info.camera_up.w > 0.5) {
    float packed = floor(point_color + 0.5);
    float r = floor(packed / 65536.0);
    packed -= r * 65536.0;
    float g = floor(packed / 256.0);
    float b = packed - g * 256.0;
    color = vec3(r, g, b) / 255.0;
    if (frame_info.camera_position.w < 0.5) {
      color = SRGBToLinear(color);
    }
  }
  v_color = vec4(color, 1.0) * frame_info.tint;
}
