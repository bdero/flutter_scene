#ifndef FLUTTER_SCENE_STRAND_FRAGMENT_COVERAGE_GLSL
#define FLUTTER_SCENE_STRAND_FRAGMENT_COVERAGE_GLSL

uniform sampler2D scene_depth;

float StrandCoverage(float z, vec2 profile) {
  vec2 uv = gl_FragCoord.xy / groom.resolution_population_layers.xy;
  ivec2 extent = textureSize(scene_depth, 0);
  float opaque = texelFetch(scene_depth,
                            clamp(ivec2(uv * vec2(extent)), ivec2(0), extent - 1), 0).r;
  if (z <= 0.0 || (opaque > 0.0 && z > opaque + .0015)) discard;

  return clamp(profile.x * (1.0 - smoothstep(.3, 1.0, abs(profile.y))), 0.0, .97);
}

#endif
