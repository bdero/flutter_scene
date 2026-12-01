#version 460 core

// Colored translucent shadow caster fragment shader rendered into companion
// cascade tiles with depth testing enabled and color blending disabled.
// Writes the nearest translucent caster's linear RGB transmittance in .rgb
// and window-space depth in .a so FP32 targets need no float32 blending.

precision highp float;

uniform ShadowTransmissionInfo {
  vec4 tint; // rgb: linear RGB transmittance color, a: unused
} info;

out vec4 frag_color;

void main() {
  frag_color = vec4(clamp(info.tint.rgb, vec3(0.0), vec3(1.0)), gl_FragCoord.z);
}
