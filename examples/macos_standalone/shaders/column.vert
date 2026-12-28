layout(std430, binding = 0) readonly buffer Visible { vec4 data[]; } visible;
#define COLUMN_DATA visible.data[gl_InstanceIndex]
#include "column.glsl"
