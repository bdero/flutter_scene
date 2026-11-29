// Shades 2D canvas quad records in a scene-referred layer: the color a
// display-referred layer would draw, decoded to linear light, so the layer
// takes exposure, bloom and tone mapping with the 3D content. A color above
// 1 decodes past 1, into HDR.

precision highp float;

#include <canvas_quad.glsl>

out vec4 frag_color;

vec3 SrgbToLinear(vec3 c) {
  return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)),
             greaterThan(c, vec3(0.04045)));
}

void main() {
  vec4 color = CanvasQuadColor();
  vec3 straight = color.a > 0.0 ? color.rgb / color.a : vec3(0.0);
  frag_color = vec4(SrgbToLinear(straight) * color.a, color.a);
}
