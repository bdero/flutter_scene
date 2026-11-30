#version 460 core

// Colored translucent shadow caster fragment shader rendered into companion
// cascade tiles. When info.tint.w > 0.5 (depth pass, blend off, depth write
// on), records nearest translucent caster depth in .a with white .rgb. When
// info.tint.w <= 0.5 (tint pass, depth test always, color multiplicative blend,
// alpha preserved), multiplies .rgb by the caster's transmittance color while
// leaving .a untouched.

precision highp float;

uniform ShadowTransmissionInfo {
  vec4 tint; // rgb: linear RGB transmittance color, a: >0.5 depth pass else tint pass
} info;

out vec4 frag_color;

void main() {
  if (info.tint.w > 0.5) {
    frag_color = vec4(1.0, 1.0, 1.0, gl_FragCoord.z);
  } else {
    frag_color = vec4(clamp(info.tint.rgb, vec3(0.0), vec3(1.0)), 1.0);
  }
}
