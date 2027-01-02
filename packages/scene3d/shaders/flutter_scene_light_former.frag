// A light former, a flat glowing card drawn over the sky while it is baked
// into the scene's lighting. Driven by the sky vertex shader, one full-screen
// draw a card, blended over what is there.

uniform LightFormerInfo {
  // xyz = the card's center seen from where the bake is taken. w = 0 for a
  // rectangle, 1 for an ellipse, 2 for a ring.
  highp vec4 center;
  // xyz = unit axis across the card, w = half its width.
  highp vec4 right;
  // xyz = unit axis up the card, w = half its height.
  highp vec4 up;
  // rgb = linear HDR radiance, w = how much of the half width fades out.
  vec4 color;
}
former_info;

in vec3 v_ray;

out vec4 frag_color;

// The inside of a ring, over its outside.
const float kRingInner = 0.7;

void main() {
  highp vec3 ray = normalize(v_ray);
  highp vec3 normal = cross(former_info.right.xyz, former_info.up.xyz);
  highp float facing = dot(ray, normal);
  highp float reach = dot(former_info.center.xyz, normal) /
                      (abs(facing) > 1e-6 ? facing : 1e-6);
  highp vec3 offset = ray * reach - former_info.center.xyz;
  // The card's own coordinates, one at each edge.
  highp vec2 at = vec2(dot(offset, former_info.right.xyz) / former_info.right.w,
                       dot(offset, former_info.up.xyz) / former_info.up.w);
  float shape = former_info.center.w;
  // Zero in the middle of what glows and one at its edge.
  highp float edge = length(at);
  if (shape < 0.5) {
    edge = max(abs(at.x), abs(at.y));
  } else if (shape > 1.5) {
    const float middle = 0.5 * (1.0 + kRingInner);
    edge = abs(edge - middle) / (1.0 - middle);
  }
  float softness = max(former_info.color.w, 1e-3);
  float cover = 1.0 - smoothstep(1.0 - softness, 1.0, edge);
  // A ray leaving the other way meets the plane behind the eye.
  cover *= step(0.0, reach);
  frag_color = vec4(former_info.color.rgb * cover, cover);
}
