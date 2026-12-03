// Motion vectors for 2D canvas shape records in a cut out world
// layer (canvas_output.glsl).

precision highp float;

#include <canvas_shape.glsl>

#define CANVAS_KIND_COLOR CanvasShapeColor
#define CANVAS_OUTPUT_VELOCITY
#include <canvas_output.glsl>
