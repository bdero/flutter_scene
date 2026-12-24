// Resolve pass: reads the linear HDR scene color (with premultiplied
// alpha) and produces the display-referred swapchain image. In order it
// applies chromatic aberration (at sample time), exposure, color grading,
// a tone mapping operator, display encoding, then vignette and film grain.
// Each effect is gated by a flag, so a disabled effect leaves the image
// unchanged.
//
// FLUTTER_SCENE_RESOLVE_PLAIN compiles the effects out for a frame that has
// none on, since a GPU with few registers pays for their code even when no
// branch takes it. It keeps exposure, the tone mapping operators, display
// encoding, transparency and added light. ResolvePass picks the entry from the
// same flags (see resolveInfoHasEffects), so a new effect needs its flag there.
uniform ResolveInfo {
  float exposure;
  // 0 = PBR Neutral, 1 = ACES, 2 = Reinhard, 3 = linear, 4 = AgX.
  float tone_mapping_mode;
  // 1.0 -> flip V when sampling scene_color. The scene color is a
  // render-to-texture target, and its sampled Y orientation differs by
  // backend (the OpenGL ES backend's FBO is bottom-up); the Dart side
  // sets this so the resolved image is upright everywhere. Flutter GPU
  // exposes no way to do this in the shader (no backend macro).
  float flip_y;
  // 1.0 -> apply the color grading controls below.
  float grading_enabled;

  float brightness;
  float contrast;
  float saturation;
  float temperature;

  float tint;
  float _pad0;
  float _pad1;
  float _pad2;

  // Only the xyz channels are used; w is padding.
  vec4 lift;
  vec4 gamma;
  vec4 gain;

  float chromatic_aberration_enabled;
  float chromatic_aberration_intensity;
  float time;
  float _pad3;

  float vignette_enabled;
  float vignette_intensity;
  float vignette_radius;
  float vignette_smoothness;

  float grain_enabled;
  float grain_intensity;
  float dither_enabled;
  // 1.0 when additive light lives in additive_color instead of scene_color
  // (Scene.separateAdditiveLayer).
  float separate_additive;

  float bloom_enabled;
  float bloom_intensity;
  // Surface debug view. x: 1 when a view is active, so its display-referred
  // pixels copy through untouched (no exposure, tone mapping, or display
  // encoding). y: the split as a fraction of the width, negative for the
  // whole viewport; pixels at or right of it are the view.
  float debug_view_active;
  float debug_view_split;

  vec4 agx_params;

  // x: grading-LUT blend, 0 disables. y: the cube edge length (the strip
  // texture is y*y wide and y tall). zw: reserved.
  vec4 lut_params;

  // xyz: CPU-computed Bradford/LMS white balance gain, w: vibrance.
  vec4 white_balance_vibrance;
  // x: contrast pivot, y: working space (0 linear, 1 log, 2 display sRGB),
  // z: split toning balance, w: split toning strength.
  vec4 grading_space_pivot;
  // xyz: shadows tint, w: shadowsStart.
  vec4 smh_shadows;
  // xyz: midtones tint, w: shadowsEnd.
  vec4 smh_midtones;
  // xyz: highlights tint, w: highlightsStart.
  vec4 smh_highlights;
  // xyz: split toning shadows RGB, w: highlightsEnd.
  vec4 split_shadows;
  // xyz: split toning highlights RGB, w: reserved.
  vec4 split_highlights;
  // xy: vignette center, z: vignette roundness, w: reserved.
  vec4 vignette_extra;
  // xyz: vignette linear RGB tint, w: reserved.
  vec4 vignette_color;
}
resolve_info;

uniform sampler2D scene_color;
uniform sampler2D additive_color;
#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
uniform sampler2D bloom_color;
#endif
// 1x1 auto exposure correction factor in r, produced by the adaptation
// pass. A white placeholder (factor 1.0) fills the slot when auto exposure
// is disabled.
uniform sampler2D exposure_factor;

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
// The grading LUT strip: the cube's blue slices side by side, red along x
// inside a slice, green along y.
uniform sampler2D grading_lut;
#endif

in vec2 v_uv;

