// Composes a terrain palette's textures into its atlas, one small draw per
// tile or level (see terrain_atlas.dart).

precision highp float;

uniform sampler2D source_a;
uniform sampler2D source_b;

uniform TerrainAtlasInfo {
  // x: what to write, below. y: 1 keeps the albedo's alpha as height.
  // zw: the size of source_a in texels, for the copies.
  vec4 mode;
  // Maps the target's 0..1 to tile coordinates, xy scale and zw offset.
  vec4 tile;
}
atlas_info;

in vec2 v_uv;

out vec4 frag_color;

const float kAlbedo = 0.0;      // source_a albedo
const float kDetail = 1.0;      // source_a normal, source_b occlusion-roughness
const float kHalveColor = 2.0;  // source_a, averaged in linear light
const float kHalveData = 3.0;   // source_a, averaged as stored

vec3 Decode(vec3 c) { return pow(c, vec3(2.2)); }
vec3 Encode(vec3 c) { return pow(c, vec3(1.0 / 2.2)); }

void main() {
  float mode = atlas_info.mode.x;
  // Sampled up front, where the derivatives that pick a mip are valid.
  vec2 uv = v_uv * atlas_info.tile.xy + atlas_info.tile.zw;
  vec4 a = texture(source_a, uv);
  vec4 b = texture(source_b, uv);
  if (mode == kAlbedo) {
    frag_color = vec4(a.rgb, atlas_info.mode.y > 0.5 ? a.a : 0.5);
  } else if (mode == kDetail) {
    frag_color = vec4(a.rg, b.g, b.r);
  } else if (mode == kHalveColor || mode == kHalveData) {
    ivec2 p = ivec2(floor(v_uv * atlas_info.mode.zw * 0.5)) * 2;
    vec4 t00 = texelFetch(source_a, p, 0);
    vec4 t10 = texelFetch(source_a, p + ivec2(1, 0), 0);
    vec4 t01 = texelFetch(source_a, p + ivec2(0, 1), 0);
    vec4 t11 = texelFetch(source_a, p + ivec2(1, 1), 0);
    vec4 average = (t00 + t10 + t01 + t11) * 0.25;
    if (mode == kHalveColor) {
      average.rgb = Encode((Decode(t00.rgb) + Decode(t10.rgb) +
                            Decode(t01.rgb) + Decode(t11.rgb)) * 0.25);
    }
    frag_color = average;
  } else {
    frag_color =
        texelFetch(source_a, ivec2(floor(v_uv * atlas_info.mode.zw)), 0);
  }
}
