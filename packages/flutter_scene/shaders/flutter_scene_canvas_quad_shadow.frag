// The shadow pass for 2D canvas quad records in a cut out world layer (see
// flutter_scene_depth_only.frag): cut out exactly as the color draw is, then
// writes the light-space depth.

precision highp float;

#define CANVAS_QUAD_CUTOUT
#include <canvas_quad.glsl>

out vec4 frag_color;

void main() {
  CanvasQuadCutout(CanvasQuadColor());
  frag_color = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0);
}
