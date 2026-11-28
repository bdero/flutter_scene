// Copies two 9-texel diffuse-SH coefficient textures into the rows of a 9x2
// composite (row 0 primary, row 1 secondary), optionally adding exact L0/L1
// hemisphere-light SH coefficients so the lit shader reads environment and
// hemisphere diffuse lighting through the single sh_coefficients sampler.

uniform ShCompositeInfo {
  // xyz: hemisphere L0 coefficient, w: primary/secondary environment scale.
  vec4 hemi_c0;
  // xyz: hemisphere L1_y coefficient, w: unused.
  vec4 hemi_c1;
  // xyz: hemisphere L1_z coefficient, w: unused.
  vec4 hemi_c2;
  // xyz: hemisphere L1_x coefficient, w: unused.
  vec4 hemi_c3;
}
sh_info;

uniform sampler2D sh_primary;
uniform sampler2D sh_secondary;

in vec2 v_uv;

out vec4 frag_color;

void main() {
  vec2 uv = vec2(v_uv.x, 0.5);
  vec4 base = (v_uv.y < 0.5 ? texture(sh_primary, uv)
                            : texture(sh_secondary, uv)) *
              sh_info.hemi_c0.w;
  int coeff = int(floor(v_uv.x * 9.0));
  vec3 hemi = vec3(0.0);
  if (coeff == 0) {
    hemi = sh_info.hemi_c0.xyz;
  } else if (coeff == 1) {
    hemi = sh_info.hemi_c1.xyz;
  } else if (coeff == 2) {
    hemi = sh_info.hemi_c2.xyz;
  } else if (coeff == 3) {
    hemi = sh_info.hemi_c3.xyz;
  }
  frag_color = vec4(base.rgb + hemi, 1.0);
}
