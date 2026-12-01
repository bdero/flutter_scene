// Analytic ray-impostor intersection and clip-depth helpers for `.fmat`
// materials declaring `writes_depth_override: true`.

#ifndef FLUTTER_SCENE_IMPOSTOR_DEPTH_GLSL
#define FLUTTER_SCENE_IMPOSTOR_DEPTH_GLSL

/// Intersects a ray `(rayOrigin, rayDir)` (unit `rayDir`) with a sphere at
/// `center` of `radius`. Returns true on hit and outputs `hitPos` and outward
/// unit `hitNormal`.
bool IntersectSphereImpostor(
    highp vec3 rayOrigin,
    highp vec3 rayDir,
    highp vec3 center,
    highp float radius,
    out highp vec3 hitPos,
    out highp vec3 hitNormal) {
  highp vec3 oc = rayOrigin - center;
  highp float b = dot(oc, rayDir);
  highp float c = dot(oc, oc) - radius * radius;
  highp float disc = b * b - c;
  if (disc < 0.0) {
    hitPos = center;
    hitNormal = vec3(0.0, 1.0, 0.0);
    return false;
  }
  highp float t = -b - sqrt(disc);
  if (t < 0.0) {
    t = -b + sqrt(disc);
  }
  if (t < 0.0) {
    hitPos = center;
    hitNormal = vec3(0.0, 1.0, 0.0);
    return false;
  }
  hitPos = rayOrigin + rayDir * t;
  hitNormal = normalize(hitPos - center);
  return true;
}

/// Projects a world-space point into `[0, 1]` clip-space depth suitable for
/// assigning to `material.depth_override` (`gl_FragDepth`).
highp float WorldPosToClipDepth(highp vec3 worldPos, highp mat4 viewProjection) {
  highp vec4 clip = viewProjection * vec4(worldPos, 1.0);
  return clamp(clip.z / max(abs(clip.w), 1e-6), 0.0, 1.0);
}

#endif
