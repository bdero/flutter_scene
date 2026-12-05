uniform sampler2D input_color;
uniform sampler2D strand_color;
uniform sampler2D strand_optical_depth;
#ifdef STRAND_LAYERS
uniform sampler2D rear_strand_color;
#endif

in vec2 v_uv;
layout(location = 0) out vec4 frag_color;
#ifdef STRAND_TEMPORAL
uniform sampler2D strand_motion_depth;
uniform sampler2D prior_strand_metadata;
uniform StrandTemporalResolveInfo {
  vec4 parameters; // x: shared depth origin, y: has preceding strand pass
} strand_info;
layout(location = 1) out vec4 strand_metadata;
#endif

void main() {
  vec4 behind = texture(input_color, v_uv);
  vec4 strands = texture(strand_color, v_uv);
  vec2 optical = texture(strand_optical_depth, v_uv).rg;
  float transmittance = exp(-max(0.0, optical.r));
  vec3 radiance = strands.rgb / max(strands.a, 1e-6);
#ifdef STRAND_LAYERS
  vec4 rear = texture(rear_strand_color, v_uv);
  float rear_transmittance = exp(-max(0.0, optical.g));
  vec3 rear_radiance = rear.rgb / max(rear.a, 1e-6);
  behind = vec4(rear_radiance, 1.0) * (1.0 - rear_transmittance) +
           behind * rear_transmittance;
#endif
  frag_color = vec4(radiance, 1.0) * (1.0 - transmittance) + behind * transmittance;
#ifdef STRAND_TEMPORAL
  vec4 moments = texture(strand_motion_depth, v_uv);
  float coverage = 1.0 - transmittance;
  float weight = optical.g;
#ifdef STRAND_LAYERS
  // Only front fibers vote for motion. Discard history where the rear
  // dominates instead of reprojecting it with an unrelated front velocity.
  weight = strands.a;
  float total_coverage = 1.0 - transmittance * rear_transmittance;
  float support = total_coverage;
  bool front_dominates = coverage >= 0.5 * total_coverage;
#else
  float total_coverage = coverage;
  float support = weight;
  bool front_dominates = true;
#endif
  float depth = strand_info.parameters.x + moments.z / max(weight, 1e-6);
  bool valid = front_dominates && moments.w > weight * 0.75;
  strand_metadata = support > 1e-6
      ? vec4(moments.xy / max(moments.w, 1e-6), depth,
             valid ? total_coverage : -total_coverage)
      : vec4(0.0);
  if (strand_info.parameters.y > 0.5) {
    vec4 prior = texture(prior_strand_metadata, v_uv);
    if (abs(prior.w) > 0.01 &&
        (abs(strand_metadata.w) < 0.01 ||
         (prior.z < strand_metadata.z && abs(prior.w) >= 0.08))) {
      strand_metadata = prior;
    }
  }
#endif
}
