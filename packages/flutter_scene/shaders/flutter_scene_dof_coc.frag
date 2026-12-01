// Depth-of-field setup pass, run into a half-resolution target: downsamples
// the linear HDR scene color and computes the signed circle-of-confusion
// radius (in half-res pixels) from the camera's linear depth. Negative CoC is
// the near field (in front of focus), positive the far field; |coc| < 1 px is
// snapped to exactly 0 so in-focus pixels can be skipped downstream.

precision highp float;

uniform sampler2D scene_color;
uniform sampler2D linear_depth;
uniform sampler2D exposure_factor;

uniform CocInfo {
  // x: CoC scale K, half-res pixels per unit of (1 - S/d)
  // y: focus distance S (world units)
  // z: max foreground CoC radius (px)   w: max background CoC radius (px)
  vec4 params0;
  // xy: source texel size   z: 1 for an orthographic camera   w: unused
  vec4 params1;
  // x: focusNear   y: focusFar   z: 1 for backgroundOnly
  // w: > 0.5 mip-downsample an existing (rgb, signedCoc) target instead of
  //    computing CoC from linear_depth
  vec4 params2;
  // x: highlightBoost (>= 0)   y: highlightThreshold   z: view exposure   w: unused
  vec4 params3;
}
coc_info;

in vec2 v_uv;

out vec4 frag_color;

// Karis luminance weighting suppresses single-pixel HDR firefly flicker during
// full-to-half downsampling using exposure-scaled luma; highlightBoost applies
// once in the gather pass.
float KarisWeight(vec3 rgb, float exposure) {
  float luma = dot(rgb * exposure, vec3(0.2126, 0.7152, 0.0722));
  return 1.0 / (1.0 + max(luma, 0.0));
}

float CocAt(float depth) {
  float focus = clamp(depth, coc_info.params2.x, coc_info.params2.y);
  // An orthographic camera has no eye to divide by, so it takes the thin-lens
  // term's first-order form around the focus range, (d - S) / S.
  float coc = coc_info.params1.z > 0.5
      ? coc_info.params0.x * (depth - focus) / max(focus, 1e-4)
      : coc_info.params0.x * (1.0 - focus / max(depth, 1e-4));
  if (coc_info.params2.z > 0.5) {
    coc = max(coc, 0.0);
  }
  coc = clamp(coc, -coc_info.params0.z, coc_info.params0.w);
  return abs(coc) < 0.05 ? 0.0 : coc;
}

void main() {
  vec2 t = coc_info.params1.xy * 0.5;
  bool downsampleMip = coc_info.params2.w > 0.5;
  float base_exposure = coc_info.params3.z > 0.0 ? coc_info.params3.z : 1.0;
  float exposure = base_exposure * texture(exposure_factor, vec2(0.5)).r;
  // Apply exposure-scaled Karis weighting only on full-to-half downsampling
  // to suppress single-pixel firefly flicker; the half-to-quarter mip uses a
  // linear 2x2 average so wide bokeh gathers preserve highlight energy. CoC
  // always takes the most-foreground sample so near blur wins silhouettes.
  vec3 color = vec3(0.0);
  float weight = 0.0;
  float coc = 1e9;
  for (int i = 0; i < 4; i++) {
    vec2 o = vec2((i == 1 || i == 3) ? t.x : -t.x, (i < 2) ? -t.y : t.y);
    vec3 c;
    if (downsampleMip) {
      vec4 s = texture(scene_color, v_uv + o);
      c = min(max(s.rgb, vec3(0.0)), vec3(65504.0));
      coc = min(coc, s.a);
    } else {
      // Clamp to a finite HDR ceiling so NaN/Inf pixels cannot poison the
      // gather into a bokeh-sized black disc. Floor first so NaN maps to 0.
      c = min(max(texture(scene_color, v_uv + o).rgb, vec3(0.0)), vec3(65504.0));
      coc = min(coc, CocAt(texture(linear_depth, v_uv + o).r));
    }
    float w = downsampleMip ? 1.0 : KarisWeight(c, exposure);
    color += c * w;
    weight += w;
  }
  frag_color = vec4(color / max(weight, 1e-4), coc);
}
