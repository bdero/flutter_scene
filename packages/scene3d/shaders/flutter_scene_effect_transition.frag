// Moves from one image to the live scene by a cross fade, a wipe along a
// direction, a circle opening from the center, or a dissolve in cells.

uniform sampler2D input_color;
uniform sampler2D from_color;

uniform PostFrameInfo {
  vec2 resolution;
  vec2 texel_size;
  float time;
  float _pad;
}
frame;

// from_tint is the premultiplied color to start from when no image is.
// params x: progress, 0 the start image to 1 the live scene. y: style (0
// fade, 1 wipe, 2 circle, 3 dissolve). z: edge softness. w: wipe angle in
// radians. source x: 1 reads from_color. y: dissolve cell size in pixels. z:
// 1 runs the order backwards.
uniform EffectInfo {
  vec4 from_tint;
  vec4 params;
  vec4 source;
}
effect;

in vec2 v_uv;
out vec4 frag_color;

float Hash(vec2 p) {
  p = fract(p * vec2(123.34, 456.21));
  p += dot(p, p + 45.32);
  return fract(p.x * p.y);
}

void main() {
  vec4 live = textureLod(input_color, v_uv, 0.0);
  vec4 start = mix(effect.from_tint, textureLod(from_color, v_uv, 0.0),
                  effect.source.x);
  float progress = clamp(effect.params.x, 0.0, 1.0);
  float soft = max(effect.params.z, 1e-4);
  float aspect = frame.resolution.x / max(frame.resolution.y, 1.0);
  // When this pixel changes over, 0 first to 1 last.
  float order = 0.5;
  if (effect.params.y > 2.5) {
    order = Hash(floor(v_uv * frame.resolution / max(effect.source.y, 1.0)));
  } else if (effect.params.y > 1.5) {
    order = length((v_uv - 0.5) * vec2(aspect, 1.0)) /
            length(vec2(aspect, 1.0) * 0.5);
  } else if (effect.params.y > 0.5) {
    vec2 direction = vec2(cos(effect.params.w), sin(effect.params.w));
    order = dot(v_uv - 0.5, direction) /
                (abs(direction.x) + abs(direction.y)) +
            0.5;
  }
  if (effect.source.z > 0.5) {
    order = 1.0 - order;
  }
  float front = progress * (1.0 + soft);
  float shown = 1.0 - smoothstep(front - soft, front, order);
  if (effect.params.y < 0.5) {
    shown = progress;
  }
  frag_color = mix(start, live, shown);
}
