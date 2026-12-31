// Adds the god rays' in-scattered light to the linear-HDR scene color.
//
// The marched light arrives at a fraction of the view's size. Each pixel
// blends the four marched texels around it, weighted toward those marched to
// its own depth, so a shaft keeps the edges of the geometry in front of it.
//
// Beams are added here at full size with no march. A beam is a thin line of
// light, and what the air scatters from it has a closed form along the view
// ray: a Gaussian core, whose integral is an error function, and a glow that
// falls off as one over the distance from the line, whose integral is an
// inverse hyperbolic sine.

uniform sampler2D input_color;
uniform sampler2D input_depth;
// rgb the in-scattered light, a the linear depth it was marched to.
uniform sampler2D input_scatter;
// The beams' straight stretches, three texels a row: the start with the core
// radius, the end with the glow radius, and the power with the glow strength.
uniform highp sampler2D beam_segments;

// resolution: (w, h, 1/w, 1/h). frame: (time, -, -, -). Bound by applyShader.
uniform PostFrameInfo {
  vec4 resolution;
  vec4 frame;
}
post_frame;

// As in flutter_scene_god_rays.frag.
uniform PostCameraInfo {
  vec4 projection;
  vec4 camera_right;
  vec4 camera_up;
  vec4 camera_forward;
  vec4 camera_position;
}
cam;

// scatter_size: (w, h, 1/w, 1/h) of input_scatter.
// beams: (stretch count, the air's density, its anisotropy g, intensity).
uniform GodRaysCompositeInfo {
  vec4 scatter_size;
  vec4 beams;
}
info;

in vec2 v_uv;
out vec4 frag_color;

const float kPi = 3.14159265359;
const int kMaxBeamSegments = 64;
// What a half float holds, which is what the marched depth was stored in.
const float kMaxStoredDepth = 60000.0;

#include <scattering.glsl>
#include <view_projection.glsl>

// One marched texel's light times its weight in rgb, and the weight in a.
// [bilinear] is its share by position and [depth] this pixel's depth.
vec4 WeightedTap(vec2 texel, float bilinear, float depth) {
  vec2 uv = clamp((texel + 0.5) * info.scatter_size.zw, vec2(0.0), vec2(1.0));
  vec4 tap = textureLod(input_scatter, uv, 0.0);
  float mismatch = abs(tap.a - depth) / max(depth, 1e-3);
  float weight = (bilinear + 1e-3) / (0.02 + mismatch);
  return vec4(tap.rgb * weight, weight);
}

// The integral from 0 to [x] of the glow's falloff along a line passing a
// beam, where h * h = d2 + x * x is the squared distance from the beam.
//
// Light scattered once more around a beam falls off as 1/h, which never
// ends. The glow keeps 1/h less its tangent line at the glow radius [r],
// 1/h - (2/r - h/(r*r)). That is 1/h near the beam, never negative, and it
// reaches zero in both value and slope at the radius, so the glow has no
// visible edge. What it leaves out is smooth and faint.
highp float GlowIntegral(highp float x, highp float d2, highp float r) {
  highp float inv_r2 = 1.0 / (r * r);
  return Asinh(x * inversesqrt(d2)) * (1.0 + 0.5 * d2 * inv_r2) -
         2.0 * x / r + 0.5 * x * sqrt(d2 + x * x) * inv_r2;
}

