uniform CoatVisibilityInfo {
  highp mat4 model_to_clip;
  highp mat4 model_to_world;
  highp vec4 eye_ortho;
  highp vec4 forward_scale;
  highp vec4 resolution;
  highp vec4 light;
} coat;
uniform sampler2D scene_depth;
in highp vec4 sample_info;
out vec4 frag_color;

void main() {
  vec2 uv = gl_FragCoord.xy / coat.resolution.xy;
  float opaque = texture(scene_depth, uv).r;
  if (opaque > 0.0 && sample_info.x > opaque + 0.0015) discard;
  float width_filter = 1.0 - smoothstep(0.48, 1.0, abs(sample_info.z));
  float coverage = sample_info.y * width_filter;
  frag_color = vec4(coverage, coverage * sample_info.w, 0.0, 0.0);
}
