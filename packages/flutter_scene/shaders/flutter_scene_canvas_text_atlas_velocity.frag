// Motion vectors for 2D canvas atlas-lane glyph quads in a cut out world
// layer (canvas_output.glsl).

precision highp float;

#include <canvas_text_atlas.glsl>

#define CANVAS_KIND_COLOR CanvasTextAtlasColor
#define CANVAS_OUTPUT_VELOCITY
#include <canvas_output.glsl>
