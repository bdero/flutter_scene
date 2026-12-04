#ifndef FLUTTER_SCENE_COAT_OPACITY_GLSL
#define FLUTTER_SCENE_COAT_OPACITY_GLSL

// The atlas stores 16 depth layers in four stacked RGBA planes. Clamp the
// spatial footprint to one plane so hardware filtering never crosses slabs.
float ReadCoatOpacityLayer(sampler2D atlas, vec2 uv, int layer) {
  vec2 size = vec2(textureSize(atlas, 0));
  vec2 margin = vec2(0.5) / vec2(size.x, size.y * 0.25);
  vec2 at = clamp(uv, margin, 1.0 - margin);
  at.y = (at.y + float(layer / 4)) * 0.25;
  return texture(atlas, at)[layer % 4] * 8.0;
}

float SampleCoatOpticalDepth(
    sampler2D atlas, mat4 world_to_atlas, vec3 world_position) {
  vec3 p = (world_to_atlas * vec4(world_position, 1.0)).xyz;
  if (p.z <= 0.0 || any(lessThan(p.xy, vec2(0.0))) ||
      any(greaterThan(p.xy, vec2(1.0)))) return 0.0;
  float depth = clamp(p.z * 16.0 - 0.5, 0.0, 15.0);
  int lower = int(depth);
  int upper = min(lower + 1, 15);
  return mix(ReadCoatOpacityLayer(atlas, p.xy, lower),
             ReadCoatOpacityLayer(atlas, p.xy, upper), fract(depth));
}
#endif