out vec4 frag_color;

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
// Magnifies the coarse bloom texture with a cubic B-spline built from four
// bilinear taps. Plain bilinear shows each bloom texel as a square blob.
vec3 SampleBloom(vec2 uv) {
  vec2 size = vec2(textureSize(bloom_color, 0));
  vec2 p = uv * size - 0.5;
  vec2 i = floor(p);
  vec2 f = p - i;
  vec2 f2 = f * f;
  vec2 f3 = f2 * f;
  vec2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0;
  vec2 w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
  vec2 w2 = (1.0 + 3.0 * f + 3.0 * f2 - 3.0 * f3) / 6.0;
  vec2 w3 = f3 / 6.0;
  vec2 g0 = w0 + w1;
  vec2 g1 = w2 + w3;
  vec2 c0 = (i - 0.5 + w1 / g0) / size;
  vec2 c1 = (i + 1.5 + w3 / g1) / size;
  return g0.y * (g0.x * texture(bloom_color, vec2(c0.x, c0.y)).rgb +
                 g1.x * texture(bloom_color, vec2(c1.x, c0.y)).rgb) +
         g1.y * (g0.x * texture(bloom_color, vec2(c0.x, c1.y)).rgb +
                 g1.x * texture(bloom_color, vec2(c1.x, c1.y)).rgb);
}

#endif

#include <tone_mapping.glsl>

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
// Samples the grading cube stored as a strip, lerping the two blue slices
// spanning the input's blue coordinate.
vec3 ApplyGradingLut(vec3 c, float size) {
  vec3 scaled = clamp(c, 0.0, 1.0) * (size - 1.0);
  float slice0 = floor(scaled.z);
  float slice1 = min(slice0 + 1.0, size - 1.0);
  vec2 texel = vec2(1.0 / (size * size), 1.0 / size);
  vec2 base = vec2(scaled.x + 0.5, scaled.y + 0.5);
  vec3 tap0 =
      texture(grading_lut, (base + vec2(slice0 * size, 0.0)) * texel).rgb;
  vec3 tap1 =
      texture(grading_lut, (base + vec2(slice1 * size, 0.0)) * texel).rgb;
  return mix(tap0, tap1, scaled.z - slice0);
}

#endif

vec3 LinearToSRGB(vec3 color) {
  return mix(color * 12.92,
             1.055 * pow(max(color, vec3(0.0031308)), vec3(1.0 / 2.4)) - 0.055,
             step(0.0031308, color));
}

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
// Color grading on the exposed linear HDR color, before tone mapping.
// Neutral defaults leave the color unchanged.
vec3 ApplyColorGrading(vec3 color) {
  // Luminance-normalized Bradford/LMS white balance (computed on CPU).
  color *= resolve_info.white_balance_vibrance.rgb;

  // Brightness.
  color *= resolve_info.brightness;

  // Lift, gamma, gain (shadows, midtones, highlights).
  color = resolve_info.gain.rgb *
          (color + resolve_info.lift.rgb * (1.0 - color));
  color = pow(max(color, vec3(0.0)),
              1.0 / max(resolve_info.gamma.rgb, vec3(1e-4)));

  // Shadows / midtones / highlights luminance-range weighting. Renormalize so
  // overlapping shadow and highlight ranges keep neutral total weight.
  float band_luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
  float s_weight = 1.0 - smoothstep(
      resolve_info.smh_shadows.w,
      max(resolve_info.smh_midtones.w, resolve_info.smh_shadows.w + 1e-4),
      band_luma);
  float h_weight = smoothstep(
      resolve_info.smh_highlights.w,
      max(resolve_info.split_shadows.w, resolve_info.smh_highlights.w + 1e-4),
      band_luma);
  float m_weight = max(1.0 - s_weight - h_weight, 0.0);
  float band_weight_sum = max(s_weight + m_weight + h_weight, 1e-5);
  color *= (resolve_info.smh_shadows.rgb * s_weight +
            resolve_info.smh_midtones.rgb * m_weight +
            resolve_info.smh_highlights.rgb * h_weight) /
           band_weight_sum;

  // Contrast around contrast_pivot in linear/sRGB or log working space.
  float pivot = resolve_info.grading_space_pivot.x;
  if (resolve_info.grading_space_pivot.y > 0.5 &&
      resolve_info.grading_space_pivot.y < 1.5) {
    vec3 positive = step(vec3(1e-7), color);
    vec3 safe_base = max(color, vec3(1e-7)) / pivot;
    float exp_c = max(resolve_info.contrast, 1e-4);
    color = positive * (pow(safe_base, vec3(exp_c)) * pivot);
  } else {
    color = (color - pivot) * resolve_info.contrast + pivot;
    color = max(color, vec3(0.0));
  }

  // Vibrance (adaptive saturation boosting less-saturated colors more).
  float vibrance = resolve_info.white_balance_vibrance.w;
  if (abs(vibrance) > 1e-4) {
    float max_c = max(color.r, max(color.g, color.b));
    float min_c = min(color.r, min(color.g, color.b));
    float sat = (max_c > 1e-5) ? (max_c - min_c) / max_c : 0.0;
    float v_luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
    color = mix(vec3(v_luma), color, 1.0 + vibrance * (1.0 - sat));
  }

  // Saturation.
  float luma = dot(color, vec3(0.2126, 0.7152, 0.0722));
  color = max(mix(vec3(luma), color, resolve_info.saturation), vec3(0.0));

  return color;
}

