// Fragment shader for the camera depth prepass when a consumer also needs
// per-pixel normals and roughness (screen-space reflections).
//
// Like LinearDepthFragment it writes planar view-space depth into the red
// channel, but it also packs the smooth interpolated view-space normal
// (octahedral, two components) into green/blue and the perceptual roughness
// into alpha of the same floating-point target, at no extra attachment cost.
// Reflections need the shaded vertex normal, not a face normal reconstructed
// from depth, so that curved surfaces reflect smoothly rather than
// per-triangle; the roughness lets the trace fade out on rough surfaces
// (which have no coherent screen-space reflection) and fall back to the
// image-based reflection.
//
// Pairs with the engine's full vertex shaders (UnskinnedVertex /
// SkinnedVertex), which provide the world-space v_normal and v_viewvector.
// The world normal is rotated into view space with the camera basis passed
// in, matching the view matrix (+X right, +Y up, +Z forward, so view depth is
// positive). A camera node's own forward is local -Z.

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#include <material_inputs.glsl>
#include <triplanar.glsl>

uniform DepthNormalInfo {
  // xyz: normalized world-space camera forward (eye into the scene).
  // w: perceptual roughness multiplier (the material's roughnessFactor).
  vec4 camera_forward;
  // xyz: world-space camera right axis.
  // w: metallic multiplier (the material's metallicFactor).
  vec4 camera_right;
  // xyz: world-space camera up axis.
  // w: packed sqrt-encoded linear RGB base color (r + g*256 + b*65536).
  vec4 camera_up;
  // Offset in xy and scale in zw.
  vec4 roughness_uv_transform;
  // Cosine in x, sine in y, and the UV channel in z.
  vec4 roughness_uv_rotation;
  // Offset in xy and scale in zw for base_color_texture.
  vec4 base_color_uv_transform;
  // Cosine in x, sine in y, and the UV channel in z for base_color_texture.
  // w is its triplanar repeat scale (zero for mesh UVs).
  vec4 base_color_uv_rotation;
}
info;

// The material's metallic-roughness map (roughness in G, metallic in B).
// A white placeholder is bound for materials without one, leaving both at
// their factors.
uniform sampler2D metallic_roughness_texture;
// The material's sRGB base-color map, sampled only for metallic fragments so
// textured conductors carry their tinted F0 into SSR.
uniform sampler2D base_color_texture;

// Octahedral-encode a unit vector into two components in [-1, 1]. The prepass
// target is float, so the encoding is stored directly; SsrFragment decodes it.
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

// Dielectrics store plain roughness in [0, 1]. Conductors pack roughness
// (21 levels), metallic (6 levels, split across sign), and sqrt-encoded F0 RGB
// (6 bits each) into +/-[2, 16515073] (exact integers in fp32) so SSR applies
// accurate metallic Fresnel without another G-buffer attachment.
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
  // v_viewvector is (camera_position - world_position); negating it and
  // projecting onto the forward axis gives planar view-space depth.
  float view_depth = -dot(v_viewvector, info.camera_forward.xyz);

  // Rotate the interpolated world normal into view space (eye looking down
  // +Z), the space the reflection trace works in.
  vec3 n = GetWorldNormal();
  vec3 view_normal = normalize(vec3(dot(n, info.camera_right.xyz),
                                    dot(n, info.camera_up.xyz),
                                    dot(n, info.camera_forward.xyz)));

  vec2 roughness_uv = MaterialTextureUv(info.roughness_uv_transform,
                                        info.roughness_uv_rotation);
  vec2 base_uv = MaterialTextureUv(info.base_color_uv_transform,
                                   info.base_color_uv_rotation);
  // Compute derivatives in uniform control flow so metallic-only textureGrad
  // sampling satisfies WebGPU WGSL uniformity without fetching on dielectrics.
  vec2 base_duv_dx = dFdx(base_uv);
  vec2 base_duv_dy = dFdy(base_uv);
  highp float triplanar_scale = info.base_color_uv_rotation.w;
  vec3 triplanar_base = vec3(0.0);
  if (triplanar_scale > 0.0) {
    triplanar_base = SampleTriplanarBaseColor(base_color_texture, v_position,
                                              v_normal, triplanar_scale).rgb;
  }
  vec4 mr = texture(metallic_roughness_texture, roughness_uv);
  bool skip_ssr = info.camera_forward.w > 1.5;
  float roughness =
      skip_ssr ? 1.0 : clamp(mr.g * info.camera_forward.w, 0.0, 1.0);
  float metallic =
      skip_ssr ? 0.0 : clamp(mr.b * info.camera_right.w, 0.0, 1.0);
  vec3 base_color = vec3(1.0);
  // TODO(ssr): multiply in vertex color as the lit albedo does, which needs
  // v_color plumbed into this unmasked variant.
  if (metallic > 0.001) {
    vec3 sampled_base = SRGBToLinear(triplanar_scale > 0.0
        ? triplanar_base
        : textureGrad(base_color_texture, base_uv, base_duv_dx, base_duv_dy).rgb);
    base_color = UnpackBaseColor(info.camera_up.w) * sampled_base;
  }
  float packed = PackSsrMaterial(roughness, metallic, base_color);

  vec2 oct = OctEncode(view_normal);
  frag_color = vec4(view_depth, oct.x, oct.y, packed);
}
