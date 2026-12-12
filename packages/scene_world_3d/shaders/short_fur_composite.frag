#include <view_projection.glsl>

uniform sampler2D input_color;
uniform sampler2D scene_depth;
uniform sampler2D strand_visibility;
uniform PostCameraInfo {
  highp vec4 projection;
  highp vec4 right;
  highp vec4 up;
  highp vec4 forward;
  highp vec4 position;
} cam;
uniform ShortFurInfo {
  highp mat4 world_to_model;
  highp vec4 axis_cap;
  highp vec4 light_guards;
  highp vec4 pigment_thickness;
  highp vec4 substrate;
} coat;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 background = texture(input_color, v_uv);
  vec2 strands = vec2(0.0);
  if (coat.light_guards.w > 0.5) strands = texture(strand_visibility, v_uv).rg;

  vec3 offset = vec3(cam.right.w, cam.up.w, cam.forward.w);
  vec3 view_origin = ViewPositionFromUv(v_uv, 0.0, cam.projection.xy, offset);
  vec3 view_unit = ViewPositionFromUv(v_uv, 1.0, cam.projection.xy, offset);
  mat3 basis = mat3(cam.right.xyz, cam.up.xyz, cam.forward.xyz);
  vec3 origin = (coat.world_to_model * vec4(cam.position.xyz + basis * view_origin, 1.0)).xyz;
  vec3 ray = mat3(coat.world_to_model) * basis * (view_unit - view_origin);
  // Keeping the ray unnormalized expresses both sphere intersections and the
  // opaque scene limit in linear view-space depth.
  float a = dot(ray, ray);
  float half_b = dot(origin, ray);
  float root = coat.substrate.x;
  float thickness = coat.pigment_thickness.w;
  float outer = root + thickness;
  float det = half_b * half_b - a * (dot(origin, origin) - outer * outer);
  vec3 radiance = vec3(0.0);
  float transmission = 1.0;
  float edge_fade = 0.0;
  if (det > 1e-6) {
    float start = max(0.0, (-half_b - sqrt(det)) / a);
    float stop = (-half_b + sqrt(det)) / a;
    float surface = texture(scene_depth, v_uv).r;
    if (surface > 0.0) stop = min(stop, surface);
    float distance_step = max(0.0, stop - start) / 7.0;
    vec3 axis = coat.axis_cap.xyz;
    vec3 mean_normal = normalize(transpose(mat3(coat.world_to_model)) * axis);
    // Dense short fibers in the cap. A lower-frequency correlated tuft field
    // reliefs the surface with smooth thickness changes and soft root fill.
    for (int i = 0; i < 7; i++) {
      if (distance_step <= 0.0) break;
      vec3 p = origin + ray * (start + (float(i) + 0.5) * distance_step);
      float r = length(p);
      if (r <= root) break;
      vec3 n = p / r;
      float distance_from_edge = dot(n, axis) - coat.axis_cap.w;
      float mask = smoothstep(0.0, 0.10, distance_from_edge);
      edge_fade = max(edge_fade, mask);
      if (mask < 0.001) continue;
      float tufts = sin(81.0 * n.x + 18.0 * n.y + 2.4 * sin(n.z * 41.0)) *
                    cos(38.0 * n.y - 12.0 * n.z);
      float rise = (r - root) / thickness;
      float profile = 1.0 - smoothstep(0.27, 0.86 + .12 * tufts, rise);
      float opacity = 1.0 - exp(-profile * mask * 28.0 * distance_step * sqrt(a));
      vec3 normal = normalize(transpose(mat3(coat.world_to_model)) * n);
      float l = dot(normal, coat.light_guards.xyz);
      float fill = 0.53 + 0.31 * (0.5 + 0.5 * l);
      float rim = pow(1.0 - max(0.0, dot(normal, -normalize(basis * (view_unit - view_origin)))), 2.0);
      float key = mix(fill, 0.77, 0.12 * abs(dot(mean_normal, coat.light_guards.xyz)));
      vec3 signal = coat.pigment_thickness.rgb *
          ((key + .25 * rise + .22 * rim) * (1.0 + .08 * tufts));
      radiance += signal * (transmission * opacity);
      transmission *= 1.0 - opacity;
    }
  }

  vec4 volume = vec4(radiance, 1.0 - transmission) * edge_fade;
  vec4 under = volume + (1.0 - volume.a) * background;
  float coverage = 1.0 - exp(-max(strands.x, 0.0) * 0.70);
  float lobe = strands.y / max(strands.x, 1e-5);
  vec3 guard = coat.pigment_thickness.rgb * (0.76 + .42 * lobe);
  frag_color = vec4(guard * coverage, coverage) + (1.0 - coverage) * under;
}
