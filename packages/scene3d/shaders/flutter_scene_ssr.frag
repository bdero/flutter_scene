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
  // Maps trace-depth texture UV to full-res screen UV (xy scale, zw offset);
  // identity unless linear_depth is an exact 2x subsample.
  vec4 depth_uv;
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
#define MAX_SSR_REFINE_STEPS 8

const float kEpsilon = 0.0001;
// Screen-edge fade width, as a fraction of the viewport: reflections ramp
// out over this band as the hit approaches a screen border.
const float kEdgeFade = 0.08;

// Glossy reflection blur: a small Vogel disk of taps around the hit, with a
// radius that grows with the blur strength and the march distance (a rougher
// surface, or a more distant hit, spreads the reflected cone wider).
#define SSR_BLUR_TAPS 12
const float kGoldenAngle = 2.39996323;

// The full-res screen UV a trace-depth texel at texture UV [uv] holds.
highp vec2 DepthSampleUv(highp vec2 uv) {
  return uv * ssr.depth_uv.xy + ssr.depth_uv.zw;
}

// The trace-depth texture UV corresponding to full-res screen UV [uv].
highp vec2 DepthTextureUv(highp vec2 uv) {
  return (uv - ssr.depth_uv.zw) / ssr.depth_uv.xy;
}

// Projects a view-space position to a full-res screen UV. Valid for positions
// past the near plane.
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
// (F0 = 0.04) or signed packed (roughness, metallic, 6-bit F0) in +/-[2, 16515073]
// for metals.
void UnpackSsrMaterial(highp float packed, out float roughness,
                       out float metallic, out vec3 f0) {
  if (packed >= 0.0 && packed < 1.5) {
    roughness = clamp(packed, 0.0, 1.0);
    metallic = 0.0;
    f0 = vec3(0.04);
    return;
  }
  bool high_m = packed < 0.0;
  highp float v = abs(packed) - 2.0;
  float mb = floor(v / 5505024.0);
  v -= mb * 5505024.0;
  float rq = floor(v / 262144.0);
  v -= rq * 262144.0;
  float bq = floor(v / 4096.0);
  v -= bq * 4096.0;
  float gq = floor(v / 64.0);
  float rq_r = v - gq * 64.0;
  roughness = clamp(rq / 20.0, 0.0, 1.0);
  metallic = clamp((mb + (high_m ? 4.0 : 1.0)) / 6.0, 0.0, 1.0);
  vec3 sf0 = clamp(vec3(rq_r, gq, bq) / 63.0, vec3(0.0), vec3(1.0));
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

// Smith G1 masking-shadowing term for GGX (alpha = roughness^2).
float SmithG1(float n_dot_x, float alpha) {
  float a2 = alpha * alpha;
  float nd2 = n_dot_x * n_dot_x;
  return (2.0 * n_dot_x) / max(n_dot_x + sqrt(a2 + (1.0 - a2) * nd2), 1e-4);
}

// Perpendicular distance from point [p] to the ray starting at [o] along unit
// direction [dir].
float PointToRayDistance(vec3 p, vec3 o, vec3 dir) {
  return length(cross(p - o, dir));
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
  vec3 origin = ViewPositionFromUv(
      DepthSampleUv(v_uv), depth_sample.r, ssr.proj.xy, ssr.proj_offset.xyz);

  // Debug views, evaluated before any early-out so they show what the trace
  // actually reads.
  if (debug_view == 5) {
    float g = depth_sample.r / far;
    frag_color = vec4(vec3(g), 1.0);
  } else {
    if (debug_view == 3) {
      vec3 dn = OctDecode(depth_sample.gb);
      frag_color = vec4(dn * 0.5 + 0.5, 1.0);
    } else {

      // Background texels (no geometry) reflect nothing.
      if (origin.z >= far) {
        frag_color = vec4(0.0);
      } else {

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
        // handing rough lobes back to the environment map. Stochastic mode widens
        // the GGX lobe physically across roughness, so it fades only near the cutoff.
        bool replace_env = ssr.extra.x > 0.5;
        float rough_fade_start =
            (stochastic || replace_env) ? max_roughness * 0.85 : min_roughness_fade;
        float roughness_fade =
            1.0 - smoothstep(rough_fade_start, max_roughness, roughness);
        if (roughness_fade <= 0.0) {
          frag_color = vec4(0.0);
        } else {

          // View-space reflection of the eye-to-pixel ray about the surface normal
          // (or a VNDF GGX microfacet normal when stochastic mode is enabled).
          vec3 incident = -ViewDirectionAt(origin, ssr.proj_offset.xyz);
          vec3 view_dir = -incident;
          vec3 reflection;
          vec3 half_vec = normal;
          float ray_jitter = 0.0;
          float ggx_alpha = max(roughness * roughness, 0.002);
          if (stochastic) {
            // Spatiotemporal interleaved gradient noise decorrelated per frame.
            vec2 seed_px = gl_FragCoord.xy + vec2(frame_idx * 5.588238, frame_idx * 3.171573);
            float u1 = InterleavedGradientNoise(seed_px);
            float u2 = InterleavedGradientNoise(seed_px + vec2(17.0, 31.0));
            ray_jitter = InterleavedGradientNoise(seed_px + vec2(43.0, 11.0));
            if (roughness > 0.04) {
              vec3 up = abs(normal.z) < 0.999 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0);
              vec3 tangent = normalize(cross(up, normal));
              vec3 bitangent = cross(normal, tangent);
              vec3 ve = vec3(dot(view_dir, tangent), dot(view_dir, bitangent),
                             max(dot(view_dir, normal), 1e-4));
              vec2 biased_u = vec2(u1 * (1.0 - ggx_bias), u2);
              vec3 h_local = SampleGgxVndf(ve, ggx_alpha, biased_u);
              vec3 h_view = normalize(tangent * h_local.x + bitangent * h_local.y +
                                      normal * h_local.z);
              reflection = reflect(incident, h_view);
              if (dot(reflection, normal) <= 0.0) {
                h_view = normal;
                reflection = reflect(incident, normal);
              }
              half_vec = h_view;
            } else {
              reflection = reflect(incident, normal);
            }
          } else {
            reflection = reflect(incident, normal);
          }

          // March the reflected ray in screen space. Stochastic/replacement mode
          // extends grazing ray reach by 1/(N.V), clips the screen segment to the
          // viewport before marching, and uses exponential step spacing with
          // step-length-adaptive thickness so near contacts stay sharp while longer
          // grazing rays reach across the room without tunneling or cutting off.
          float ndotv_clamped = clamp(dot(normal, view_dir), 0.0, 1.0);
          float ray_reach = (stochastic || replace_env)
                                ? max_distance / max(ndotv_clamped, 0.15)
                                : max_distance;
          vec3 ray_start = origin + normal * start_bias;
          vec3 ray_end = ray_start + reflection * ray_reach;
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

          vec2 res = ssr.viewport.xy;
          bool use_clipped_exp = stochastic || replace_env;
          if (use_clipped_exp) {
            // Clip the projected ray to [0, 1]^2 so every step lands on screen.
            vec2 extent = uv_end - uv_start;
            vec2 exit_t = vec2(
                extent.x >= 0.0 ? (1.0 - uv_start.x) : uv_start.x,
                extent.y >= 0.0 ? (1.0 - uv_start.y) : uv_start.y) /
                max(abs(extent), vec2(1e-6));
            float clip_t = min(min(exit_t.x, exit_t.y), 1.0);
            if (clip_t < 1.0) {
              uv_end = uv_start + extent * clip_t;
              inv_z_end = mix(inv_z_start, inv_z_end, clip_t);
            }
          }

          float total_px = length((uv_end - uv_start) * res);
          if (total_px < 1.0) {
            frag_color = vec4(0.0);
          } else {

            float confidence = 0.0;
            vec2 hit_uv = vec2(0.0);
            // Parameter [0,1] of the accepted hit along the ray, used to widen the
            // glossy blur with distance.
            float hit_t = 0.0;
            // Parameter of the previous sample, the near end of the refine bracket.
            float prev_t = 0.0;
            vec3 prev_ray_pos = ray_start;
            bool prev_in_front = true;

            for (int i = 1; i <= MAX_SSR_STEPS; i++) {
              if (i > max_steps) {
                break;
              }
              float t;
              if (use_clipped_exp) {
                float f = clamp((float(i) - ray_jitter * 0.5) / float(max_steps), 0.0, 1.0);
                t = max(pow(f, 1.5), float(i) / max(total_px, 1.0));
                if (t > 1.0) {
                  break;
                }
              } else {
                float traveled = (float(i) - ray_jitter * 0.75) * stride;
                if (traveled >= total_px) {
                  break;
                }
                t = traveled / total_px;
              }
              vec2 uv = mix(uv_start, uv_end, t);
              // Stop when the ray leaves the screen.
              if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
                break;
              }
              // Perspective-correct view-space depth of the ray at this screen point.
              float ray_z = DepthFromScreenLinear(mix(inv_z_start, inv_z_end, t));
              vec3 ray_pos = ViewPositionFromUv(uv, ray_z, ssr.proj.xy, ssr.proj_offset.xyz);
              vec4 scene_sample = texture(linear_depth, DepthTextureUv(uv));
              float scene_z = scene_sample.r;
              float step_len = length(ray_pos - prev_ray_pos);
              float last_t = prev_t;
              bool last_in_front = prev_in_front;
              prev_t = t;
              prev_ray_pos = ray_pos;

              // Skip background (sky) texels: no geometry to reflect there.
              if (scene_z >= far) {
                prev_in_front = true;
                continue;
              }
              float delta = ray_z - scene_z;
              bool hit_candidate = false;
              float coarse_tk = thickness;
              if (delta >= 0.0) {
                vec3 scene_pos =
                    ViewPositionFromUv(uv, scene_z, ssr.proj.xy, ssr.proj_offset.xyz);
                float away = PointToRayDistance(scene_pos, ray_start, reflection);
                if (use_clipped_exp) {
                  float px_world =
                      (2.0 * ssr.proj.x * ViewProjectionDepthFactor(scene_z, ssr.proj_offset.xyz)) *
                      ssr.viewport.z;
                  coarse_tk = max(max(thickness, px_world * 3.0), step_len * 1.1);
                  hit_candidate = away <= coarse_tk;
                } else {
                  hit_candidate =
                      delta > 0.0 && delta < thickness && away <= thickness;
                }
                // A ray passing far behind a foreground occluder (away > coarse_tk) is
                // still in front of the background surface behind it, so keep
                // prev_in_front true for binary refinement once the ray reaches the
                // background.
                prev_in_front = !hit_candidate;
              } else {
                prev_in_front = true;
              }

              if (hit_candidate) {
                // Backface check on the coarse hit so rays grazing the back of thin
                // foreground geometry continue marching toward the real surface behind it.
                // The default march refines first instead, since its coarse sample can land
                // on a thin object's back face while the crossing is on its front face.
                if (use_clipped_exp && -dot(reflection, OctDecode(scene_sample.gb)) <= 0.0) {
                  prev_in_front = true;
                  continue;
                }

                // Binary-search the exact crossing between the last sample and this
                // one, so the hit is pinned far more precisely than the coarse step.
                float lo = last_t;
                float hi = t;
                if (last_in_front) {
                  for (int j = 0; j < MAX_SSR_REFINE_STEPS; j++) {
                    float mid = 0.5 * (lo + hi);
                    vec2 muv = mix(uv_start, uv_end, mid);
                    float mz = DepthFromScreenLinear(mix(inv_z_start, inv_z_end, mid));
                    vec4 ms = texture(linear_depth, DepthTextureUv(muv));
                    float mdelta = mz - ms.r;
                    bool mhit = ms.r < far && mdelta >= 0.0 &&
                                (use_clipped_exp || mdelta < thickness);
                    if (mhit) {
                      bool mfront = -dot(reflection, OctDecode(ms.gb)) > 0.0;
                      vec3 mpos = ViewPositionFromUv(
                          muv, ms.r, ssr.proj.xy, ssr.proj_offset.xyz);
                      mhit = mfront &&
                             PointToRayDistance(mpos, ray_start, reflection) <= coarse_tk;
                    }
                    if (mhit) {
                      hi = mid;
                    } else {
                      lo = mid;
                    }
                  }
                }
                vec2 candidate_uv = mix(uv_start, uv_end, hi);
                vec4 cand_sample =
                    texture(linear_depth, DepthTextureUv(candidate_uv));
                if (cand_sample.r >= far) {
                  continue;
                }

                // Backface rejection. A real reflection lands on a surface that faces
                // the incoming ray.
                vec3 hit_normal = OctDecode(cand_sample.gb);
                float facing_hit = -dot(reflection, hit_normal);
                if (facing_hit > 0.0) {
                  hit_t = hi;
                  hit_uv = candidate_uv;
                  vec2 edge = clamp(min(hit_uv, 1.0 - hit_uv) / kEdgeFade, 0.0, 1.0);
                  float edge_fade = smoothstep(0.0, 1.0, edge.x) *
                                    smoothstep(0.0, 1.0, edge.y);
                  if (use_clipped_exp) {
                    float dist_fade = 1.0 - smoothstep(0.85, 1.0, hit_t);
                    confidence = edge_fade * dist_fade;
                  } else {
                    float range_fraction = max(hit_t, float(i) / float(max_steps));
                    float distance_fade = 1.0 - smoothstep(fade_start, 1.0, range_fraction);
                    float face_fade = smoothstep(0.0, 0.25, facing_hit);
                    confidence = edge_fade * distance_fade * face_fade;
                  }
                  break;
                }
              }
            }

            if (debug_view == 1) {
              frag_color = vec4(hit_uv * confidence, 0.0, 1.0);
            } else {
              if (debug_view == 2) {
                frag_color = vec4(vec3(confidence > 0.0 ? 1.0 : 0.0), 1.0);
              } else {
                if (debug_view == 4) {
                  frag_color = vec4(vec3(confidence), 1.0);
                } else {

                  if (confidence <= 0.0) {
                    frag_color = vec4(0.0);
                  } else {

                    // Fresnel weight (Schlick) and GGX VNDF shadowing factor G1(N.L) in
                    // stochastic mode (since VNDF importance sampling cancels G1(N.V) and D).
                    float facing = stochastic
                                       ? clamp(dot(view_dir, half_vec), 0.0, 1.0)
                                       : clamp(dot(normal, view_dir), 0.0, 1.0);
                    float fresnel_pow = pow(1.0 - facing, 5.0);
                    float dielectric_fresnel = 0.04 + 0.96 * fresnel_pow;
                    vec3 metallic_fresnel = f0 + (vec3(1.0) - f0) * fresnel_pow;
                    float vndf_g1 = stochastic
                                        ? SmithG1(clamp(dot(normal, reflection), 1e-4, 1.0),
                                                  ggx_alpha)
                                        : 1.0;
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
                    if (replace_env) {
                      vec3 fresnel_rgb = metallic_fresnel * vndf_g1;
                      frag_color = vec4(reflected_rgb * fresnel_rgb * coverage, coverage);
                    } else {
                      frag_color = vec4(reflected_rgb * tint * strength, strength);
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
