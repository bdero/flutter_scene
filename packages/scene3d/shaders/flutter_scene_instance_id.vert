// Vertex pulling for the fixed, twenty-float world transform + tint layout.
// The legacy GL variants cannot bind storage buffers or run GPU culling.
#if !defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_TARGET_OPENGL)
#define FLUTTER_SCENE_INSTANCE_ID
#endif
#include <material_vertex.glsl>
#include <flutter_scene_unskinned_body.glsl>
