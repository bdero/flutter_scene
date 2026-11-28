#version 460 core

// Colored translucent shadow caster fragment shader. Rendered with
// multiplicative blending (src = zero, dst = srcColor, op = add) into an
// RGBA16F shadow atlas after opaque casters: .r outputs 1.0 (preserving
// opaque depth untouched) while .gba multiplies the accumulated shadow
// transmittance tint by the caster's transmission color.

precision highp float;

uniform ShadowTransmissionInfo {
  vec4 tint; // rgb: linear RGB transmittance color, a: unused
} info;

out vec4 frag_color;

void main() {
  frag_color = vec4(1.0, clamp(info.tint.rgb, vec3(0.0), vec3(1.0)));
}
