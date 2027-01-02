// Brings a view rendered below the display's resolution up to it. A
// Catmull-Rom reconstruction keeps edges steeper than a linear stretch, an
// unsharp term steepens them further, and the result is held inside the range
// of the four source texels around it, so no edge rings or haloes.

uniform sampler2D input_color;

// source_size xy: the source's size in pixels. zw: one texel in UV.
// params x: sharpening strength.
uniform UpscaleInfo {
  vec4 source_size;
  vec4 params;
}
info;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  highp vec2 position = v_uv * info.source_size.xy;
  highp vec2 base = floor(position - 0.5) + 0.5;
  highp vec2 f = position - base;
  highp vec2 texel = info.source_size.zw;

  // The four texels the sample sits between.
  vec4 c00 = textureLod(input_color, base * texel, 0.0);
  vec4 c10 = textureLod(input_color, (base + vec2(1.0, 0.0)) * texel, 0.0);
  vec4 c01 = textureLod(input_color, (base + vec2(0.0, 1.0)) * texel, 0.0);
  vec4 c11 = textureLod(input_color, (base + vec2(1.0, 1.0)) * texel, 0.0);
  vec4 low = min(min(c00, c10), min(c01, c11));
  vec4 high = max(max(c00, c10), max(c01, c11));
  vec4 bilinear = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);

  // Catmull-Rom over the 4x4 neighborhood in five linear taps, the corner
  // taps left out and the rest renormalized.
  highp vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f));
  highp vec2 w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
  highp vec2 w2 = f * (0.5 + f * (2.0 - 1.5 * f));
  highp vec2 w3 = f * f * (-0.5 + 0.5 * f);
  highp vec2 w12 = w1 + w2;
  highp vec2 uv0 = (base - 1.0) * texel;
  highp vec2 uv3 = (base + 2.0) * texel;
  highp vec2 uv12 = (base + w2 / w12) * texel;
  float weight_center = w12.x * w12.y;
  float weight_left = w0.x * w12.y;
  float weight_right = w3.x * w12.y;
  float weight_up = w12.x * w0.y;
  float weight_down = w12.x * w3.y;
  vec4 cubic =
      textureLod(input_color, uv12, 0.0) * weight_center +
      textureLod(input_color, vec2(uv0.x, uv12.y), 0.0) * weight_left +
      textureLod(input_color, vec2(uv3.x, uv12.y), 0.0) * weight_right +
      textureLod(input_color, vec2(uv12.x, uv0.y), 0.0) * weight_up +
      textureLod(input_color, vec2(uv12.x, uv3.y), 0.0) * weight_down;
  cubic /= weight_center + weight_left + weight_right + weight_up + weight_down;

  vec4 sharpened = cubic + (cubic - bilinear) * info.params.x;
  frag_color = clamp(sharpened, low, high);
}
