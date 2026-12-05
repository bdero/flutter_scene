uniform sampler2D input_color;
uniform sampler2D strand_color;
uniform sampler2D strand_optical_depth;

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
  frag_color = vec4(radiance, 1.0) * (1.0 - transmittance) + behind * transmittance;
#ifdef STRAND_TEMPORAL
  vec4 moments = texture(strand_motion_depth, v_uv);
  float coverage = 1.0 - transmittance;
  float inv_weight = 1.0 / max(optical.g, 1e-6);
  float depth = strand_info.parameters.x + moments.z * inv_weight;
  bool valid = moments.w > optical.g * 0.75;
  strand_metadata = optical.g > 1e-6
      ? vec4(moments.xy / max(moments.w, 1e-6), depth, valid ? coverage : -coverage)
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
