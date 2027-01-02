// Skybox fragment shader for ImageSkySource: stretches a screen-space image
// over the viewport. The texture holds straight-alpha color; output is linear
// HDR radiance premultiplied by alpha, blended source-over over the view's
// clear color. Exposure and tone mapping are applied later by the resolve pass.

#include <pbr.glsl>  // SRGBToLinear

uniform SkyboxImageInfo {
  // x: Skybox.intensity, y: 1 when the image holds linear radiance.
  vec4 params;
} skybox_image_info;

uniform sampler2D source_texture;

in vec2 v_uv;

out vec4 frag_color;

void main() {
  vec4 texel = texture(source_texture, v_uv);
  vec3 rgb = skybox_image_info.params.y > 0.5
      ? texel.rgb
      : SRGBToLinear(texel.rgb);
  frag_color =
      vec4(rgb * skybox_image_info.params.x * texel.a, texel.a);
}
