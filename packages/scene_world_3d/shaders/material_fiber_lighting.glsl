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

// These are circular-cylinder lobes with normalized azimuthal distributions.
// A cosine distribution broadens reflection and internal reflection smoothly
// as radial roughness increases, without singularities at grazing angles.
float FiberAzimuth(float cosine, float concentration) {
  return (1.0 + concentration * cosine) * (0.5 / 3.14159265);
}

float FiberLongitudinal(float angle, float shift, float width) {
  float x = (angle - shift) / width;
  return exp(-0.5 * x * x) * (0.39894228 / width);
}

// Approximate absorption from eumelanin and pheomelanin concentrations.
vec3 FiberMelaninAbsorption(float concentration, float redness) {
  float pigment = -log(max(1.0 - clamp(concentration, 0.0, 1.0), 0.0001));
  vec3 eumelanin = vec3(0.506, 0.841, 1.653);
  vec3 pheomelanin = vec3(0.343, 0.733, 1.924);
  return pigment * mix(eumelanin, pheomelanin, clamp(redness, 0.0, 1.0));
}

vec3 FiberAbsorption(MaterialInputs material) {
  if (all(greaterThanEqual(material.fiber_absorption, vec3(0.0)))) {
    return material.fiber_absorption;
  }
  return -log(clamp(material.base_color.rgb, vec3(0.001), vec3(1.0))) * 0.58;
}

LightTerms CylinderFiberLight(MaterialInputs material, LightContext light) {
  vec3 axis = FiberAxis();
  float cos_angle = clamp(dot(axis, light.light_vector), -1.0, 1.0);
  float angle = asin(cos_angle) + asin(clamp(dot(axis, light.view), -1.0, 1.0));
  float azimuth = dot(FiberRadial(axis, light.view),
                      FiberRadial(axis, light.light_vector));
  float longitudinal = clamp(material.fiber_roughness, 0.08, 0.95);
  float radial = clamp(material.fiber_radial_roughness, 0.04, 1.0);
  float cuticle = clamp(material.fiber_cuticle_tilt, -0.3, 0.3);
  float ior = clamp(material.fiber_ior, 1.01, 2.5);
  float f0 = (ior - 1.0) / (ior + 1.0);
  f0 *= f0;
  float grazing = 1.0 - sqrt(max(1.0 - cos_angle * cos_angle, 0.0));
  float fresnel = f0 + (1.0 - f0) * pow(grazing, 5.0);
  float passage = (1.0 - fresnel) * (1.0 - fresnel) *
                  clamp(material.fiber_transmission, 0.0, 1.0);
  vec3 attenuation = exp(-2.0 * FiberAbsorption(material));
  float reflection = FiberLongitudinal(angle, -2.0 * cuticle, longitudinal) *
                     FiberAzimuth(azimuth, 1.0 - radial);
  float transmission = FiberLongitudinal(angle, cuticle, longitudinal * 0.75) *
                       FiberAzimuth(-azimuth, 1.0 - radial * 0.7);
  float medulla = clamp(material.fiber_medulla_scatter, 0.0, 1.0);
  float core_scatter = FiberLongitudinal(angle, 0.0, longitudinal * 2.0) *
                       FiberAzimuth(-azimuth, 0.16);
  transmission = mix(transmission, core_scatter, medulla);
  float internal = FiberLongitudinal(angle, 4.0 * cuticle, longitudinal * 1.5) *
                   FiberAzimuth(azimuth, (1.0 - radial) * 0.75);

  // The face gate in surface lighting is inappropriate for transmission
  // through a fiber. Keep the opaque shadow and light falloff instead.
  vec3 irradiance = light.type < 0.5
      ? light.color * light.shadow * light.contact_shadow
      : light.radiance;
  float depth = light.type < 0.5 ? max(material.fiber_coat_depth, 0.0) : 0.0;
  float visibility = exp(-depth);
  float spread = (1.0 - visibility) * exp(-0.24 * depth);
  float across = sqrt(max(1.0 - cos_angle * cos_angle, 0.0));
  LightTerms terms;
  terms.specular = irradiance * across * visibility *
      (vec3(fresnel * reflection) + passage * attenuation *
       (transmission + fresnel * attenuation * internal)) + light.area_specular;
  terms.diffuse = irradiance * across * spread *
      clamp(material.fiber_coat_scatter, 0.0, 1.0) * attenuation * 0.22 +
      light.area_diffuse;
  return terms;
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

  if (material.fiber_use_cylinder) return CylinderFiberLight(material, light);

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

  vec3 tint = material.fiber_use_cylinder
      ? exp(-2.0 * FiberAbsorption(material)) : FiberTint(material.base_color.rgb);
  highp vec3 highlights = reflection * 0.37 + transmission *
      tint * clamp(material.fiber_transmission, 0.0, 1.0) * 0.30;
  highp vec3 radiance = direct + result.indirect_diffuse * 0.78 +
                       highlights * clamp(material.fiber_visibility, 0.0, 1.0) +
                       result.emissive;
  return vec4(radiance, 1.0) * result.alpha;
}
