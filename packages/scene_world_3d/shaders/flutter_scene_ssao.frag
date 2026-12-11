// Screen-space ambient occlusion, evaluated from the camera linear-depth
// prepass.
//
// Reconstructs each pixel's view-space position and face normal from depth,
// then averages normalized angular obscurance over a world-space sampling
// radius. The output is an occlusion factor in the red channel (1 is
// unoccluded, 0 is fully occluded), the sun's contact shadow in the green, and
// its screen-space shadow in the blue. A bilateral blur pass cleans up the
// per-pixel noise afterwards and merges the two shadows.
//
// The depth hierarchy and sampling follow McGuire et al., "Scalable Ambient
// Obscurance" (2012),
// https://research.nvidia.com/publication/scalable-ambient-obscurance.

uniform sampler2D linear_depth;

// Downsampled copies of the depth for the SAO mip chain (half, quarter, and
// eighth resolution). When the chain is disabled these are all bound to
// linear_depth and params2.y is 1, so the sample loop only ever reads level 0.
uniform sampler2D depth_mip1;
uniform sampler2D depth_mip2;
uniform sampler2D depth_mip3;
// The directional shadow atlas, read only for the sun's screen-space shadow.
uniform highp sampler2D shadow_map;

uniform SsaoInfo {
  // x, y: occlusion target size in pixels. z, w: its reciprocal.
  vec4 viewport;
  // xy: the projection scale (see view_projection.glsl). z: near plane. w: far
  // plane.
  vec4 proj;
  // x: radius (world units). y: bias (world units). z: obscurance intensity.
  // w: projection scale (pixels per world unit at depth 1, or at any depth for
  // an orthographic camera).
  vec4 params;
  // x: sample count. y: mip level count. z: minimum horizon sine term.
  // w: final visibility power.
  vec4 params2;
  // x: immediate-neighbour detail intensity. yzw: unused.
  vec4 params3;
  // xyz: view-space direction toward the sun. w: the contact-shadow march
  // distance in world units, 0 when contact shadows are off.
  vec4 contact;
  // xy: the NDC position of the view axis. z: 1 for an orthographic camera.
  // w: the frame's index into the temporal noise sequence, 0 without TAA.
  vec4 proj_offset;
  // Maps depth texture UV to the screen UV each texel was sampled at (xy
  // scale, zw offset). Identity unless the base level subsamples a
  // full-resolution prepass.
  vec4 depth_uv;
  // The sun's screen-space shadow. xyz: the world-space direction toward the
  // sun. w: its cascade count, 0 when the shadow is off.
  highp vec4 shadow_dir;
  // x: depth bias. y: normal bias. z: softness. w: fade range.
  highp vec4 shadow_params;
  // x: one texel of a cascade tile. yz: a tile's atlas UV extent. w: the
  // number of tiles in an atlas row.
  highp vec4 shadow_atlas;
  // The world size of each cascade's box.
  highp vec4 shadow_boxes;
  // x: the view depth where shadows end. y: the light's shadow strength.
  // z: its cascade overlap. w: unused.
  highp vec4 shadow_limit;
  // The camera basis and position.
  highp mat4 view_to_world;
  // World space to each cascade's clip space.
  highp mat4 shadow_matrices[4];
}
ssao;

in vec2 v_uv;
out vec4 frag_color;

// Static loop bound so the sample loop is constant-bounded for the GLES
// 1.00 shader output (a uniform-bounded loop is rejected by conformant ES
// drivers); the dynamic sample count breaks out early.
#define MAX_SSAO_SAMPLES 32

const float kPi = 3.14159265359;
const float kNumericEpsilon = 0.0001;

#include <interleaved_gradient_noise.glsl>

#define AO_INFO ssao
#include <ssao_geometry.glsl>
#include <contact_shadow.glsl>

#define SHADOW_TEXEL_SIZE ssao.shadow_atlas.x
#include <directional_shadow.glsl>

