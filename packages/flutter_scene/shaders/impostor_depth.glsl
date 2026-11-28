// Analytic ray-impostor intersection and clip-depth helpers for `.fmat`
// materials declaring `writes_depth_override: true`.

#ifndef FLUTTER_SCENE_IMPOSTOR_DEPTH_GLSL
#define FLUTTER_SCENE_IMPOSTOR_DEPTH_GLSL

/// Intersects a ray `(rayOrigin, rayDir)` (unit `rayDir`) with a sphere at
/// `center` of `radius`. Returns true on hit and outputs `hitPos` and outward
/// unit `hitNormal`.
bool IntersectSphereImpostor(
    vec3 rayOrigin,
    vec3 rayDir,
    vec3 center,
    float radius,
    out vec3 hitPos,
    out vec3 hitNormal) {
  vec3 oc = rayOrigin - center;
  float b = dot(oc, rayDir);
  float c = dot(oc, oc) - radius * radius;
  float disc = b * b - c;
  if (disc < 0.0) {
    hitPos = center;
    hitNormal = vec3(0.0, 1.0, 0.0);
    return false;
  }
  float t = -b - sqrt(disc);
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
float WorldPosToClipDepth(vec3 worldPos, mat4 viewProjection) {
  vec4 clip = viewProjection * vec4(worldPos, 1.0);
  return clamp(clip.z / max(abs(clip.w), 1e-6), 0.0, 1.0);
}

#endif
