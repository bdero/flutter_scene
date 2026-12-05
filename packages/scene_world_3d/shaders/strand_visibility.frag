#include <strand_visibility_info.glsl>
#include <coat_opacity.glsl>

uniform sampler2D scene_depth;
uniform sampler2D coat_opacity;

in highp vec3 world_position;
in highp vec3 strand_normal;
in highp vec3 strand_tangent;
in highp vec3 pigment;
in highp vec2 profile;
layout(location = 0) out vec4 weighted_color;
layout(location = 1) out vec4 optical_depth;

#ifdef STRAND_TEMPORAL
in highp vec4 current_strand_clip;
in highp vec4 previous_strand_clip;
layout(location = 2) out vec4 strand_motion_depth;
#endif

float FilteredTransmittance(vec3 point) {
  float layers = groom.resolution_population_layers.w;
  if (layers < 1.0) return 1.0;
  vec3 biased = point + groom.light_key.xyz * groom.fill_shadow_filter_bias.w;
  vec3 p = (groom.world_to_atlas * vec4(biased, 1.0)).xyz;
  float radius = groom.fill_shadow_filter_bias.z / float(textureSize(coat_opacity, 0).x);
  float strength = groom.fill_shadow_filter_bias.y;
  float center = exp(-strength * SampleLayeredCoatOpacity(coat_opacity, p, int(layers)));
  float edges = 0.0;
  for (int i = 0; i < 4; i++) {
    vec2 shift = i < 2 ? vec2(radius, 0.0) : vec2(0.0, radius);
    if ((i % 2) != 0) shift = -shift;
    float tau = SampleLayeredCoatOpacity(coat_opacity, p + vec3(shift, 0.0), int(layers));
    edges += exp(-strength * tau);
  }
  return .40 * center + .15 * edges;
}

void main() {
  vec2 uv = gl_FragCoord.xy / groom.resolution_population_layers.xy;
  ivec2 extent = textureSize(scene_depth, 0);
  float opaque = texelFetch(scene_depth,
                            clamp(ivec2(uv * vec2(extent)), ivec2(0), extent - 1), 0).r;
  vec3 eye_delta = groom.eye_radius.xyz - world_position;
  float z = -dot(eye_delta, groom.forward_depth.xyz);
  if (z <= 0.0 || (opaque > 0.0 && z > opaque + .0015)) discard;

  float coverage = clamp(profile.x * (1.0 - smoothstep(.3, 1.0, abs(profile.y))), 0.0, .97);
  if (coverage <= .0001) discard;
  float tau = -log(1.0 - coverage) * groom.resolution_population_layers.z;

  vec3 t = normalize(strand_tangent);
  vec3 n = strand_normal * inversesqrt(max(dot(strand_normal, strand_normal), 1e-9));
  vec3 l = groom.light_key.xyz;
  vec3 v = normalize(eye_delta);
  float tl = dot(t, l);
  float key = mix(sqrt(max(1.0 - tl * tl, 0.0)), max(dot(n, l), 0.0), .46);
  vec3 h = normalize(l + v + vec3(0.0, 0.00001, 0.0));
  float th = dot(t, h);
  float sheen = pow(max(1.0 - th * th, 0.0), 9.0) * max(dot(n, l) + .25, 0.0);
  float transmitted = FilteredTransmittance(world_position);
  float forward = .35 + .65 * pow(clamp(.5 - .5 * dot(l, v), 0.0, 1.0), 2.0);
  float scattered = (1.0 - transmitted) * forward * groom.scatter_projection.x;
  vec3 lit = pigment * (groom.fill_shadow_filter_bias.x +
                         groom.light_key.w * (key * transmitted + scattered));
  lit += vec3(.034) * sheen * transmitted * groom.light_key.w;

  // Favor the front of the coat while keeping overlap order independent.
  float relative_depth = max(0.0, z - groom.forward_depth.w);
  float weight = 1.0 / (1.0 + 8.0 * relative_depth * relative_depth);
  weighted_color = vec4(lit, 1.0) * (tau * weight);
  optical_depth = vec4(tau, 0.0, 0.0, 0.0);
#ifdef STRAND_TEMPORAL
  float weighted_tau = tau * weight;
  bool valid = groom.scatter_projection.w > 0.5 &&
      current_strand_clip.w > 1e-5 && previous_strand_clip.w > 1e-5;
  vec2 velocity = vec2(0.0);
  if (valid) {
    vec2 current = current_strand_clip.xy / current_strand_clip.w;
    vec2 previous = previous_strand_clip.xy / previous_strand_clip.w;
    velocity = (current - previous) * vec2(0.5, -0.5);
  }
  optical_depth.g = weighted_tau;
  strand_motion_depth = vec4(
      velocity,
      relative_depth,
      valid ? 1.0 : 0.0) * weighted_tau;
#endif
}
