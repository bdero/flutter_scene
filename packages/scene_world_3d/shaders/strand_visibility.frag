#include <strand_visibility_info.glsl>
#include <coat_opacity.glsl>
#include <diffuse_sh.glsl>
#include <fiber_scattering.glsl>

#include <strand_fragment_coverage.glsl>
uniform sampler2D coat_opacity;
uniform sampler2D strand_environment_sh;

in highp vec3 world_position;
in highp vec3 strand_normal;
in highp vec3 strand_tangent;
in highp vec3 pigment;
in highp vec2 profile;
in highp float moisture;
layout(location = 0) out vec4 weighted_color;
layout(location = 1) out vec4 optical_depth;
#ifdef STRAND_LAYERS
uniform sampler2D strand_front_depth;
layout(location = 2) out vec4 rear_weighted_color;
#endif

#ifdef STRAND_TEMPORAL
in highp vec4 current_strand_clip;
in highp vec4 previous_strand_clip;
#ifdef STRAND_LAYERS
layout(location = 3) out vec4 strand_motion_depth;
#else
layout(location = 2) out vec4 strand_motion_depth;
#endif
#endif

vec3 StrandEnvironment(vec3 normal) {
  if (groom.environment_info.z < 0.5) {
    return vec3(groom.fill_shadow_filter_bias.x);
  }
  vec3 direction = mat3(groom.environment_transform) * normal;
  vec3 irradiance = EvaluateDiffuseSH(strand_environment_sh, direction, 0);
  float blend = groom.environment_info.y;
  if (blend > 0.0) {
    irradiance = mix(irradiance, EvaluateDiffuseSH(strand_environment_sh, direction, 1), blend);
  }
  return max(irradiance, vec3(0.0)) * groom.environment_info.x;
}

// Differencing the cumulative atlas removes extinction from distant fibers.
// Sample a short interval on either side of the fiber along the key axis.
float NearbyFiberInteraction(vec3 position) {
  int layers = int(groom.resolution_population_layers.w);
  if (layers < 4) return 0.0;
  vec3 p = (groom.world_to_atlas * vec4(position, 1.0)).xyz;
  float step_z = 1.5 / float(layers);
  float nearer = SampleLayeredCoatOpacity(coat_opacity, p - vec3(0.0, 0.0, step_z), layers);
  float farther = SampleLayeredCoatOpacity(coat_opacity, p + vec3(0.0, 0.0, step_z), layers);
  return 1.0 - exp(-groom.fill_shadow_filter_bias.y * max(farther - nearer, 0.0));
}

