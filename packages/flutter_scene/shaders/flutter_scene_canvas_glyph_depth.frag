// The depth prepass for 2D canvas curve-lane glyph records in a cut out world
// layer (canvas_output.glsl).

precision highp float;

#include <canvas_glyph.glsl>

#define CANVAS_KIND_COLOR CanvasGlyphColor
#define CANVAS_OUTPUT_DEPTH
#include <canvas_output.glsl>