// The light the beam stretch in [row] scatters toward the eye along the view
// ray from [origin] toward [dir], as far as [reach]. [pixel] is the world
// size of a pixel a unit away, or anywhere under an orthographic camera.
vec3 BeamInScatter(int row, highp vec3 origin, highp vec3 dir,
                   highp float reach, highp float pixel, bool ortho) {
  vec3 result = vec3(0.0);
  highp vec4 start = texelFetch(beam_segments, ivec2(0, row), 0);
  highp vec4 end = texelFetch(beam_segments, ivec2(1, row), 0);
  vec4 power = texelFetch(beam_segments, ivec2(2, row), 0);
  highp vec3 along = end.xyz - start.xyz;
  highp float len = length(along);
  if (len > 1e-5) {
    highp vec3 u = along / len;
    highp vec3 w0 = origin - start.xyz;
    highp float b = dot(dir, u);
    // Looking straight down a beam would divide by zero. The floor leaves it
    // a soft dot.
    highp float sin2 = max(1.0 - b * b, 1e-3);
    highp float sin_a = sqrt(sin2);
    highp float d0 = dot(dir, w0);
    highp float e = dot(u, w0);
    // Where the two lines pass closest, along the view ray and the beam.
    highp float tc = (b * e - d0) / sin2;
    highp float sc = (e - b * d0) / sin2;
    highp float dist = length(w0 + dir * tc - u * sc);
    // No thinner than half a pixel where the view ray passes, at the same
    // total brightness, so a distant beam does not shimmer.
    highp float radius =
        max(start.w, 0.5 * pixel * (ortho ? 1.0 : max(tc, 0.0)));
    highp float glow_radius = end.w;
    if (dist < max(4.0 * radius, glow_radius)) {
      // The view ray's two ends, as distances across the beam.
      highp float x0 = -tc * sin_a;
      highp float x1 = (reach - tc) * sin_a;
      // The angle the stretch takes up from the closest point, which is all
      // of pi along its middle and falls to nothing past either end.
      highp float closest = max(dist, radius);
      highp float theta =
          clamp(atan((len - sc) / closest) + atan(sc / closest), 0.0, kPi);

      // The core, light scattered once.
      highp float inv = 1.0 / (1.41421356 * radius);
      highp float core = exp(-dist * dist * inv * inv) /
                         (2.50662827 * radius) * 0.5 *
                         (Erf(x1 * inv) - Erf(x0 * inv));
      float density = info.beams.y;
      highp float light =
          density * Phase(dot(u, -dir), info.beams.z) * core * theta / kPi;

      // The glow, light scattered a second time on its way out.
      highp float d2 = dist * dist + radius * radius;
      if (power.a > 0.0 && glow_radius * glow_radius > d2) {
        highp float xm = sqrt(glow_radius * glow_radius - d2);
        highp float halo =
            GlowIntegral(clamp(x1, -xm, xm), d2, glow_radius) -
            GlowIntegral(clamp(x0, -xm, xm), d2, glow_radius);
        light += power.a * density * density * max(halo, 0.0) * theta /
                 (16.0 * kPi * kPi);
      }
      result = power.rgb * (light / sin_a);
    }
  }
  return result;
}

void main() {
  vec4 scene = texture(input_color, v_uv);
  highp float linear_depth = texture(input_depth, v_uv).r;
  float depth = min(linear_depth, kMaxStoredDepth);

  vec2 position = v_uv * info.scatter_size.xy - 0.5;
  vec2 base = floor(position);
  vec2 f = position - base;
  vec4 sum = WeightedTap(base, (1.0 - f.x) * (1.0 - f.y), depth) +
             WeightedTap(base + vec2(1.0, 0.0), f.x * (1.0 - f.y), depth) +
             WeightedTap(base + vec2(0.0, 1.0), (1.0 - f.x) * f.y, depth) +
             WeightedTap(base + vec2(1.0, 1.0), f.x * f.y, depth);
  vec3 light = sum.rgb / max(sum.a, 1e-6);

  int count = int(info.beams.x + 0.5);
  if (count > 0) {
    // The view ray, as flutter_scene_god_rays.frag builds it.
    bool ortho = cam.camera_forward.w > 0.5;
    highp vec3 view_pos = ViewPositionFromUv(
        v_uv, linear_depth, cam.projection.xy,
        vec3(cam.camera_right.w, cam.camera_up.w, cam.camera_forward.w));
    highp vec3 world_end = cam.camera_position.xyz +
                           cam.camera_right.xyz * view_pos.x +
                           cam.camera_up.xyz * view_pos.y +
                           cam.camera_forward.xyz * view_pos.z;
    highp vec3 origin = ortho
        ? world_end + cam.camera_forward.xyz * (cam.projection.z - view_pos.z)
        : cam.camera_position.xyz;
    highp vec3 to_end = world_end - origin;
    highp float reach = length(to_end);
    highp vec3 dir = to_end / max(reach, 1e-4);
    highp float pixel = 2.0 * cam.projection.y * post_frame.resolution.w;
    vec3 beams = vec3(0.0);
    for (int i = 0; i < kMaxBeamSegments; i++) {
      if (i >= count) break;
      beams += BeamInScatter(i, origin, dir, reach, pixel, ortho);
    }
    light += beams * info.beams.w;
  }

  // Additive single scattering. Coverage is unchanged.
  frag_color = vec4(scene.rgb + light, scene.a);
}
