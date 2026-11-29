// Screen-space reflection trace. Produces a reflection buffer that the
// separate composite pass (flutter_scene_ssr_composite.frag) upscales and
// blends over the full-resolution scene color.
//
// Reads each pixel's view-space position and smooth view-space normal from
// the camera depth prepass (depth in red, the interpolated normal packed
// into green/blue/alpha), reflects the view ray about that normal, and
// marches the reflected ray through the depth buffer looking for the surface
// it hits. On a hit it samples the already-lit scene color at the hit point,
// weighted by a Fresnel term and a confidence that fades at screen edges and
// with distance. A ray that leaves the screen or finds no hit contributes
// nothing.
//
// The output is the reflected color premultiplied by its blend strength
// (rgb = color * strength, a = strength), so the composite can bilinear-
// upscale it correctly (straight color would bleed from no-hit texels). This
// pass can run at a reduced resolution; the scene color it samples is
// full-resolution. It stays entirely in render-to-texture space, so like the
// occlusion pass it needs no Y flip.

uniform sampler2D input_color;
uniform sampler2D linear_depth;

uniform SsrInfo {
  // x, y: viewport size in pixels. z, w: its reciprocal.
  vec4 viewport;
  // xy: the projection scale (see view_projection.glsl). z: near plane. w: far
  // plane.
  vec4 proj;
  // x: max march distance (world units). y: thickness for hit acceptance
  // (world units). z: starting bias off the surface (world units). w: max
  // step count (a cost ceiling).
  vec4 march;
  // x: reflection intensity. y: debug view (0 = composite, 1 = reflected
  // UV, 2 = hit mask, 3 = normal, 4 = confidence, 5 = raw depth). z: glossy
  // blur strength (0 = sharp mirror). w: march stride (pixels per step).
  vec4 params;
  // x: distance fade start (0..1). y: max roughness cutoff (<= 0 uses 0.55).
  // z: 1 enables stochastic VNDF GGX importance sampling and ray jitter.
  // w: GGX lobe trim bias (0..0.95) clamping extreme grazing rays.
  vec4 fade;
  // xy: the NDC position of the view axis. z: 1 for an orthographic camera.
  // w: temporal frame index for spatiotemporal noise jitter.
  vec4 proj_offset;
  // x: 1 when replaceEnvironmentSpecular is active (output Fresnel-weighted
  // radiance premultiplied by hit coverage in rgb, raw hit coverage in a).
  vec4 extra;
}
ssr;

#include <interleaved_gradient_noise.glsl>
#include <view_projection.glsl>

in vec2 v_uv;
out vec4 frag_color;

// Constant loop bound so the march is statically bounded for the GLES 1.00
// shader output (a uniform-bounded loop is rejected by conformant ES
// drivers); the dynamic step count breaks out early. Matches the occlusion
// pass's constant-loop pattern.
#define MAX_SSR_STEPS 256

// Binary-search iterations used to refine a hit once the coarse march
// brackets the surface crossing. Constant-bounded for the same reason as the
// march loop.
#define MAX_SSR_REFINE_STEPS 5

const float kEpsilon = 0.0001;
// Screen-edge fade width, as a fraction of the viewport: reflections ramp
// out over this band as the hit approaches a screen border.
const float kEdgeFade = 0.08;

// Glossy reflection blur: a small Vogel disk of taps around the hit, with a
// radius that grows with the blur strength and the march distance (a rougher
// surface, or a more distant hit, spreads the reflected cone wider).
#define SSR_BLUR_TAPS 12
const float kGoldenAngle = 2.39996323;

// Reconstructs a view-space position from a depth-buffer UV. Camera space
// places the eye at the origin looking down +Z (the convention the depth
// prepass writes), so the stored planar depth is the view-space Z and the
// X/Y follow from the projection. Mirrors the occlusion pass.
vec3 ViewPositionAt(vec2 uv) {
  return ViewPositionFromUv(uv, texture(linear_depth, uv).r, ssr.proj.xy,
                            ssr.proj_offset.xyz);
}