// Samples one cascade's tile, 1 lit. Matches the lit shaders' bilinearPcf
// filter (SampleCascade): five taps settle a fully lit or fully shadowed
// receiver, and four bilinear ones shape the penumbra. Unrotated, so the
// result holds still on a surface as the camera moves.
float SampleSunCascade(int cascade, int count, highp vec3 proj, highp float box,
                       highp vec2 slope) {
  highp vec2 uv = proj.xy * 0.5 + 0.5;
  // A cascade's depth range is 7 times its box (see SampleCascade).
  highp float receiver_depth = proj.z - ssao.shadow_params.x / (7.0 * box);
  highp vec2 extent = ssao.shadow_atlas.yz;
  highp float columns = ssao.shadow_atlas.w;
  highp float tile = float(cascade);
  highp vec2 origin =
      vec2(mod(tile, columns), floor((tile + 0.5) / columns)) * extent;
  highp float radius = max(ssao.shadow_params.z / box, SHADOW_TEXEL_SIZE);

  float probe = ShadowTap(vec2(0.0), 1.0, 0.0, radius, uv, origin, extent,
                          receiver_depth, slope) +
                ShadowTap(vec2(-1.0, -1.0), 1.0, 0.0, radius, uv, origin,
                          extent, receiver_depth, slope) +
                ShadowTap(vec2(1.0, -1.0), 1.0, 0.0, radius, uv, origin,
                          extent, receiver_depth, slope) +
                ShadowTap(vec2(-1.0, 1.0), 1.0, 0.0, radius, uv, origin,
                          extent, receiver_depth, slope) +
                ShadowTap(vec2(1.0, 1.0), 1.0, 0.0, radius, uv, origin, extent,
                          receiver_depth, slope);
  float shadow = probe * 0.2;
  if (probe > 0.5 && probe < 4.5) {
    shadow = 0.25 * (ShadowTapBilinear(vec2(-0.7071, -0.7071), radius, uv,
                                       origin, extent, receiver_depth, slope) +
                     ShadowTapBilinear(vec2(0.7071, -0.7071), radius, uv,
                                       origin, extent, receiver_depth, slope) +
                     ShadowTapBilinear(vec2(-0.7071, 0.7071), radius, uv,
                                       origin, extent, receiver_depth, slope) +
                     ShadowTapBilinear(vec2(0.7071, 0.7071), radius, uv,
                                       origin, extent, receiver_depth, slope));
  }
  // Only the last cascade has a real outer edge, so only it fades to lit.
  if (cascade == count - 1 && ssao.shadow_params.w > 0.0) {
    highp float fade = ssao.shadow_params.w / box;
    vec2 edge = smoothstep(vec2(0.0), vec2(fade), uv) *
                smoothstep(vec2(0.0), vec2(fade), vec2(1.0) - uv);
    shadow = mix(1.0, shadow, edge.x * edge.y);
  }
  return shadow;
}

// The sun's cascaded shadow at a view-space position, 1 lit. Selects and
// blends cascades as the lit shaders do (SampleShadow).
float SampleSunShadow(highp vec3 view_position, vec3 view_normal) {
  vec3 normal = normalize(mat3(ssao.view_to_world) * view_normal);
  vec3 to_sun = ssao.shadow_dir.xyz;
  // A surface facing away from the sun is in shadow, like the shadow it casts
  // behind itself, so filtering across its silhouette brings in no light.
  float shadow = 0.0;
  if (dot(normal, to_sun) > 0.0) {
    highp vec3 position = OffsetShadowReceiver(
        (ssao.view_to_world * vec4(view_position, 1.0)).xyz, normal, to_sun,
        ssao.shadow_params.y);
    int count = int(ssao.shadow_dir.w + 0.5);
    float band = ssao.shadow_limit.z * 0.5;
    float weight = 0.0;
    for (int i = 0; i < 4; i++) {
      if (i < count && weight < 1.0) {
        // Literal indices, since some GLES drivers misread a dynamically
        // indexed uniform array.
        highp mat4 to_cascade;
        highp float box;
        if (i == 0) {
          to_cascade = ssao.shadow_matrices[0];
          box = ssao.shadow_boxes.x;
        } else if (i == 1) {
          to_cascade = ssao.shadow_matrices[1];
          box = ssao.shadow_boxes.y;
        } else if (i == 2) {
          to_cascade = ssao.shadow_matrices[2];
          box = ssao.shadow_boxes.z;
        } else {
          to_cascade = ssao.shadow_matrices[3];
          box = ssao.shadow_boxes.w;
        }
        highp vec4 clip = to_cascade * vec4(position, 1.0);
        highp vec3 proj = clip.xyz / clip.w;
        highp vec2 uv = proj.xy * 0.5 + 0.5;
        highp float margin =
            max(ssao.shadow_params.z / box, SHADOW_TEXEL_SIZE);
        if (!(uv.x < margin || uv.x > 1.0 - margin || uv.y < margin ||
              uv.y > 1.0 - margin || proj.z < 0.0 || proj.z > 1.0)) {
          float take = min(CascadeBlendWeight(uv, margin, band), 1.0 - weight);
          if (take > 0.0) {
            shadow += take * SampleSunCascade(
                                 i, count, proj, box,
                                 ReceiverPlaneDepthSlope(to_cascade, normal));
            weight += take;
          }
        }
      }
    }
    // Weight no cascade covered reads as lit.
    shadow += 1.0 - weight;
  }
  highp float limit = ssao.shadow_limit.x;
  float fade = 0.0;
  if (limit > 0.0) {
    highp float width = max(ssao.shadow_params.w, limit * 0.1);
    fade = smoothstep(limit - width, limit, view_position.z);
  }
  return mix(1.0, shadow, (1.0 - fade) * clamp(ssao.shadow_limit.y, 0.0, 1.0));
}

