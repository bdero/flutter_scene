// Eye-dome lighting. Darkens a pixel by how far it sits behind its
// neighbors, which gives depth cues to geometry with no normals to light,
// such as a point cloud.

precision highp float;

uniform sampler2D input_color;
// Planar view depth in world units, the far depth where nothing drew.
uniform highp sampler2D scene_depth;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

uniform PostDepthInfo {
  // x: the depth of the background. y: the near depth.
  vec4 depth_params;
}
depth_info;

uniform EyeDomeInfo {
  // x: strength. y: neighbor distance in pixels.
  vec4 params;
}
eye_dome;

in vec2 v_uv;

out vec4 frag_color;

// How far the pixel at log depth [center] sits behind the one [offset]
// pixels away. The background is behind everything, so it adds nothing.
float Obscurance(float center, vec2 offset) {
  vec2 uv = v_uv + offset * eye_dome.params.y * frame.texel_size;
  float neighbor = textureLod(scene_depth, uv, 0.0).r;
  return max(0.0, center - log2(max(neighbor, 1e-6)));
}

void main() {
  vec4 color = texture(input_color, v_uv);
  float depth = textureLod(scene_depth, v_uv, 0.0).r;
  float center = log2(max(depth, 1e-6));
  float response = Obscurance(center, vec2(1.0, 0.0)) +
                   Obscurance(center, vec2(-1.0, 0.0)) +
                   Obscurance(center, vec2(0.0, 1.0)) +
                   Obscurance(center, vec2(0.0, -1.0)) +
                   Obscurance(center, vec2(0.7071, 0.7071)) +
                   Obscurance(center, vec2(-0.7071, 0.7071)) +
                   Obscurance(center, vec2(0.7071, -0.7071)) +
                   Obscurance(center, vec2(-0.7071, -0.7071));
  float shade = exp(-response * 0.125 * 300.0 * eye_dome.params.x);
  // The background keeps its color.
  if (depth >= depth_info.depth_params.x * 0.999) {
    shade = 1.0;
  }
  frag_color = vec4(color.rgb * shade, color.a);
}
