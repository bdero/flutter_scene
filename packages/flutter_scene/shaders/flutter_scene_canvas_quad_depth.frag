// The camera depth prepass for 2D canvas quad records in a cutout world
// layer (see flutter_scene_linear_depth_normal.frag): cut out exactly as the
// color draw is, then writes planar view depth in red and the layer's normal
// and roughness in the rest, which a depth-only target drops.

precision highp float;

#define CANVAS_QUAD_CUTOUT
#include <canvas_quad.glsl>

in float v_view_depth;

out vec4 frag_color;

void main() {
  CanvasQuadCutout(CanvasQuadColor());
  frag_color = vec4(v_view_depth, cutout_info.cutout.yzw);
}
