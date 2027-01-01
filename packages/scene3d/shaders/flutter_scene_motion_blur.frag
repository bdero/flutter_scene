// Motion blur, which averages the linear HDR scene color along each pixel's
// motion on screen while the shutter is open. Camera motion is reconstructed
// from planar depth through the previous frame's view-projection, and the
// velocity buffer, when one is rendered, adds the motion of moving objects.

uniform sampler2D input_color;
uniform highp sampler2D input_depth;
uniform highp sampler2D input_velocity;

uniform PostCameraPrevInfo {
  mat4 current_to_previous_view_projection;
  vec4 projection_params;
  vec4 jitter_params;
  vec4 projection_offset;
}
prev_info;

// blur_params x: shutter fraction. y: longest blur, in image widths. z: tap
// count. screen_size xy: target size in pixels. zw: aspect correction (1,
// height over width).
uniform MotionBlurInfo {
  vec4 blur_params;
  vec4 screen_size;
}
info;

#include <motion_vectors.glsl>

in vec2 v_uv;

out vec4 frag_color;

const int kMaxSamples = 16;

// Interleaved gradient noise, offsetting each pixel's taps so the steps
// between them read as fine grain rather than banded copies.
float TapJitter(vec2 pixel) {
  return fract(52.9829189 * fract(dot(pixel, vec2(0.06711056, 0.00583715))));
}

// This pixel's blur across the exposure in UV, or zero when it does not move
// or the view cut.
vec2 BlurVector() {
  highp float depth = textureLod(input_depth, v_uv, 0.0).r;
  vec2 motion = SampleMotionVector(
      v_uv, depth, input_velocity,
      prev_info.current_to_previous_view_projection,
      prev_info.projection_params, prev_info.jitter_params,
      prev_info.projection_offset);
  vec2 blur = motion * info.blur_params.x;
  // Lengths are in image widths, so the clamp is aspect-free.
  float length_uv = length(blur * info.screen_size.zw);
  float longest = info.blur_params.y;
  if (length_uv * info.screen_size.x < 0.5 || length_uv > 4.0 * longest) {
    // Motion under a pixel, or a blur far past the longest, which is an edit
    // and not motion.
    blur = vec2(0.0);
  } else if (length_uv > longest) {
    blur *= longest / length_uv;
  }
  return blur;
}

void main() {
  vec2 blur = BlurVector();
  int count = blur == vec2(0.0) ? 1 : int(info.blur_params.z);
  float jitter = count == 1 ? 0.5 : TapJitter(gl_FragCoord.xy);
  vec4 sum = vec4(0.0);
  for (int i = 0; i < kMaxSamples; i++) {
    if (i >= count) {
      break;
    }
    float t = (float(i) + jitter) / float(count) - 0.5;
    sum += textureLod(input_color, v_uv + blur * t, 0.0);
  }
  frag_color = sum / float(count);
}