void main() {
  vec3 eye_delta = groom.eye_radius.xyz - world_position;
  float z = -dot(eye_delta, groom.forward_depth.xyz);
  float coverage = StrandCoverage(z, profile);
  if (coverage <= .0001) discard;
  float tau = -log(1.0 - coverage) * groom.resolution_population_layers.z;

  vec3 t = normalize(strand_tangent);
  vec3 n = strand_normal * inversesqrt(max(dot(strand_normal, strand_normal), 1e-9));
  vec3 l = groom.light_key.xyz;
  vec3 v = normalize(eye_delta);
  float transmitted = FilteredCoatTransmittance(
      coat_opacity, groom.world_to_atlas, world_position, l,
      vec4(groom.resolution_population_layers.w, groom.fill_shadow_filter_bias.yzw));
  float forward = .35 + .65 * pow(clamp(.5 - .5 * dot(l, v), 0.0, 1.0), 2.0);
  float scattered = (1.0 - transmitted) * forward * groom.scatter_projection.x * (1.0 - .65 * moisture);
  vec3 wet_pigment = pigment * mix(vec3(1.0), vec3(.54, .62, .68), moisture);
  vec3 fill = StrandEnvironment(dot(n, n) > 0.25 ? n : v);
  vec3 key_light = groom.key_color_scattering.rgb * groom.light_key.w;

  vec3 indirect = key_light * scattered;
  float scattering_strength = groom.key_color_scattering.w;
  if (scattering_strength > 0.0) {
    float interaction = NearbyFiberInteraction(world_position) * scattering_strength;
    // Each extra interaction retains a pigment-dependent fraction of the
    // incident light. The short geometric series stays bounded in dense fur.
    vec3 retention = clamp(wet_pigment, 0.0, 1.0) *
        (interaction * mix(0.55, 0.23, moisture));
    vec3 bounces = retention * (1.0 + retention * (1.0 + retention));
    // Broaden key light into the coat while letting dense roots occlude fill.
    vec3 incident = fill + key_light * sqrt(transmitted) * (0.25 + 0.25 * forward);
    indirect = mix(indirect, vec3(0.0), interaction) + incident * bounces;
    fill *= 1.0 - 0.65 * interaction;
  }
  float incidence = dot(n, l);
  float facing = max(incidence, 0.0);
  vec3 coat_light = key_light * transmitted;
  vec3 lit = wet_pigment * (fill + indirect);
  if (groom.fiber_options.z > 0.5) {
    vec4 fiber = groom.fiber_parameters;
    vec3 attenuation = exp(-2.0 * FiberPigmentAbsorption(wet_pigment));
    vec3 lobes = EvaluateCylinderFiber(
        t, v, l, attenuation,
        mix(fiber.x, fiber.x * 0.55, moisture),
        mix(fiber.y, fiber.y * 0.60, moisture),
        fiber.z, fiber.w, groom.fiber_options.x,
        groom.fiber_options.y * (1.0 - moisture));
    // Estimate the broad undercoat return with a tangent-plane average of
    // the projected fiber area. The resolved tip still uses its own axis.
    float coat_across = sqrt(0.5 + 0.5 * incidence * incidence);
    float coat_key = mix(coat_across, facing, .46);
    lit += coat_light * (wet_pigment * coat_key + lobes);
  } else {
    float tl = dot(t, l);
    float key = mix(sqrt(max(1.0 - tl * tl, 0.0)), facing, .46);
    vec3 h = normalize(l + v + vec3(0.0, 0.00001, 0.0));
    float th = dot(t, h);
    float sheen = pow(max(1.0 - th * th, 0.0), mix(9.0, 27.0, moisture)) *
        max(incidence + .25, 0.0);
    lit += coat_light *
        (wet_pigment * key + vec3(.88, .95, 1.0) * mix(.034, .16, moisture) * sheen);
  }

  // Favor the front of the coat while keeping overlap order independent.
  float relative_depth = max(0.0, z - groom.forward_depth.w);
  float weight = 1.0 / (1.0 + 8.0 * relative_depth * relative_depth);
  float front_tau = tau;
#ifdef STRAND_LAYERS
  float nearest = texelFetch(strand_front_depth, ivec2(gl_FragCoord.xy), 0).r;
  float thickness = groom.fiber_options.w;
  float front = nearest > 0.0
      ? 1.0 - smoothstep(thickness * 0.5, thickness * 1.5, z - nearest)
      : 1.0;
  front_tau *= front;
  float rear_tau = tau - front_tau;
  rear_weighted_color = vec4(lit, 1.0) * (rear_tau * weight);
  optical_depth = vec4(front_tau, rear_tau, 0.0, 0.0);
#else
  optical_depth = vec4(tau, 0.0, 0.0, 0.0);
#endif
  float weighted_tau = front_tau * weight;
  weighted_color = vec4(lit, 1.0) * weighted_tau;
#ifdef STRAND_TEMPORAL
#ifndef STRAND_LAYERS
  optical_depth.g = weighted_tau;
#endif
  bool valid = groom.scatter_projection.w > 0.5 &&
      current_strand_clip.w > 1e-5 && previous_strand_clip.w > 1e-5;
  vec2 velocity = vec2(0.0);
  if (valid) {
    vec2 current = current_strand_clip.xy / current_strand_clip.w;
    vec2 previous = previous_strand_clip.xy / previous_strand_clip.w;
    velocity = (current - previous) * vec2(0.5, -0.5);
  }
  strand_motion_depth = vec4(
      velocity,
      relative_depth,
      valid ? 1.0 : 0.0) * weighted_tau;
#endif
}
