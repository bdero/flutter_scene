// Alpha-masked variant of the depth+normal prepass fragment shader (see
// flutter_scene_linear_depth_normal.frag): discards fragments the material's
// MASK coverage rejects, so screen-space reflections trace against cutout
// surfaces only where they are actually opaque.

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#include <material_inputs.glsl>
#include <depth_mask.glsl>

uniform DepthNormalInfo {
  // xyz: normalized world-space camera forward (eye into the scene).
  // w: perceptual roughness multiplier (the material's roughnessFactor).
  vec4 camera_forward;
  // xyz: world-space camera right axis.
  vec4 camera_right;
  // xyz: world-space camera up axis.
  vec4 camera_up;
  // Offset in xy and scale in zw.
  vec4 roughness_uv_transform;
  // Cosine in x, sine in y, and the UV channel in z.
  vec4 roughness_uv_rotation;
  // Offset in xy and scale in zw for base_color_texture (unused here; kept so
  // DepthNormalInfo matches LinearDepthNormalFragment's layout).
  vec4 base_color_uv_transform;
  // Cosine in x, sine in y, and the UV channel in z.
  vec4 base_color_uv_rotation;
}
info;

uniform sampler2D metallic_roughness_texture;

// Octahedral-encode a unit vector into two components in [-1, 1]; matches
// the encoding in flutter_scene_linear_depth_normal.frag.
vec2 OctEncode(vec3 n) {
  n /= (abs(n.x) + abs(n.y) + abs(n.z));
  vec2 e = n.z >= 0.0
      ? n.xy
      : (1.0 - abs(n.yx)) *
            vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
  return e;
}

vec3 SRGBToLinear(vec3 color) {
  return mix(color / 12.92,
             pow((color + 0.055) / 1.055, vec3(2.4)),
             step(0.04045, color));
}

vec3 UnpackBaseColor(highp float packed) {
  highp float v = floor(max(packed, 0.0) + 0.5);
  float b = floor(v / 65536.0);
  v -= b * 65536.0;
  float g = floor(v / 256.0);
  float r = v - g * 256.0;
  vec3 s = clamp(vec3(r, g, b) / 255.0, vec3(0.0), vec3(1.0));
  return s * s;
}

float PackSsrMaterial(float roughness, float metallic, vec3 base_color) {
  float r = clamp(roughness, 0.0, 1.0);
  float m = clamp(metallic, 0.0, 1.0);
  if (m <= 0.001) {
    return r;
  }
  float mq = floor(m * 6.0 + 0.5);
  if (mq < 0.5) {
    return r;
  }
  mq = min(mq, 6.0);
  vec3 f0 = mix(vec3(0.04), clamp(base_color, vec3(0.0), vec3(1.0)), m);
  vec3 q = floor(sqrt(f0) * 63.0 + 0.5);
  float rq = floor(r * 20.0 + 0.5);
  bool high_m = mq >= 4.0;
  float mb = mq - (high_m ? 4.0 : 1.0);
  highp float payload = 2.0 + q.r + q.g * 64.0 + q.b * 4096.0 +
                        rq * 262144.0 + mb * 5505024.0;
  return high_m ? -payload : payload;
}

void main() {
  SLOT_MAPPING_BEGIN
  vec4 mask_sample = SampleDepthAlphaMask();

  float view_depth = -dot(v_viewvector, info.camera_forward.xyz);

  vec3 n = GetWorldNormal();
  vec3 view_normal = normalize(vec3(dot(n, info.camera_right.xyz),
                                    dot(n, info.camera_up.xyz),
                                    dot(n, info.camera_forward.xyz)));

  vec2 roughness_uv = MaterialTextureUv(info.roughness_uv_transform,
                                        info.roughness_uv_rotation);
  vec4 mr = SLOT_TEXTURE(metallic_roughness_texture, roughness_uv, true,
                         info.roughness_uv_transform,
                         info.roughness_uv_rotation);
  bool skip_ssr = info.camera_forward.w > 1.5;
  float roughness =
      skip_ssr ? 1.0 : clamp(mr.g * info.camera_forward.w, 0.0, 1.0);
  float metallic =
      skip_ssr ? 0.0 : clamp(mr.b * info.camera_right.w, 0.0, 1.0);
  vec3 base_color = vec3(1.0);
  // TODO(ssr): multiply in v_color.rgb as the lit albedo does, together with
  // the unmasked variant so both prepass paths agree.
  if (metallic > 0.001) {
    base_color = UnpackBaseColor(info.camera_up.w) *
                 SRGBToLinear(mask_sample.rgb);
  }
  float packed = PackSsrMaterial(roughness, metallic, base_color);

  vec2 oct = OctEncode(view_normal);
  frag_color = vec4(view_depth, oct.x, oct.y, packed);
}
