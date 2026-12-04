// Built-in fiber lighting for physical .fmat materials. The material owns
// geometry, pigment, and coat transmittance. This model shades each fiber with
// its world-space tangent and the renderer's direct lights and environment.

vec3 StrandUnit(vec3 direction, vec3 fallback) {
  float squared_length = dot(direction, direction);
  return squared_length > 0.00001
      ? direction * inversesqrt(squared_length) : fallback;
}

bool FiberLightingEnabled(MaterialInputs material) {
  vec3 tangent = GetWorldTangent().xyz;
  return material.fiber_enabled && dot(tangent, tangent) > 0.00001;
}

vec3 FiberAxis() {
  return StrandUnit(GetWorldTangent().xyz, vec3(0.0, 1.0, 0.0));
}

vec3 FiberRadial(vec3 axis, vec3 view) {
  vec3 guide = abs(axis.y) < 0.9 ? vec3(0.0, 1.0, 0.0)
                                : vec3(1.0, 0.0, 0.0);
  return StrandUnit(view - axis * dot(view, axis), normalize(cross(axis, guide)));
}

// This is a two-lobe cylinder approximation. Surface reflections pick up
// the source color. Transmission is filtered by the authored fiber pigment.
vec3 FiberTint(vec3 pigment) {
  return pow(clamp(pigment, vec3(0.0), vec3(1.0)), vec3(0.55));
}

LightTerms Light(MaterialInputs material, LightContext light) {
  LightTerms terms;
  if (!FiberLightingEnabled(material)) {
    vec3 legacy_tangent = StrandUnit(
        TangentFrame(GetWorldNormal(), -v_viewvector, material.anisotropy_uv)[1],
        FiberAxis());
    terms.diffuse = EvaluateAnalyticLightTerms(
        material, light.light_vector, light.radiance, light.normal, light.view,
        material.base_color.rgb, material.metallic, material.roughness, vec3(0.04),
        max(dot(light.normal, light.view), 0.0), material.specular, legacy_tangent,
        normalize(cross(GetWorldNormal(), legacy_tangent)), terms.specular);
    terms.diffuse += light.area_diffuse;
    terms.specular += light.area_specular;
    return terms;
  }

  vec3 axis = FiberAxis();
  vec3 radial = FiberRadial(axis, light.view);
  vec3 source = light.light_vector;
  float along_view = dot(axis, light.view);
  float along_light = dot(axis, source);
  float across_light = sqrt(max(1.0 - along_light * along_light, 0.0));
  vec3 light_radial = FiberRadial(axis, source);
  float around = dot(radial, light_radial);
  float roughness = clamp(material.fiber_roughness, 0.15, 0.9);
  float separation = (along_view + along_light) / roughness;
  float reflect_offset = separation + 0.14;
  float reflect_lobe = exp(-2.0 * reflect_offset * reflect_offset);
  reflect_lobe *= 0.20 + 0.80 * smoothstep(-0.15, 0.95, around);
  float transmit_lobe = exp(-1.2 * separation * separation);
  transmit_lobe *= smoothstep(0.05, 0.99, -around);

  // Reuse the engine's radiance and falloff. The sun's default radiance
  // includes a front-face gate, so use its shadow separately for transmission.
  vec3 through_light = light.type < 0.5 ? light.color * light.shadow
                                        : light.radiance;
  float facing = smoothstep(-0.35, 0.6, dot(GetWorldNormal(), source));
  terms.diffuse = material.base_color.rgb * across_light *
                  (0.10 + 0.18 * facing) * light.radiance + light.area_diffuse;
  terms.specular = across_light *
      (0.19 * reflect_lobe * light.radiance +
       0.25 * clamp(material.fiber_transmission, 0.0, 1.0) * transmit_lobe *
       FiberTint(material.base_color.rgb) * through_light) + light.area_specular;
  return terms;
}

highp vec3 FiberEnvironment(vec3 direction, float roughness) {
  vec3 env_direction = mat3(frag_info.environment_transform) * direction;
  highp vec3 radiance = SampleRadianceEnv(prefiltered_radiance, env_direction, roughness);
  if (frag_info.radiance_blend.x > 0.0) {
    radiance = mix(radiance,
        SampleRadianceEnv(prefiltered_radiance_b, env_direction, roughness),
        frag_info.radiance_blend.x);
  }
  return radiance * frag_info.environment_intensity;
}

highp vec4 Composite(MaterialInputs material, LightingResult result) {
  highp vec3 direct = result.direct_diffuse + result.direct_specular;
  if (!FiberLightingEnabled(material)) {
    return vec4(direct + result.indirect_diffuse + result.indirect_specular +
                result.emissive, 1.0) * result.alpha;
  }

  vec3 tangent = FiberAxis();
  vec3 view = GetViewDirection();
  vec3 radial = FiberRadial(tangent, view);
  vec3 across = normalize(cross(tangent, radial));
  float face = clamp(material.fiber_cross_section, -1.0, 1.0);
  float roughness = clamp(material.fiber_roughness, 0.15, 0.9);
  vec3 cylinder_normal = normalize(radial + across * face * 0.30 - tangent * 0.07);
  vec3 reflected = reflect(-view, cylinder_normal);

  // Two azimuthal samples broaden the environment highlight around the
  // cylinder while retaining the directional response along the shaft.
  vec3 spread = across * (0.30 + roughness * 0.55);
  highp vec3 reflection = 0.5 * (
      FiberEnvironment(normalize(reflected + spread), roughness) +
      FiberEnvironment(normalize(reflected - spread), roughness));
  highp vec3 transmission = FiberEnvironment(-view, min(0.93, roughness + 0.20));

  highp vec3 highlights = reflection * 0.37 + transmission *
      FiberTint(material.base_color.rgb) * clamp(material.fiber_transmission, 0.0, 1.0) * 0.30;
  highp vec3 radiance = direct + result.indirect_diffuse * 0.78 +
                       highlights * clamp(material.fiber_visibility, 0.0, 1.0) +
                       result.emissive;
  return vec4(radiance, 1.0) * result.alpha;
}
