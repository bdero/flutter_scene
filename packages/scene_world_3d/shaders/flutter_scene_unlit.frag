// Fragment math defaults to mediump; positions, coordinates, depth, and the
// HDR accumulators opt back into highp (see PRECISION.md in this directory).
// The define lets an include that runs in highp restore the default.
#define FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION mediump
precision mediump float;
precision highp int;

uniform FragInfo {
  vec4 color;
  float vertex_color_weight;
  // LOD cross-fade coverage; see lod_fade.glsl.
  float fade;
  // 1 when the base color is display-referred and passes through unchanged
  // (see Material.displayReferred); 0 for ordinary scene-referred shading.
  float display_referred;
  // 0 = opaque, 1 = mask, 2 = blend, 3 = hash.
  float alpha_mode;
}
frag_info;

#include <lod_fade.glsl>

uniform sampler2D base_color_texture;

uniform TextureTransform {
  highp vec4 uv_transform;
  highp vec4 uv_rotation;
}
texture_transform;

#include <material_varyings.glsl>
#ifdef FLUTTER_SCENE_TEXT
// Right after the standard varyings, in the order TextVertex writes them.
#include <text.glsl>
#endif
#include <material_inputs.glsl>
#include <material_debug.glsl>

// Distance fog (the FogInfo block + ApplyFog). Declared after the varyings it
// reads (v_position, v_viewvector).
#include <fog.glsl>

vec3 SRGBToLinear(vec3 color) {
  return mix(color / 12.92,
             pow((color + 0.055) / 1.055, vec3(2.4)),
             step(0.04045, color));
}

// highp so an exact white tint encodes to exactly 1 on fp16 mediump.
highp vec3 LinearToSRGB(highp vec3 color) {
  color = max(color, vec3(0.0));
  return mix(color * 12.92,
             1.055 * pow(color, vec3(1.0 / 2.4)) - 0.055,
             step(0.0031308, color));
}

void main() {
#ifdef FLUTTER_SCENE_TEXT
  // Derivatives first, in uniform control flow.
  float text_coverage = TextBegin();
#endif
  vec4 vertex_color = mix(vec4(1), v_color, frag_info.vertex_color_weight);
  highp vec2 uv = MaterialTextureUv(texture_transform.uv_transform,
                              texture_transform.uv_rotation);
  vec4 base = texture(base_color_texture, uv);
  // Linearize the sRGB-encoded base color so what we write to the
  // floating-point scene-color target is linear; the tone-mapping resolve
  // pass applies display encoding. Output is premultiplied by alpha.
  //
  // A display-referred surface skips that: it draws into the display-referred
  // layer, which is composited after the resolve has already encoded, so its
  // texel has to arrive unchanged and the linear tint is encoded instead.
  bool display_referred = frag_info.display_referred > 0.5;
  vec3 tint = vertex_color.rgb * frag_info.color.rgb;
  vec3 rgb = display_referred ? base.rgb * LinearToSRGB(tint)
                              : SRGBToLinear(base.rgb) * tint;
  float alpha = base.a * vertex_color.a * frag_info.color.a;
  if (frag_info.alpha_mode == 1.0 || frag_info.alpha_mode == 3.0) {
    alpha = 1.0;
  }
  // Unlit has no environment bound, so pass the flat fog color as the sky color;
  // the sky-color mix in ApplyFog is then inert (sky-colored fog is a lit-path
  // feature).
  // Fog is scene-referred depth cueing; it would tint UI that is meant to
  // read as an overlay, so a display-referred surface takes none.
  vec4 premultiplied = vec4(rgb, 1.0) * alpha;
  vec4 shaded = display_referred
                    ? premultiplied
                    : ApplyFog(premultiplied, fog.color.rgb);
  // The surface debug view sees the resolved unlit color as the base color.
  float debug_mode = DebugViewMode();
  if (debug_mode > 0.5) {
    MaterialInputs material = InitMaterialInputs();
    // MaterialInputs is linear and the debug views encode it themselves, so a
    // display-referred color has to come back to linear here or it would be
    // encoded twice.
    vec3 debug_rgb = display_referred ? SRGBToLinear(rgb) : rgb;
    material.base_color = vec4(debug_rgb, alpha);
    material.metallic = 0.0;
    material.roughness = 1.0;
    frag_color = DebugViewOutput(material, shaded);
  } else {
    frag_color = shaded;
  }
  frag_color *= LodFadeOpacity(frag_info.fade);
#ifdef FLUTTER_SCENE_TEXT
  // Premultiplied, so coverage scales color and alpha alike.
  frag_color = TextFinish(frag_color, text_coverage);
#endif
}
