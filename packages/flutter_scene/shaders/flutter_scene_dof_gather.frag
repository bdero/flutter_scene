// Depth-of-field gather at half resolution, scatter-as-gather over a
// precomputed unit-disc kernel (Vogel spiral, optionally warped to the
// aperture polygon on the CPU, so bokeh shape costs nothing here). Each
// sample contributes where its own CoC disc covers this pixel
// (saturate((sampleCoC - dist) * 0.5 + 0.5)), with two occlusion guards: a
// sample behind the center cannot spread past twice the center's blur, and
// in-focus samples never bleed into the fields (their CoC is exactly 0).
// Outputs the blurred color plus a coverage alpha the composite blends by.

precision highp float;

uniform sampler2D coc_color;   // half res, signed CoC in alpha
uniform sampler2D coc_quarter; // quarter res energy-conserving mip, min CoC in alpha
uniform sampler2D near_coc;    // dilated near-field CoC (r) and its reach (g)

uniform GatherInfo {
  // x: tap vec4 count in use   yz: half-res texel size   w: > 0.5 backgroundOnly
  vec4 params0;
  // x: highlightBoost (>= 0)   y: highlightThreshold   zw: unused
  vec4 params1;
  // Unit-disc tap positions, two vec2 taps per vec4.
  vec4 taps[24];
}
gather_info;

in vec2 v_uv;

out vec4 frag_color;

float HighlightWeight(vec3 rgb) {
  float boost = gather_info.params1.x;
  if (boost <= 0.0) return 1.0;
  float luma = dot(rgb, vec3(0.2126, 0.7152, 0.0722));
  return 1.0 + boost * max(luma - gather_info.params1.y, 0.0);
}

