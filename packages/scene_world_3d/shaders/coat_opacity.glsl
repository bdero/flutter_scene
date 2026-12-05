#ifndef FLUTTER_SCENE_COAT_OPACITY_GLSL
#define FLUTTER_SCENE_COAT_OPACITY_GLSL

// The atlas stores 16 depth layers in four stacked RGBA planes. Clamp the
// spatial footprint to one plane so hardware filtering never crosses slabs.
float ReadCoatOpacityLayer(sampler2D atlas, vec2 uv, int layer, int layers) {
  vec2 size = vec2(textureSize(atlas, 0));
  float planes = float(layers / 4);
  vec2 margin = vec2(0.5) / vec2(size.x, size.y / planes);
  vec2 at = clamp(uv, margin, 1.0 - margin);
  at.y = (at.y + float(layer / 4)) / planes;
  return texture(atlas, at)[layer % 4] * 8.0;
}

float SampleLayeredCoatOpacity(sampler2D atlas, vec3 p, int layers) {
  if (p.z <= 0.0 || any(lessThan(p.xy, vec2(0.0))) ||
      any(greaterThan(p.xy, vec2(1.0)))) return 0.0;
  float depth = clamp(p.z * float(layers) - 0.5, 0.0, float(layers - 1));
  int lower = int(depth);
  int upper = min(lower + 1, layers - 1);
  return mix(ReadCoatOpacityLayer(atlas, p.xy, lower, layers),
             ReadCoatOpacityLayer(atlas, p.xy, upper, layers), fract(depth));
}

float SampleCoatOpticalDepth(
    sampler2D atlas, mat4 world_to_atlas, vec3 world_position) {
  return SampleLayeredCoatOpacity(
      atlas, (world_to_atlas * vec4(world_position, 1.0)).xyz, 16);
}

#endif