// Chroma-only post-tonemap split toning that preserves pixel luminance.
vec3 ApplySplitToning(vec3 mapped) {
  float strength = resolve_info.grading_space_pivot.w;
  float luma = dot(mapped, vec3(0.2126, 0.7152, 0.0722));
  float t = clamp(luma + resolve_info.grading_space_pivot.z * 0.5, 0.0, 1.0);
  vec3 tint = mix(resolve_info.split_shadows.rgb,
                  resolve_info.split_highlights.rgb, t);
  // Soft-light style chroma shift around neutral 0.5.
  vec3 shifted = clamp(mapped + (tint - 0.5) * 2.0 * mapped * (1.0 - mapped),
                       vec3(0.0), vec3(1.0));
  // Restore original luminance so split toning affects chroma only.
  float shifted_luma = dot(shifted, vec3(0.2126, 0.7152, 0.0722));
  if (shifted_luma > 1e-5) {
    shifted *= luma / shifted_luma;
  }
  return mix(mapped, clamp(shifted, vec3(0.0), vec3(1.0)), strength);
}

#endif

// Un-premultiplies a sampled premultiplied-alpha color.
vec3 Unpremultiply(vec4 c) { return c.a > 0.0 ? c.rgb / c.a : vec3(0.0); }

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
// Value noise for film grain. Mixing time in as a third coordinate
// re-randomizes every pixel each frame, rather than sliding one fixed
// noise field across the screen.
float GrainNoise(vec3 p) {
  p = fract(p * 0.1031);
  p += dot(p, p.yzx + 33.33);
  return fract((p.x + p.y) * p.z);
}

#endif

// Alpha below which a pixel's color counts as light added over the content
// behind the scene rather than as a surface covering it. Additive draws and
// bloom leave light at zero alpha, which coverage alone cannot carry.
// TODO(additive-coverage): additive light over a pixel covered above this
// floor (fire inside a faint smoke sprite) folds into the surface and caps at
// its alpha. Scene.separateAdditiveLayer routes additive draws into
// additive_color and uses the resolved branch below to keep that light
// separate.
const float kCoverageFloor = 1.0 / 64.0;
// Alpha at or above which a pixel hides everything behind the scene.
const float kOpaque = 0.999;

// Exposed linear HDR color to display-encoded color: grading, tone mapping,
// vignette, optional film grain, sRGB encoding, then the grading LUT.
vec3 Display(vec3 color, float exposure, bool grain) {
  color *= exposure;
#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
  if (resolve_info.grading_enabled > 0.5 &&
      resolve_info.grading_space_pivot.y < 1.5) {
    color = ApplyColorGrading(color);
  }
#endif

  vec3 mapped;
  if (resolve_info.tone_mapping_mode < 0.5) {
    mapped = PBRNeutralToneMapping(color);
  } else if (resolve_info.tone_mapping_mode < 1.5) {
    mapped = ACESFilmicToneMapping(color, 1.0);
  } else if (resolve_info.tone_mapping_mode < 2.5) {
    mapped = ReinhardToneMapping(color);
  } else if (resolve_info.tone_mapping_mode < 3.5) {
    mapped = clamp(color, 0.0, 1.0);
  } else {
    mapped = AgXToneMapping(color, resolve_info.agx_params);
  }

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
  // Post-tonemap chroma-only split toning.
  if (resolve_info.grading_enabled > 0.5 &&
      resolve_info.grading_space_pivot.w > 0.0) {
    mapped = ApplySplitToning(mapped);
  }

  // Vignette: darken or tint toward the edges of the screen.
  if (resolve_info.vignette_enabled > 0.5) {
    vec2 d = abs((v_uv - resolve_info.vignette_extra.xy) * 2.0);
    float roundness = resolve_info.vignette_extra.z;
    float p = mix(6.0, 2.0, roundness);
    float dist = roundness > 0.999
        ? length(d)
        : pow(pow(d.x, p) + pow(d.y, p), 1.0 / p);
    float falloff = smoothstep(
        resolve_info.vignette_radius,
        resolve_info.vignette_radius + resolve_info.vignette_smoothness,
        dist);
    mapped = mix(mapped, resolve_info.vignette_color.rgb,
                 falloff * resolve_info.vignette_intensity);
  }

  // Film grain: animated per-pixel noise.
  if (grain && resolve_info.grain_enabled > 0.5) {
    float n =
        GrainNoise(vec3(gl_FragCoord.xy, resolve_info.time * 60.0)) - 0.5;
    mapped = max(mapped + n * resolve_info.grain_intensity, vec3(0.0));
  }
#endif

  // The swapchain texture is a plain UNorm render target, so encode the
  // resolved linear color before handing it to Texture.asImage().
  mapped = LinearToSRGB(mapped);

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
  // Display-referred sRGB grading after tone mapping and sRGB encoding.
  if (resolve_info.grading_enabled > 0.5 &&
      resolve_info.grading_space_pivot.y > 1.5) {
    mapped = clamp(ApplyColorGrading(mapped), vec3(0.0), vec3(1.0));
  }

  // Film-look LUT on the display-encoded color, matching how grading tools
  // author display-referred .cube looks.
  if (resolve_info.lut_params.x > 0.0) {
    vec3 graded = ApplyGradingLut(mapped, resolve_info.lut_params.y);
    mapped = mix(mapped, graded, resolve_info.lut_params.x);
  }
#endif
  return mapped;
}

