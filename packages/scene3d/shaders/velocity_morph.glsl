// Morph targets of the current and the previous frame, for the velocity vertex
// shaders. Without FLUTTER_SCENE_MORPH_TARGETS the positions pass through.

#ifdef FLUTTER_SCENE_MORPH_TARGETS
#include <flutter_scene_morph.glsl>

// MorphInfo of the previous frame.
uniform PreviousMorphInfo {
  vec4 morph_params;
  vec4 morph_pairs[kMaxMorphTargets];
}
previous_morph_info;

vec3 PreviousMorphedPosition(vec3 base_position) {
  vec3 result = base_position;
  int count = int(previous_morph_info.morph_params.x);
  for (int i = 0; i < kMaxMorphTargets; i++) {
    if (i >= count) {
      break;
    }
    result += previous_morph_info.morph_pairs[i].y *
        MorphDelta(int(previous_morph_info.morph_pairs[i].x), gl_VertexIndex);
  }
  return result;
}
#else
#define MorphedPosition(base_position) (base_position)
#define PreviousMorphedPosition(base_position) (base_position)
#endif