// Projects a view-space position back to a depth-buffer UV (the inverse of
// ViewPositionAt). Valid for positions past the near plane.
vec2 UvFromView(vec3 p) {
  return UvFromViewPosition(p, ssr.proj.xy, ssr.proj_offset.xyz);
}

// The ray depth term that interpolates linearly across the screen: 1/z under
// perspective, z itself under an orthographic camera.
float ScreenLinearDepth(float z) {
  return ssr.proj_offset.z > 0.5 ? z : 1.0 / z;
}

// The view depth back from an interpolated ScreenLinearDepth.
float DepthFromScreenLinear(float w) {
  return ssr.proj_offset.z > 0.5 ? w : 1.0 / w;
}

// Un-premultiplies a sampled premultiplied-alpha color.
vec3 Unpremultiply(vec4 c) { return c.a > 0.0 ? c.rgb / c.a : vec3(0.0); }

// Decodes a view-space normal octahedral-packed into two components by the
// depth-normal prepass (LinearDepthNormalFragment).
vec3 OctDecode(vec2 e) {
  vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
  float t = max(-n.z, 0.0);
  n.x += n.x >= 0.0 ? -t : t;
  n.y += n.y >= 0.0 ? -t : t;
  return normalize(n);
}

// Decodes the prepass alpha channel: plain roughness in [0, 1] for dielectrics
// (F0 = 0.04) or bit-packed (roughness, metallic, F0) in [2, 8388609] for metals.
void UnpackSsrMaterial(highp float packed, out float roughness,
                       out float metallic, out vec3 f0) {
  if (packed < 1.5) {
    roughness = clamp(packed, 0.0, 1.0);
    metallic = 0.0;
    f0 = vec3(0.04);
    return;
  }
  highp float v = floor(packed - 1.5);
  float mq = floor(v / 1048576.0);
  v -= mq * 1048576.0;
  float rq = floor(v / 32768.0);
  v -= rq * 32768.0;
  float bq = floor(v / 1024.0);
  v -= bq * 1024.0;
  float gq = floor(v / 32.0);
  float rq_r = v - gq * 32.0;
  roughness = clamp(rq / 31.0, 0.0, 1.0);
  metallic = clamp(mq / 7.0, 0.0, 1.0);
  vec3 sf0 = clamp(vec3(rq_r, gq, bq) / 31.0, vec3(0.0), vec3(1.0));
  f0 = sf0 * sf0;
}

// Perceptual-roughness default upper cutoff when ssr.fade.y is unset.
const float kSsrDefaultMaxRoughness = 0.55;
const float kTwoPi = 6.28318530718;

// Sampling the GGX Distribution of Visible Normals (Heitz 2018).
// Takes view direction [ve] in local tangent space (z = surface normal),
// isotropic GGX roughness [alpha], and uniform random numbers [u] in [0, 1)^2.
vec3 SampleGgxVndf(vec3 ve, float alpha, vec2 u) {
  vec3 vh = normalize(vec3(alpha * ve.x, alpha * ve.y, max(ve.z, 1e-4)));
  float lensq = vh.x * vh.x + vh.y * vh.y;
  vec3 t1 = lensq > 1e-7 ? vec3(-vh.y, vh.x, 0.0) * inversesqrt(lensq)
                         : vec3(1.0, 0.0, 0.0);
  vec3 t2 = cross(vh, t1);
  float r = sqrt(clamp(u.x, 0.0, 0.9999));
  float phi = kTwoPi * u.y;
  float tx = r * cos(phi);
  float ty = r * sin(phi);
  float s = 0.5 * (1.0 + vh.z);
  ty = (1.0 - s) * sqrt(max(0.0, 1.0 - tx * tx)) + s * ty;
  vec3 nh = tx * t1 + ty * t2 + sqrt(max(0.0, 1.0 - tx * tx - ty * ty)) * vh;
  return normalize(vec3(alpha * nh.x, alpha * nh.y, max(0.0, nh.z)));
}

