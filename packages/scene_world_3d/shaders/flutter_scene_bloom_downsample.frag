// 13-tap tent downsample used for bloom, transmission, and filtered mipmaps.
// texel_size is one source texel; karis_weight > 0.5 applies per-tap
// inverse-luminance weighting to suppress bright HDR specular outliers.
uniform BloomFilterInfo {
  vec2 texel_size;
  float scatter;
  float karis_weight;
}
filter_info;

uniform sampler2D source;

in vec2 v_uv;

out vec4 frag_color;

float KarisWeight(vec3 c) {
  vec3 safe = min(max(c, vec3(0.0)), vec3(65504.0));
  float luma = dot(safe, vec3(0.2126, 0.7152, 0.0722));
  return 1.0 / (1.0 + luma);
}

void main() {
  vec2 t = filter_info.texel_size;

  vec4 a = texture(source, v_uv + t * vec2(-2.0, -2.0));
  vec4 b = texture(source, v_uv + t * vec2(0.0, -2.0));
  vec4 c = texture(source, v_uv + t * vec2(2.0, -2.0));
  vec4 d = texture(source, v_uv + t * vec2(-2.0, 0.0));
  vec4 e = texture(source, v_uv);
  vec4 f = texture(source, v_uv + t * vec2(2.0, 0.0));
  vec4 g = texture(source, v_uv + t * vec2(-2.0, 2.0));
  vec4 h = texture(source, v_uv + t * vec2(0.0, 2.0));
  vec4 i = texture(source, v_uv + t * vec2(2.0, 2.0));
  vec4 j = texture(source, v_uv + t * vec2(-1.0, -1.0));
  vec4 k = texture(source, v_uv + t * vec2(1.0, -1.0));
  vec4 l = texture(source, v_uv + t * vec2(-1.0, 1.0));
  vec4 m = texture(source, v_uv + t * vec2(1.0, 1.0));

  if (filter_info.karis_weight > 0.5) {
    // Per-tap rather than per-group weighting, since a lone hot texel lands in
    // every 2x2 group and a group average would keep it.
    float wa = 0.03125 * KarisWeight(a.rgb);
    float wb = 0.0625 * KarisWeight(b.rgb);
    float wc = 0.03125 * KarisWeight(c.rgb);
    float wd = 0.0625 * KarisWeight(d.rgb);
    float we = 0.125 * KarisWeight(e.rgb);
    float wf = 0.0625 * KarisWeight(f.rgb);
    float wg = 0.03125 * KarisWeight(g.rgb);
    float wh = 0.0625 * KarisWeight(h.rgb);
    float wi = 0.03125 * KarisWeight(i.rgb);
    float wj = 0.125 * KarisWeight(j.rgb);
    float wk = 0.125 * KarisWeight(k.rgb);
    float wl = 0.125 * KarisWeight(l.rgb);
    float wm = 0.125 * KarisWeight(m.rgb);

    vec4 sum = a * wa + b * wb + c * wc + d * wd + e * we + f * wf + g * wg +
               h * wh + i * wi + j * wj + k * wk + l * wl + m * wm;
    float w_sum = max(
        wa + wb + wc + wd + we + wf + wg + wh + wi + wj + wk + wl + wm, 1e-6);
    frag_color = sum / w_sum;
  } else {
    vec4 result = e * 0.125;
    result += (a + c + g + i) * 0.03125;
    result += (b + d + f + h) * 0.0625;
    result += (j + k + l + m) * 0.125;
    frag_color = result;
  }
}
