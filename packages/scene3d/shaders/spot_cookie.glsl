// A spot light's procedural cookie, shared by the lit shaders and the god
// rays march so fog and surfaces show the same pattern.

#ifndef FLUTTER_SCENE_SPOT_COOKIE_GLSL
#define FLUTTER_SCENE_SPOT_COOKIE_GLSL

// The cookie's transmittance at [uv] of the spot's projection, from its
// packed params [c] (pattern, scale, rotation, strength).
float SpotCookieMask(highp vec4 c, highp vec2 uv) {
  vec2 centered = (uv - vec2(0.5)) * max(c.y, 0.01);
  float ca = cos(c.z);
  float sa = sin(c.z);
  vec2 p = vec2(centered.x * ca - centered.y * sa,
                centered.x * sa + centered.y * ca) + vec2(0.5);
  float mask = 1.0;
  int pattern = int(c.x + 0.5);
  if (pattern == 1) {
    // Grid: square light panes separated by dark mullions.
    vec2 f = abs(fract(p * 4.0) - vec2(0.5));
    float bar = max(smoothstep(0.38, 0.42, f.x), smoothstep(0.38, 0.42, f.y));
    mask = 1.0 - bar;
  } else if (pattern == 2) {
    // Venetian blinds: parallel horizontal slats.
    float f = abs(fract(p.y * 8.0) - 0.5);
    mask = 1.0 - smoothstep(0.28, 0.34, f);
  } else if (pattern == 3) {
    // Concentric radial rings.
    float r = length(p - vec2(0.5)) * 10.0;
    mask = smoothstep(-0.1, 0.1, sin(r * 6.2831853));
  } else if (pattern == 4) {
    // Four-pane architectural window frame with outer border.
    vec2 edge = abs(p - vec2(0.5));
    float border =
        max(smoothstep(0.42, 0.45, edge.x), smoothstep(0.42, 0.45, edge.y));
    float cross_bar = 1.0 - min(smoothstep(0.03, 0.05, edge.x),
                                smoothstep(0.03, 0.05, edge.y));
    mask = (1.0 - border) * (1.0 - cross_bar);
  }
  return mix(1.0, clamp(mask, 0.0, 1.0), clamp(c.w, 0.0, 1.0));
}

#endif