float SampleObscurance(vec3 normal, vec3 delta, float falloff_scale,
                       float horizon) {
  float distance2 = dot(delta, delta);
  float normal_dot_delta =
      dot(normal, delta) * inversesqrt(max(distance2, kNumericEpsilon));
  float falloff = max(0.0, 1.0 + distance2 * falloff_scale);
  return max(0.0, normal_dot_delta - horizon) * falloff;
}

void main() {
  float radius = ssao.params.x;
  float bias = ssao.params.y;
  float intensity = ssao.params.z;
  float proj_scale = ssao.params.w;
  int sample_count = int(ssao.params2.x);
  int mip_levels = int(ssao.params2.y);
  float horizon_angle = ssao.params2.z;
  float power = ssao.params2.w;
  float detail = ssao.params3.x;
  float far = ssao.proj.w;

  vec3 origin = ViewPositionAt(v_uv, 0);

  // Background texels (no geometry) are unoccluded.
  if (origin.z >= far) {
    frag_color = vec4(1.0, 1.0, 1.0, 1.0);
    return;
  }

  vec3 normal = ReconstructNormal(v_uv, origin);

  // Screen-space disk radius: the world radius projected to this depth.
  // Keep the full radius at viewport boundaries. Depth sampling clamps there,
  // so the same normalized kernel remains stable without a separate output
  // fade or a boundary-dependent change in contact strength.
  float screen_radius = 0.85 * proj_scale * radius /
                        ViewProjectionDepthFactor(origin.z, ssao.proj_offset.xyz);

  // A non-repeating pixel hash avoids the screen-aligned 4x4 phase pattern
  // that survives filtering as horizontal and vertical bands. Under TAA it
  // also shifts per frame.
  vec2 temporal = TemporalNoiseOffset(ssao.proj_offset.w);
  float noise = fract(InterleavedGradientNoise(gl_FragCoord.xy) + temporal.x);
  float rotation = noise * 2.0 * kPi;

  float sun_visibility = 1.0;
  if (ssao.shadow_dir.w > 0.5) {
    sun_visibility = SampleSunShadow(origin, normal);
  }
  float contact_visibility = 1.0;
  if (ssao.contact.w > 0.0) {
    contact_visibility = MarchContactShadow(
        origin,
        fract(InterleavedGradientNoise(gl_FragCoord.xy + vec2(47.0, 17.0)) +
              temporal.y));
  }
  float spiral_turns = sample_count <= 8 ? 3.0
      : (sample_count <= 12 ? 5.0 : (sample_count <= 20 ? 7.0 : 14.0));

  float radius2 = radius * radius;
  float falloff_scale = -1.0 / max(radius2, kNumericEpsilon);
  float horizon = horizon_angle + max(bias, 0.0) / max(radius, kNumericEpsilon);
  float sum = 0.0;
  float weight_sum = 0.0;
  for (int i = 0; i < MAX_SSAO_SAMPLES; i++) {
    if (i >= sample_count) {
      break;
    }
    // The linear radial progression and prime-ish turn counts follow the SAO
    // reference kernel. Unlike sqrt spacing, this retains enough close taps to
    // resolve contact occlusion without amplifying distant depth variation.
    float sample_radius = (float(i) + 0.5) / float(sample_count);
    float theta = sample_radius * spiral_turns * 2.0 * kPi + rotation;
    float pixel_radius = sample_radius * screen_radius;
    // Fade subpixel support continuously instead of dropping taps as the
    // projected kernel shrinks. The one-pixel floor keeps depth taps distinct
    // enough for nearest sampling while the support removes their influence.
    float sample_support = smoothstep(0.0, 1.0, pixel_radius);
    pixel_radius = max(1.0, pixel_radius);
    vec2 offset = vec2(cos(theta), sin(theta)) * pixel_radius;
    vec2 sample_uv = v_uv + offset * ssao.viewport.zw;

    // Read the depth from a coarser level as the sample gets further away, so
    // far taps read pre-reduced depth (cache-friendly) and, with a full-
    // resolution level 0, near geometry is not contaminated by the surface
    // behind it where the projection compresses depth. Level 0 when the chain
    // is disabled (mip_levels <= 1).
    int level = 0;
    if (mip_levels > 1) {
      level = clamp(
          int(floor(log2(max(1.0, pixel_radius)))) - 3, 0, mip_levels - 1);
    }
    vec3 q = ViewPositionAt(sample_uv, level);
    vec3 v = q - origin;
    float reduce = clamp(
        max(0.0, -v.z) * (-1.0 / max(radius, kNumericEpsilon)) + 2.0,
        0.0, 1.0);
    float weight = 0.6 * reduce + 0.4;
    sum += SampleObscurance(normal, v, falloff_scale, horizon) * weight *
        sample_support;
    weight_sum += weight;
  }

  // Immediate neighbours recover tight contact detail before the wide kernel
  // is filtered. Rotating by the pixel hash removes screen-axis alignment
  // so curvature under perspective projection does not produce coherent
  // horizontal or vertical stripes on planar surfaces.
  float detail_sum = 0.0;
  if (detail > 0.0) {
    vec2 rot_x = vec2(cos(rotation), sin(rotation));
    vec2 rot_y = vec2(-rot_x.y, rot_x.x);
    vec3 q0 = ViewPositionAt(v_uv + rot_x * ssao.viewport.zw, 0);
    vec3 q1 = ViewPositionAt(v_uv - rot_x * ssao.viewport.zw, 0);
    vec3 q2 = ViewPositionAt(v_uv + rot_y * ssao.viewport.zw, 0);
    vec3 q3 = ViewPositionAt(v_uv - rot_y * ssao.viewport.zw, 0);
    detail_sum += SampleObscurance(
        normal, q0 - origin, falloff_scale * 4.0, horizon);
    detail_sum += SampleObscurance(
        normal, q1 - origin, falloff_scale * 4.0, horizon);
    detail_sum += SampleObscurance(
        normal, q2 - origin, falloff_scale * 4.0, horizon);
    detail_sum += SampleObscurance(
        normal, q3 - origin, falloff_scale * 4.0, horizon);
  }

  float wide_obscurance = weight_sum > 0.0 ? sum / weight_sum : 0.0;
  // Both terms are means. `detail` is therefore the additive strength of the
  // four-neighbour mean before `intensity` scales their combined obscurance.
  float obscurance = wide_obscurance + detail * detail_sum * 0.25;
  // The estimator's raw mean reads weak, so it is normalized to the tuned
  // strength here and intensity 1.0 is the calibrated default (matching the
  // ground-truth shader's convention).
  obscurance = min(intensity * 2.0 * obscurance, 0.98);
  float ao = pow(clamp(1.0 - obscurance, 0.0, 1.0), power);

  frag_color = vec4(ao, contact_visibility, sun_visibility, 1.0);
}
