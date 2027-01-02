// The sprite a point draws, shared by every points fragment stage.

#ifndef POINTS_SPRITE_GLSL_
#define POINTS_SPRITE_GLSL_

uniform FragInfo {
  // x: shape (0 square, 1 circle). y: alpha cutoff of the opaque pass.
  // z: 1 when blended in the translucent pass. w: 1 for additive blending,
  // 2 and 3 for the two element id images of the mask pass.
  vec4 params;
}
frag_info;

// The sprite image, white when the material has none.
uniform sampler2D sprite_texture;

// Every varying of the points vertex stage, in its order. Varyings pair up
// across stages by the order they are declared in, so a fragment stage that
// reads only some of them still declares them all.
in vec2 v_corner;      // position within the sprite in [-1, 1]
in vec4 v_color;       // the point's linear color
in vec3 v_viewvector;  // from the point's center to the camera
flat in float v_pick_id;

vec3 PointSRGBToLinear(vec3 color) {
  return mix(color / 12.92,
             pow((color + 0.055) / 1.055, vec3(2.4)),
             step(0.04045, color));
}

// The sprite's linear color and coverage at this fragment.
vec4 PointSprite() {
  vec2 uv = vec2(v_corner.x * 0.5 + 0.5, 0.5 - v_corner.y * 0.5);
  vec4 texel = texture(sprite_texture, uv);
  float alpha = texel.a * v_color.a;
  float radius_squared = dot(v_corner, v_corner);
  if (frag_info.params.x > 0.5) {
    // A hard edge for the opaque pass, a short ramp when blended.
    float edge = frag_info.params.z > 0.5
        ? 1.0 - smoothstep(0.72, 1.0, radius_squared)
        : step(radius_squared, 1.0);
    alpha *= edge;
  }
  return vec4(PointSRGBToLinear(texel.rgb) * v_color.rgb, alpha);
}

#endif  // POINTS_SPRITE_GLSL_