void main() {
  float near = ssr.proj.z;
  float far = ssr.proj.w;
  float max_distance = ssr.march.x;
  float thickness = ssr.march.y;
  float start_bias = ssr.march.z;
  int max_steps = int(ssr.march.w);
  float intensity = ssr.params.x;
  int debug_view = int(ssr.params.y + 0.5);
  float blur = ssr.params.z;
  float stride = max(ssr.params.w, 1.0);
  float fade_start = clamp(ssr.fade.x, 0.0, 0.999);
  float max_roughness =
      ssr.fade.y > 0.0 ? clamp(ssr.fade.y, 0.05, 1.0) : kSsrDefaultMaxRoughness;
  float min_roughness_fade = max_roughness * 0.45;
  bool stochastic = ssr.fade.z > 0.5;
  float ggx_bias = clamp(ssr.fade.w, 0.0, 0.95);
  float frame_idx = ssr.proj_offset.w;

  vec4 depth_sample = texture(linear_depth, v_uv);
  vec3 origin = ViewPositionAt(v_uv);

  // Debug views, evaluated before any early-out so they show what the trace
  // actually reads.
  if (debug_view == 5) {
    float g = depth_sample.r / far;
    frag_color = vec4(vec3(g), 1.0);
    return;
  }
  if (debug_view == 3) {
    vec3 dn = OctDecode(depth_sample.gb);
    frag_color = vec4(dn * 0.5 + 0.5, 1.0);
    return;
  }

  // Background texels (no geometry) reflect nothing.
  if (origin.z >= far) {
    frag_color = vec4(0.0);
    return;
  }

  // The smooth, interpolated view-space normal (octahedral in green/blue) and
  // perceptual roughness (alpha) written by the depth prepass. Using the
  // shaded vertex normal rather than one reconstructed from depth keeps
  // reflections smooth across curved surfaces instead of faceted per triangle.
  vec3 normal = OctDecode(depth_sample.gb);
  float roughness;
  float metallic;
  vec3 f0;
  UnpackSsrMaterial(depth_sample.a, roughness, metallic, f0);

  // Screen-space reflections fade out as roughness approaches max_roughness,
  // handing rough lobes back to the environment map.
  float roughness_fade =
      1.0 - smoothstep(min_roughness_fade, max_roughness, roughness);
  if (roughness_fade <= 0.0) {
    frag_color = vec4(0.0);
    return;
  }

  // View-space reflection of the eye-to-pixel ray about the surface normal
  // (or a VNDF GGX microfacet normal when stochastic mode is enabled).
  vec3 incident = -ViewDirectionAt(origin, ssr.proj_offset.xyz);
  vec3 view_dir = -incident;
  vec3 reflection;
  float ray_jitter = 0.0;
  if (stochastic) {
    // Spatiotemporal interleaved gradient noise decorrelated per frame.
    vec2 seed_px = gl_FragCoord.xy + vec2(frame_idx * 5.588238, frame_idx * 3.171573);
    float u1 = InterleavedGradientNoise(seed_px);
    float u2 = InterleavedGradientNoise(seed_px + vec2(17.0, 31.0));
    ray_jitter = InterleavedGradientNoise(seed_px + vec2(43.0, 11.0));
    float alpha = max(roughness * roughness, 0.002);
    if (roughness > 0.04) {
      vec3 up = abs(normal.z) < 0.999 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
      vec3 tangent = normalize(cross(up, normal));
      vec3 bitangent = cross(normal, tangent);
      vec3 ve = vec3(dot(view_dir, tangent), dot(view_dir, bitangent),
                     max(dot(view_dir, normal), 1e-4));
      vec2 biased_u = vec2(u1 * (1.0 - ggx_bias), u2);
      vec3 h_local = SampleGgxVndf(ve, alpha, biased_u);
      vec3 h_view = normalize(tangent * h_local.x + bitangent * h_local.y +
                              normal * h_local.z);
      reflection = reflect(incident, h_view);
      if (dot(reflection, normal) <= 0.0) {
        reflection = reflect(incident, normal);
      }
    } else {
      reflection = reflect(incident, normal);
    }
  } else {
    reflection = reflect(incident, normal);
  }

  // March the reflected ray in screen space: project the ray's start and end
  // to UVs and walk the screen-space segment in equal steps. View-space
  // depth is recovered per step from ScreenLinearDepth, which is linear
  // across the screen.
  vec3 ray_start = origin + normal * start_bias;
  vec3 ray_end = ray_start + reflection * max_distance;
  // Clip the segment to the near plane so the projection stays in front of
  // the eye (z > near).
  if (ray_end.z < near) {
    float t = (near - ray_start.z) / (ray_end.z - ray_start.z);
    ray_end = mix(ray_start, ray_end, clamp(t, 0.0, 1.0));
  }

  vec2 uv_start = UvFromView(ray_start);
  vec2 uv_end = UvFromView(ray_end);
  float inv_z_start = ScreenLinearDepth(ray_start.z);
  float inv_z_end = ScreenLinearDepth(ray_end.z);

  // The ray's screen-space length in pixels. Steps advance a fixed pixel
  // [stride] along it, so sampling density is set by the stride (not by the
  // ray's length, which would spread a fixed step count thin on long rays
  // and skip surfaces). The march stops at the ray's end, the screen border,
  // or the [max_steps] ceiling, whichever comes first; a ray longer than
  // stride * max_steps is truncated and fades out by distance.
  vec2 res = ssr.viewport.xy;
  float total_px = length((uv_end - uv_start) * res);
  if (total_px < 1.0) {
    frag_color = vec4(0.0);
    return;
  }

  float confidence = 0.0;
  vec2 hit_uv = vec2(0.0);
  // Parameter [0,1] of the accepted hit along the ray, used to widen the
  // glossy blur with distance.
  float hit_t = 0.0;
  // Parameter of the previous sample, the near end of the refine bracket.
  float prev_t = 0.0;

  for (int i = 1; i <= MAX_SSR_STEPS; i++) {
    if (i > max_steps) {
      break;
    }
    float traveled = (float(i) - ray_jitter * 0.75) * stride;
    // Stop at the ray's end (the max-distance point).
    if (traveled >= total_px) {
      break;
    }
    float t = traveled / total_px;
    vec2 uv = mix(uv_start, uv_end, t);
    // Stop when the ray leaves the screen.
    if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
      break;
    }
    // Perspective-correct view-space depth of the ray at this screen point.
    float ray_z = DepthFromScreenLinear(mix(inv_z_start, inv_z_end, t));
    float scene_z = texture(linear_depth, uv).r;
    // Skip background (sky) texels: no geometry to reflect there.
    if (scene_z >= far) {
      prev_t = t;
      continue;
    }
    float delta = ray_z - scene_z;
    // Accept only a crossing within the surface's assumed thickness. A
    // crossing beyond it means the ray passed behind a nearer occluder into
    // open space, so keep marching: that is what lets a reflection reach an
    // object standing behind a closer one (rather than stopping at the
    // first surface the ray goes behind).
    if (delta > 0.0 && delta < thickness) {
      // Binary-search the exact crossing between the last sample and this
      // one, so the hit is pinned far more precisely than the coarse step,
      // removing most of the per-step banding.
      float lo = prev_t;
      float hi = t;
      for (int j = 0; j < MAX_SSR_REFINE_STEPS; j++) {
        float mid = 0.5 * (lo + hi);
        vec2 muv = mix(uv_start, uv_end, mid);
        float mz = DepthFromScreenLinear(mix(inv_z_start, inv_z_end, mid));
        if (mz - texture(linear_depth, muv).r > 0.0) {
          hi = mid;
        } else {
          lo = mid;
        }
      }
      vec2 candidate_uv = mix(uv_start, uv_end, hi);

      // Backface rejection. A real reflection lands on a surface that faces
      // the incoming ray. When the surface at the hit faces away, the ray
      // passed behind a nearer object in screen space, so the color here is
      // that occluder's, not the reflected surface's. Reject it and keep
      // marching (so a valid surface further along can still be found, and
      // if none is, the pixel falls back to its image-based reflection).
      vec3 hit_normal = OctDecode(texture(linear_depth, candidate_uv).gb);
      float facing_hit = -dot(reflection, hit_normal);
      if (facing_hit > 0.0) {
        hit_t = hi;
        hit_uv = candidate_uv;
        // Confidence fades the reflection where it is least reliable: a thin
        // band at the screen border (a hit there has no off-screen data
        // behind it), toward the end of the reachable range so reflections
        // taper off instead of ending in a hard line, and at grazing hits
        // where the ray skims the surface.
        vec2 edge = clamp(min(hit_uv, 1.0 - hit_uv) / kEdgeFade, 0.0, 1.0);
        float edge_fade = smoothstep(0.0, 1.0, edge.x) *
                          smoothstep(0.0, 1.0, edge.y);
        // The reflection is limited by whichever binds first: the world max
        // distance (hit_t, the fraction of the ray traveled) or the step
        // budget (i / max_steps). Fade toward whichever is nearer its limit,
        // so lowering max steps just fades reflections sooner rather than
        // hard-cutting them.
        float range_fraction = max(hit_t, float(i) / float(max_steps));
        float distance_fade = 1.0 - smoothstep(fade_start, 1.0, range_fraction);
        float face_fade = smoothstep(0.0, 0.25, facing_hit);
        confidence = edge_fade * distance_fade * face_fade;
        break;
      }
    }
    prev_t = t;
  }

  if (debug_view == 1) {
    frag_color = vec4(hit_uv * confidence, 0.0, 1.0);
    return;
  }
  if (debug_view == 2) {
    frag_color = vec4(vec3(confidence > 0.0 ? 1.0 : 0.0), 1.0);
    return;
  }
  if (debug_view == 4) {
    frag_color = vec4(vec3(confidence), 1.0);
    return;
  }

  if (confidence <= 0.0) {
    frag_color = vec4(0.0);
    return;
  }

  // Fresnel weight (Schlick): dielectrics blend by scalar F0 = 0.04, while
  // conductors have zero diffuse so a hit replaces environment specular across
  // full hit coverage, tinted by metallic F0 Fresnel.
  float facing = clamp(dot(normal, -incident), 0.0, 1.0);
  float fresnel_pow = pow(1.0 - facing, 5.0);
  float dielectric_fresnel = 0.04 + 0.96 * fresnel_pow;
  vec3 metallic_fresnel = f0 + (vec3(1.0) - f0) * fresnel_pow;
  float coverage = clamp(confidence * intensity * roughness_fade, 0.0, 1.0);
  float strength = mix(coverage * dielectric_fresnel, coverage, metallic);
  vec3 tint = mix(vec3(1.0), metallic_fresnel, metallic);

  // Glossy blur of the reflected color. Stochastic mode already spreads rays
  // across the GGX microfacet lobe and relies on SVGF denoising, so it keeps a
  // single clean hit tap instead of adding screen-space blur halos.
  vec3 reflected_rgb;
  if (blur <= 0.0 || stochastic) {
    reflected_rgb = Unpremultiply(texture(input_color, hit_uv));
  } else {
    float radius = blur * (0.004 + 0.03 * hit_t);
    vec3 sum = vec3(0.0);
    for (int k = 0; k < SSR_BLUR_TAPS; k++) {
      float tap_radius =
          sqrt((float(k) + 0.5) / float(SSR_BLUR_TAPS)) * radius;
      float theta = float(k) * kGoldenAngle;
      vec2 offset = vec2(cos(theta), sin(theta)) * tap_radius;
      sum += Unpremultiply(texture(input_color, hit_uv + offset));
    }
    reflected_rgb = sum / float(SSR_BLUR_TAPS);
  }

  // Output premultiplied so SVGF denoising and bilinear upsampling never bleed
  // uncovered texels. In replacement mode alpha carries raw hit coverage so the
  // composite subtracts the blocked environment specular across the full hit
  // while adding the Fresnel-weighted screen-space radiance.
  if (ssr.extra.x > 0.5) {
    vec3 fresnel_rgb =
        mix(vec3(dielectric_fresnel), metallic_fresnel, metallic);
    frag_color = vec4(reflected_rgb * fresnel_rgb * coverage, coverage);
  } else {
    frag_color = vec4(reflected_rgb * tint * strength, strength);
  }
}