void main() {
  vec4 center = texture(coc_color, v_uv);
  bool bgOnly = gather_info.params0.w > 0.5;
  float nearC = bgOnly ? 0.0 : texture(near_coc, v_uv).r;
  float ownNear = bgOnly ? 0.0 : max(-center.a, 0.0);
  float farC = max(center.a, 0.0);
  float radius = max(nearC, farC);
  // Keep one exit from main. Some GLES translators fail this shader when main
  // returns before the dynamic gather loop.
  if (radius < 0.25) {
    frag_color = vec4(0.0);
  } else {
    vec2 texel = gather_info.params0.yz;
    int pairs = int(gather_info.params0.x);
    float totalTaps = max(float(pairs * 2), 1.0);
    float farLimit = max(farC, 1.0) * 2.0;

    // Static screen-space interleaved gradient noise breaks up coherent spiral
    // rings across neighboring pixels without flickering or distorting
    // polygonal aperture shapes.
    float ign = fract(
        52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    float invRootTaps = inversesqrt(totalTaps);
    float jitterAngle = (ign - 0.5) * 0.45 * invRootTaps;
    float ca = cos(jitterAngle);
    float sa = sin(jitterAngle);
    mat2 jitterRot = mat2(ca, -sa, sa, ca);
    float radialScale = clamp(1.0 - ign * 0.85 * invRootTaps, 0.75, 1.0);

    // Separate far and near fields so blurred foreground silhouettes feather
    // smoothly over the background instead of saturating to opaque coverage.
    // Weight each sample by its inverse CoC area (1 / max(coc, 1)^2) so tighter
    // defocused highlights keep their physical radiance density against wider
    // background blur; at uniform depth the factor cancels identically.
    float centerHw = HighlightWeight(center.rgb);
    float farSeed = (center.a >= 0.0 && (!bgOnly || center.a >= 0.5))
        ? centerHw / max(center.a * center.a, 1.0)
        : 0.0;
    vec3 farAccum = center.rgb * farSeed;
    float farWeight = farSeed;

    float ownNearPresence = smoothstep(0.25, 1.5, ownNear);
    float nearSeed = ownNearPresence * centerHw / max(ownNear * ownNear, 1.0);
    vec3 nearAccum = center.rgb * nearSeed;
    float nearWeight = nearSeed;
    float nearCoverageSum = 0.0;
    float nearBoostedCoverageSum = 0.0;
    vec3 behindAccum = vec3(0.0);
    float behindWeight = 0.0;

    // Blend in the quarter-res energy-conserving mip as tap spacing grows past
    // 1 half-res texel so sub-pixel specular glints and small highlights stay
    // solid circular bokeh discs instead of breaking into sparse tap stars.
    float tapSpacing = radius * 1.77245385 * invRootTaps;
    float mipBlend = smoothstep(1.0, 2.0, tapSpacing);

    for (int i = 0; i < 24; i++) {
      if (i >= pairs) break;
      vec4 pair = gather_info.taps[i];
      for (int j = 0; j < 2; j++) {
        vec2 rawK = (j == 0) ? pair.xy : pair.zw;
        vec2 k = (jitterRot * rawK) * radialScale;
        float dist = length(k) * radius;
        vec2 uv = v_uv + k * radius * texel;
        vec4 s0 = texture(coc_color, uv);
        vec4 s = s0;
        if (mipBlend > 0.001) {
          vec4 s1 = texture(coc_quarter, uv);
          // Blend RGB linearly across mips; never mix signed CoC across the
          // near/far sign boundary so a small near-field glint cannot flip
          // sign into the far field.
          bool sameField = (s0.a < 0.0 && s1.a < 0.0) ||
                           (s0.a >= 0.0 && s1.a >= 0.0);
          s.rgb = mix(s0.rgb, s1.rgb, mipBlend);
          s.a = sameField
              ? mix(s0.a, s1.a, mipBlend)
              : (mipBlend > 0.5 ? s1.a : s0.a);
        }
        float hw = HighlightWeight(s.rgb);

        if (!bgOnly && nearC > 0.25) {
          float sNear = max(-s.a, 0.0);
          float presence = smoothstep(0.25, 1.5, sNear);
          float nw = smoothstep(dist - 1.0, dist + 1.0, sNear) * presence;
          float invNearArea = 1.0 / max(sNear * sNear, 1.0);
          float ratio = radius / max(sNear, 1.0);
          float areaWeight = clamp(ratio * ratio, 1.0, 16.0);
          float cov = nw * areaWeight;
          nearAccum += s.rgb * (nw * hw * invNearArea);
          nearWeight += nw * hw * invNearArea;
          nearCoverageSum += cov;
          nearBoostedCoverageSum += cov * hw;

          // Collect non-foreground taps for pixels inside a defocused
          // foreground rim so the uncovered fraction of the aperture disc
          // blends smoothly with the background instead of clamping opaque.
          float bgPresence = 1.0 - presence;
          if (ownNear > 0.25 && bgPresence > 0.0) {
            behindAccum += s.rgb * bgPresence;
            behindWeight += bgPresence;
          }
        }

        if (farC > 0.25 && s.a >= 0.0 && (!bgOnly || s.a >= 0.5)) {
          float sFar = s.a > center.a ? min(s.a, farLimit) : s.a;
          float fw = clamp((sFar - dist) * 0.5 + 0.5, 0.0, 1.0) * hw /
                     max(sFar * sFar, 1.0);
          farAccum += s.rgb * fw;
          farWeight += fw;
        }
      }
    }

    vec3 farColor = farWeight > 1e-4 ? farAccum / farWeight : center.rgb;
    float farAlpha = smoothstep(0.25, 1.5, farC);

    vec3 nearColor = nearWeight > 1e-4 ? nearAccum / nearWeight : center.rgb;
    // Physical aperture coverage across foreground silhouettes. When
    // highlightBoost is active, boosted foreground highlights compete against
    // the background with the same B / (N + B - C) weighting as the far field,
    // reducing identically to C / N when boost is zero.
    float nearTapAlpha = bgOnly
        ? 0.0
        : clamp(
              nearBoostedCoverageSum /
                  max(totalTaps + (nearBoostedCoverageSum - nearCoverageSum),
                      1.0),
              0.0, 1.0);
    float behindAlpha = bgOnly
        ? 0.0
        : max(ownNearPresence - nearTapAlpha, 0.0);
    vec3 behindColor = behindWeight > 1e-4
        ? behindAccum / behindWeight
        : nearColor;
    vec3 nearLayerRgb = nearColor * nearTapAlpha + behindColor * behindAlpha;
    float nearLayerAlpha = clamp(nearTapAlpha + behindAlpha, 0.0, 1.0);

    // Premultiplied near-over-far composite; full-res composite blends the
    // remainder with the sharp scene color.
    vec3 outRgb =
        nearLayerRgb + (1.0 - nearLayerAlpha) * (farColor * farAlpha);
    float outAlpha = nearLayerAlpha + (1.0 - nearLayerAlpha) * farAlpha;
    frag_color = vec4(outRgb, outAlpha);
  }
}