void main() {
  vec2 uv = resolve_info.flip_y > 0.5 ? vec2(v_uv.x, 1.0 - v_uv.y) : v_uv;

#ifdef FLUTTER_SCENE_RESOLVE_PLAIN
  const bool debug_pixel = false;
#else
  // A surface debug view wrote display-referred pixels; hand them through so
  // the value on screen is the value the material saw. Left of a split the
  // lit half still resolves normally.
  bool debug_pixel = resolve_info.debug_view_active > 0.5 &&
                     (resolve_info.debug_view_split < 0.0 ||
                      v_uv.x >= resolve_info.debug_view_split);
#endif
  // An early return here would make ANGLE wrap all of main in a [loop]
  // do/while, which the D3D shader compiler overflows its stack on once the
  // grading code is inlined, so the lit path sits in the else branch.
  if (debug_pixel) {
    // Debug surfaces wrote opaque display-referred color; where nothing drew
    // the target is still clear, and that transparency must survive so the
    // widget behind the scene shows through as it does for the lit image.
    frag_color = texture(scene_color, uv);
  } else if (resolve_info.separate_additive > 0.5) {
    // Additive draws live in additive_color, separate from the surface color
    // and coverage in scene_color. Bloom sampled both sources.
    vec4 hdr = texture(scene_color, uv);
    float alpha = hdr.a;
    vec3 surface;
    vec3 additive;
#ifdef FLUTTER_SCENE_RESOLVE_PLAIN
    surface = Unpremultiply(hdr);
    additive = texture(additive_color, uv).rgb;
#else
    if (resolve_info.chromatic_aberration_enabled > 0.5) {
      vec2 offset =
          (uv - 0.5) * resolve_info.chromatic_aberration_intensity * 0.04;
      vec4 red = texture(scene_color, uv + offset);
      vec4 blue = texture(scene_color, uv - offset);
      surface = vec3(Unpremultiply(red).r, Unpremultiply(hdr).g,
                     Unpremultiply(blue).b);
      vec3 add_center = texture(additive_color, uv).rgb;
      additive = vec3(texture(additive_color, uv + offset).r, add_center.g,
                      texture(additive_color, uv - offset).b);
    } else {
      surface = Unpremultiply(hdr);
      additive = texture(additive_color, uv).rgb;
    }
#endif

    vec3 bloom = vec3(0.0);
#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
    if (resolve_info.bloom_enabled > 0.5) {
      bloom = SampleBloom(uv) * resolve_info.bloom_intensity;
    }
#endif
    float exposure =
        resolve_info.exposure * texture(exposure_factor, vec2(0.5, 0.5)).r;
    vec3 light = additive + bloom;

    // Covered pixels shade the surface and the additive light together, so
    // opaque surfaces tone-map the sum. Partially covered pixels also resolve
    // the uncovered share as pure light, which keeps additive energy at its
    // full brightness regardless of the surface's alpha.
    vec3 resolved = alpha * Display(surface + light, exposure, true);
    if (alpha < kOpaque) {
      vec3 increment = Display(light, exposure, false);
#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
      // Grading, LUT, and colored vignette can lift black, which must not tint
      // the content behind the scene.
      if (resolve_info.grading_enabled > 0.5 ||
          resolve_info.lut_params.x > 0.0 ||
          resolve_info.vignette_enabled > 0.5) {
        increment =
            max(increment - Display(vec3(0.0), exposure, false), vec3(0.0));
      }
#endif
      resolved += (1.0 - alpha) * increment;
    }

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
    if (resolve_info.dither_enabled > 0.5 && resolve_info.grain_enabled <= 0.5) {
      float n0 = fract(
          52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
      float n1 = fract(
          52.9829189 *
          fract(dot(gl_FragCoord.xy + vec2(5.588238, 13.73215),
                    vec2(0.06711056, 0.00583715))));
      float tri = (n0 + n1 - 1.0) / 255.0;
      float ceiling = max(alpha - 1e-4, 0.0);
      vec3 interior = step(vec3(1e-4), resolved) * step(resolved, vec3(ceiling));
      resolved = clamp(resolved + tri * interior, vec3(0.0), vec3(alpha));
    }
#endif

    frag_color = vec4(resolved, alpha);
  } else {
    // Sample the scene color, both as the covering surface's color and as the
    // premultiplied light in the pixel. Chromatic aberration pulls the red and
    // blue channels from offset positions that grow toward the edges.
    vec4 hdr = texture(scene_color, uv);
    vec3 color;
    vec3 light;
    float alpha = hdr.a;
#ifdef FLUTTER_SCENE_RESOLVE_PLAIN
    color = Unpremultiply(hdr);
    light = hdr.rgb;
#else
    if (resolve_info.chromatic_aberration_enabled > 0.5) {
      vec2 offset =
          (uv - 0.5) * resolve_info.chromatic_aberration_intensity * 0.04;
      vec4 red = texture(scene_color, uv + offset);
      vec4 blue = texture(scene_color, uv - offset);
      color = vec3(Unpremultiply(red).r, Unpremultiply(hdr).g,
                   Unpremultiply(blue).b);
      light = vec3(red.r, hdr.g, blue.b);
    } else {
      color = Unpremultiply(hdr);
      light = hdr.rgb;
    }
#endif

    // Bloom is computed in HDR by BloomPass and added back here.
    vec3 bloom = vec3(0.0);
#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
    if (resolve_info.bloom_enabled > 0.5) {
      bloom = SampleBloom(uv) * resolve_info.bloom_intensity;
    }
#endif

    float exposure =
        resolve_info.exposure * texture(exposure_factor, vec2(0.5, 0.5)).r;

    // The covered part of the pixel resolves its surface color with alpha
    // weighting, so antialiased edges composite exactly. Near zero alpha the
    // color fades over to the added light below.
    float coverage = clamp(alpha / kCoverageFloor, 0.0, 1.0);
    vec3 resolved = vec3(0.0);
    if (alpha > 0.0) {
      resolved = alpha * Display(color * coverage + bloom, exposure, true);
    }

    // The uncovered part shows light added over the content behind the scene
    // (bloom, additive draws): its display-encoded increment over black,
    // which the premultiplied composite adds to that content.
    if (alpha < kOpaque) {
      vec3 added = bloom + light * ((1.0 - coverage) / (1.0 - alpha));
      if (max(added.r, max(added.g, added.b)) > 0.0) {
        vec3 increment = Display(added, exposure, false);
#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
        // Grading, LUT, and colored vignette can lift black, which must not tint
        // the content behind the scene.
        if (resolve_info.grading_enabled > 0.5 ||
            resolve_info.lut_params.x > 0.0 ||
            resolve_info.vignette_enabled > 0.5) {
          increment =
              max(increment - Display(vec3(0.0), exposure, false), vec3(0.0));
        }
#endif
        resolved += (1.0 - alpha) * increment;
      }
    }

#ifndef FLUTTER_SCENE_RESOLVE_PLAIN
    // Opt-in triangular-PDF 1-LSB dither before 8-bit UNorm output to break up
    // Mach contour banding on smooth gradients. Clamped to [0, alpha] so
    // premultiplied antialiased edges stay valid.
    if (resolve_info.dither_enabled > 0.5 && resolve_info.grain_enabled <= 0.5) {
      float n0 = fract(
          52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
      float n1 = fract(
          52.9829189 *
          fract(dot(gl_FragCoord.xy + vec2(5.588238, 13.73215),
                    vec2(0.06711056, 0.00583715))));
      float tri = (n0 + n1 - 1.0) / 255.0;
      float ceiling = max(alpha - 1e-4, 0.0);
      vec3 interior = step(vec3(1e-4), resolved) * step(resolved, vec3(ceiling));
      resolved = clamp(resolved + tri * interior, vec3(0.0), vec3(alpha));
    }
#endif

    frag_color = vec4(resolved, alpha);
  }
}
