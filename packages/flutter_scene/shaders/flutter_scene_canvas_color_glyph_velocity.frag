// Motion vectors for 2D canvas color glyph records in a cut out world
// layer (canvas_output.glsl).

precision highp float;

#include <canvas_color_glyph.glsl>

#define CANVAS_KIND_COLOR CanvasColorGlyphColor
#define CANVAS_OUTPUT_VELOCITY
#include <canvas_output.glsl>
