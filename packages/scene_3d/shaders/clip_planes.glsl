#ifndef CLIP_PLANES_GLSL_
#define CLIP_PLANES_GLSL_

// User clip planes and section boxes, for the shaders that cut a surface out
// (the clip twins of the coverage pre-draw and the masked depth passes, and a
// material's own depth passes). The scene's planes, a material's own, and the
// six faces of each section box arrive as one list.

uniform ClipInfo {
  // World-space planes. A position is kept where dot(xyz, position) + w is
  // zero or more for every plane. Unused rows hold (0, 0, 0, 1).
  highp vec4 planes[24];
  // x: how many rows are set.
  highp vec4 count;
}
clip_info;

// The least signed distance from [position] to a clip plane, negative where
// the position is cut away. 1 with no planes set.
#if defined(IMPELLER_TARGET_METAL) || defined(IMPELLER_TARGET_VULKAN)
highp float ClipDistance(highp vec3 position) {
  highp float nearest = 1.0;
  int count = int(clip_info.count.x);
  for (int i = 0; i < 24; i++) {
    if (i >= count) break;
    nearest = min(nearest, dot(clip_info.planes[i].xyz, position) + clip_info.planes[i].w);
  }
  return nearest;
}
#else
// OpenGL ES misreads a uniform array indexed by a variable, so the rows are
// read by literal index there.
#define FLUTTER_SCENE_CLIP_ROW(i) \
  nearest = min(nearest, dot(clip_info.planes[i].xyz, position) + clip_info.planes[i].w);

highp float ClipDistance(highp vec3 position) {
  highp float nearest = 1.0;
  if (clip_info.count.x > 0.5) {
    FLUTTER_SCENE_CLIP_ROW(0)
    FLUTTER_SCENE_CLIP_ROW(1)
    FLUTTER_SCENE_CLIP_ROW(2)
    FLUTTER_SCENE_CLIP_ROW(3)
    FLUTTER_SCENE_CLIP_ROW(4)
    FLUTTER_SCENE_CLIP_ROW(5)
  }
  if (clip_info.count.x > 6.5) {
    FLUTTER_SCENE_CLIP_ROW(6)
    FLUTTER_SCENE_CLIP_ROW(7)
    FLUTTER_SCENE_CLIP_ROW(8)
    FLUTTER_SCENE_CLIP_ROW(9)
    FLUTTER_SCENE_CLIP_ROW(10)
    FLUTTER_SCENE_CLIP_ROW(11)
  }
  if (clip_info.count.x > 12.5) {
    FLUTTER_SCENE_CLIP_ROW(12)
    FLUTTER_SCENE_CLIP_ROW(13)
    FLUTTER_SCENE_CLIP_ROW(14)
    FLUTTER_SCENE_CLIP_ROW(15)
    FLUTTER_SCENE_CLIP_ROW(16)
    FLUTTER_SCENE_CLIP_ROW(17)
    FLUTTER_SCENE_CLIP_ROW(18)
    FLUTTER_SCENE_CLIP_ROW(19)
    FLUTTER_SCENE_CLIP_ROW(20)
    FLUTTER_SCENE_CLIP_ROW(21)
    FLUTTER_SCENE_CLIP_ROW(22)
    FLUTTER_SCENE_CLIP_ROW(23)
  }
  return nearest;
}
#endif

#endif  // CLIP_PLANES_GLSL_
