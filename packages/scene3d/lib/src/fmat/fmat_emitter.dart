// Emits standard GLSL and a metadata sidecar from a parsed [FmatDocument].
//
// The emitted fragment shader composes the engine framework includes, a
// generated `MaterialParams` uniform block plus sampler declarations, the
// author's verbatim `Surface()` body, and a generated `main()`. The sidecar
// records each parameter's type, default, and hint so the runtime can offer
// type-checked, name-based parameter setting (offsets come from shader
// reflection at load time; the sidecar supplies the types reflection does not
// expose).

import 'package:scene3d/src/fmat/fmat_ast.dart';

/// The GLSL uniform block name the runtime binds custom parameters through.
const String kMaterialParamsBlock = 'MaterialParams';

/// The GLES-fold-safe instance name for [kMaterialParamsBlock].
const String kMaterialParamsInstance = 'material_params';

/// The uniform block a generated velocity vertex variant reads the material
/// parameters of this frame and the last one from, so one draw runs a `.fmat`
/// `Vertex()` hook at both.
const String kVelocityMaterialParamsBlock = 'VelocityMaterialParams';

/// The uniform block a generated vertex variant declares to keep the mesh
/// vertex inputs live (see the body includes). The runtime binds it to zero,
/// so it has no effect; it exists only so the optimizer cannot strip a
/// declared vertex attribute when a `Vertex()` hook fully replaces the stage
/// outputs (which would break shader reflection).
const String kVertexKeepAliveBlock = 'VertexKeepAlive';

/// The GLES-fold-safe instance name for [kVertexKeepAliveBlock].
const String kVertexKeepAliveInstance = 'vertex_keep_alive';

/// The uniform block a generated fragment declares to keep the `MaterialParams`
/// block live when `Surface()` reads no parameter (e.g. a material whose
/// parameters are used only in its `Vertex()` stage). The runtime binds it to
/// zero, so it has no effect; without it the optimizer strips the unreferenced
/// block, its uniform slot is then absent, and binding the parameters crashes
/// the Metal backend.
const String kFragmentKeepAliveBlock = 'FragmentKeepAlive';

/// The GLES-fold-safe instance name for [kFragmentKeepAliveBlock].
const String kFragmentKeepAliveInstance = 'fragment_keep_alive';

/// The framework varying schema version recorded in sidecars. Bumped whenever
/// standard varyings in material_varyings.glsl or material_vertex.glsl change.
const int kFrameworkVaryingSchemaVersion = 2;

/// The engine vertex variants a material with a `vertex { }` block generates a
/// shader for, mapping the sidecar key the runtime selects by to the shared
/// body include that variant reuses. The keys correspond to the geometry a
/// draw uses: `unskinned` for static meshes, `skinned` for skinned meshes,
/// `depth` for the position-only shadow-map / depth-prepass pass, and
/// `velocity` for the motion-vector pass (evaluating the hook at both the
/// current and previous frame's parameters and transform). A hook that does
/// not displace gets no `velocity` variant.
const Map<String, String> kVertexVariants = <String, String>{
  'unskinned': 'flutter_scene_unskinned_body.glsl',
  'skinned': 'flutter_scene_skinned_body.glsl',
  'depth': 'flutter_scene_unskinned_depth_body.glsl',
  'velocity': 'flutter_scene_velocity_fmat_body.glsl',
};

const Map<String, String> _vertexVariantEntrySuffix = <String, String>{
  'unskinned': 'UnskinnedVertex',
  'skinned': 'SkinnedVertex',
  'depth': 'UnskinnedDepthVertex',
  'velocity': 'VelocityVertex',
};

/// The shader-bundle entry name for [material]'s [variant] vertex shader (one
/// of the keys in [kVertexVariants]).
String vertexVariantEntryName(FmatDocument material, String variant) =>
    '${material.name}${_vertexVariantEntrySuffix[variant]}';

/// Writes the custom-varying declarations for [material] into [sb], as `in`
/// (fragment stage) or `out` (vertex stage). They are matched across stages by
/// name, like the engine's standard `v_*` varyings. With [plain], they are
/// declared as ordinary globals instead, for a variant (velocity) whose
/// fragment stage has no matching inputs.
void _writeVaryings(
  StringBuffer sb,
  FmatDocument material,
  String direction, {
  bool plain = false,
}) {
  if (material.varyings.isEmpty) return;
  sb.writeln(
    plain
        ? '// Custom interpolants (globals; the velocity fragment reads none).'
        : '// Custom interpolants (vertex Vertex() -> fragment Surface()).',
  );
  for (final v in material.varyings) {
    sb.writeln(
      plain
          ? '${v.type.glslType} ${v.name};'
          : '$direction ${v.type.glslType} ${v.name};',
    );
  }
  sb.writeln();
}

/// The instance attributes [material]'s fragment stage reads, in declared
/// order. Only these get an interpolant, so a material whose attributes drive
/// the vertex stage alone pays no varying slots. The whole-word check errs
/// toward forwarding when unsure, which costs a slot rather than a compile
/// error.
List<FmatInstanceAttribute> forwardedInstanceAttributes(FmatDocument material) {
  if (material.instanceAttributes.isEmpty) return const [];
  return [
    for (final a in material.instanceAttributes)
      if (RegExp(
        '\\b${RegExp.escape(a.accessorName)}\\b',
      ).hasMatch(material.fragmentSource))
        a,
  ];
}

/// Writes the fragment stage's instance-attribute interpolants and accessors
/// into [sb]. `Surface()` reads each attribute through `GetInstance<Name>()`,
/// matching how it reads every other engine input.
void _writeInstanceAccessors(StringBuffer sb, FmatDocument material) {
  final forwarded = forwardedInstanceAttributes(material);
  if (forwarded.isEmpty) return;
  sb.writeln('// Per-instance attributes forwarded by the vertex stage.');
  for (final a in forwarded) {
    sb.writeln('in ${a.type.glslType} ${a.varyingName};');
  }
  for (final a in forwarded) {
    sb.writeln(
      '${a.type.glslType} ${a.accessorName}() { return ${a.varyingName}; }',
    );
  }
  sb.writeln();
}

/// Emits the fragment shader GLSL for [material].
///
/// [defines] are written after the generated-file banner and before framework
/// includes.
/// Selects the cubemap prefiltered-radiance layout. Only the selected
/// layout's sampler is declared, so a material that samples the environment
/// ships one entry per layout and the runtime picks the one matching the
/// bound environment.
///
/// This doubles the entries a material that samples the environment
/// contributes. TODO(radiance-layout): remove it with the define in
/// `texture.glsl` once the engine's combined-limit validation is in every
/// supported stable, which halves those entries again.
const String kRadianceCubeDefine = 'FLUTTER_SCENE_RADIANCE_CUBE';

/// Worst-case engine fragment sampler count declared by the emitted fragment
/// shader for [domain], [shadingModel], [blending], [engineInputs],
/// [environmentLighting], and [useEnvironment].
///
/// Mirrors the exact `#define`s and `#include`s emitted by
/// [emitFragmentShader] and [_emitSkyFragmentShader] so parser budget checks
/// and emitted shaders stay in lockstep.
int engineFragmentSamplerCount({
  required FmatDomain domain,
  required FmatShadingModel shadingModel,
  required FmatBlending blending,
  required Iterable<String> engineInputs,
  required bool environmentLighting,
  required bool useEnvironment,
}) {
  if (domain == FmatDomain.sky) {
    return useEnvironment ? 1 : 0;
  }
  // The draw's own texture.
  if (domain == FmatDomain.canvas) return 1;
  var count = 0;
  final skipSsao =
      engineInputs.contains('filtered_scene_color') || !environmentLighting;
  if (shadingModel == FmatShadingModel.lit ||
      shadingModel == FmatShadingModel.physical) {
    // prefiltered_radiance, brdf_lut, irradiance_field (or lightmap),
    // prefiltered_radiance_b when FLUTTER_SCENE_CUSTOM_AMBIENT is not defined.
    if (environmentLighting) count += 4;
    // shadow_map, optional ssao_texture, punctual_lights, punctual_index.
    count += 1;
    if (!skipSsao) count += 1;
    count += 2;
  } else if (shadingModel == FmatShadingModel.shadowCatcher) {
    // shadow_map, optional ssao_texture, punctual_lights, punctual_index.
    count += 1;
    if (!skipSsao) count += 1;
    count += 2;
  }
  final minMaxEmulation =
      blending == FmatBlending.min || blending == FmatBlending.max;
  if (engineInputs.contains('scene_color') ||
      engineInputs.contains('filtered_scene_color') ||
      minMaxEmulation) {
    count += 1;
  }
  if (engineInputs.contains('filtered_scene_color')) {
    count += 1;
  }
  if (engineInputs.contains('scene_depth')) {
    count += 1;
  }
  if (engineInputs.contains('planar_reflection')) {
    count += 1;
  }
  return count;
}

/// Whether [material] declares the prefiltered-radiance sampler, and so needs
/// an entry per radiance layout. A shadow catcher never samples the
/// environment (its generated `main()` skips `EvaluateLighting`, so the
/// radiance samplers are compiled out), so it ships no cube twin.
bool materialSamplesEnvironment(FmatDocument material) =>
    switch (material.shadingModel) {
      FmatShadingModel.unlit ||
      FmatShadingModel.shadowCatcher => material.useEnvironment,
      _ => material.environmentLighting,
    };

/// The bundle entry name of [entryName]'s cubemap-radiance twin.
String radianceCubeEntryName(String entryName) => '${entryName}Cube';

/// Declares the baked-lightmap sampler and swaps the SH diffuse ambient for
/// it. The sampler exists only in these entries, and it displaces
/// `sh_coefficients` rather than extending the sampler set, so a lightmap
/// entry costs the same texture units as its plain twin.
///
/// This doubles the entries of every material it is generated for, so it is
/// generated only where a lightmap is expected (see
/// `buildBundledPhysicalMaterials`).
///
/// TODO(lightmap-fmat): let a user `.fmat` opt into the axis (a declared
/// feature, so a material that wants a bake pays the entries and the rest do
/// not), which needs a runtime path to set the slot on a
/// `FmatMaterial`.
const String kLightmapDefine = 'FLUTTER_SCENE_LIGHTMAP';

/// Compiles the surface debug views into a material's shaded entries (see
/// `material_debug.glsl`). Without it a material draws through the fallback
/// debug shader while a view is active.
const String kDebugViewsDefine = 'FLUTTER_SCENE_DEBUG_VIEWS';

/// The bundle entry name of [entryName]'s baked-lightmap twin.
String lightmapEntryName(String entryName) => '${entryName}Lightmap';

/// Compiles parallax occlusion into a material's shaded entries (see
/// `shaders/parallax.glsl`), declaring the engine's `ParallaxInfo` block.
const String kParallaxOcclusionDefine = 'FLUTTER_SCENE_PARALLAX_OCCLUSION';

/// The bundle entry name of [entryName]'s parallax occlusion twin.
String parallaxEntryName(String entryName) => '${entryName}Parallax';

/// Compiles a material's text variant (see `FmatDocument.text`), which
/// shades glyph quads: `text.glsl` is included, `Surface()` can test for it,
/// and the output is multiplied by glyph coverage.
const String kTextDefine = 'FLUTTER_SCENE_TEXT';

/// The bundle entry name of [entryName]'s text variant.
String textEntryName(String entryName) => '${entryName}Text';

/// Whether the material described by sidecar [metadata] samples the
/// environment, and so ships a [radianceCubeEntryName] twin.
bool sidecarSamplesEnvironment(Map<String, Object?> metadata) =>
    switch (metadata['shading_model']) {
      'unlit' || 'shadowCatcher' => metadata['use_environment'] == true,
      _ => metadata['environment_lighting'] != false,
    };

const _lightingHookDefines = {
  'Light': 'FLUTTER_SCENE_HOOK_LIGHT',
  'Ambient': 'FLUTTER_SCENE_HOOK_AMBIENT',
  'Composite': 'FLUTTER_SCENE_HOOK_COMPOSITE',
};

final _lightingHookPattern = RegExp(
  r'(?:^|[\s;}])(?:highp\s+)?(LightTerms|void|vec4)\s+(Light|Ambient|Composite)\s*\(',
  multiLine: true,
);

/// The optional lighting hooks a lit fragment source defines: `Light()`,
/// `Ambient()`, and `Composite()` (see shaders/material_lighting.glsl).
Set<String> lightingHooksIn(String fragmentSource) {
  const signatures = {
    'Light': 'LightTerms',
    'Ambient': 'void',
    'Composite': 'vec4',
  };
  final hooks = <String>{};
  for (final m in _lightingHookPattern.allMatches(fragmentSource)) {
    if (signatures[m.group(2)] == m.group(1)) hooks.add(m.group(2)!);
  }
  return hooks;
}

final _shadowTransmissionHookPattern = RegExp(
  r'(?:^|[\s;}])vec3\s+ShadowTransmission\s*\(\s*(?:void\s*)?\)',
  multiLine: true,
);

/// Whether [material]'s fragment source defines `vec3 ShadowTransmission()`,
/// the light a translucent surface lets through to what it shadows, and the
/// material is one that can cast it (a translucent surface that is not a
/// shadow catcher).
bool materialHasShadowTransmission(FmatDocument material) =>
    material.domain == FmatDomain.surface &&
    material.blending != FmatBlending.opaque &&
    material.shadingModel != FmatShadingModel.shadowCatcher &&
    _shadowTransmissionHookPattern.hasMatch(_codeOnly(material.fragmentSource));

/// The bundle entry name of [material]'s shadow transmission fragment.
String shadowTransmissionEntryName(FmatDocument material) =>
    '${material.name}ShadowTransmission';

/// [fragmentSource] keeping only the function definitions [root] can
/// reach. Every other one (the lighting hooks, and anything only they call)
/// is blanked to spaces from its first token through its body, since a depth
/// surface never calls them and does not declare the lighting types and
/// functions they may use. Newlines stay, so `#line` still maps compiler
/// errors to the `.fmat` source.
String _reachableSource(String fragmentSource, [String root = 'Surface']) {
  final code = _codeOnly(fragmentSource);
  final definitions = _functionDefinitions(code);
  final byName = _definitionsByName(definitions);
  if (!byName.containsKey(root)) return fragmentSource;
  final reachable = _reachableFrom(code, byName, [root]);
  return _blankDefinitions(
    fragmentSource,
    definitions.where((d) => !reachable.contains(d.name)),
  );
}

/// [fragmentSource] without `ShadowTransmission()` and whatever only it
/// calls, for the entries that never run the hook. It is written for a
/// light's view, so it may use what those entries do not declare.
String _withoutShadowTransmissionHook(String fragmentSource) {
  final code = _codeOnly(fragmentSource);
  final definitions = _functionDefinitions(code);
  final byName = _definitionsByName(definitions);
  if (!byName.containsKey('ShadowTransmission')) return fragmentSource;
  final hookOnly = _reachableFrom(code, byName, ['ShadowTransmission']);
  // What anything else reaches stays, even when the hook calls it too.
  final kept = _reachableFrom(
    code,
    byName,
    byName.keys.where((name) => !hookOnly.contains(name)),
  );
  return _blankDefinitions(
    fragmentSource,
    definitions.where(
      (d) => hookOnly.contains(d.name) && !kept.contains(d.name),
    ),
  );
}

Map<String, List<_FunctionDefinition>> _definitionsByName(
  List<_FunctionDefinition> definitions,
) {
  final byName = <String, List<_FunctionDefinition>>{};
  for (final definition in definitions) {
    (byName[definition.name] ??= []).add(definition);
  }
  return byName;
}

// The functions [roots] call, directly or through others, themselves
// included.
Set<String> _reachableFrom(
  String code,
  Map<String, List<_FunctionDefinition>> byName,
  Iterable<String> roots,
) {
  final reachable = <String>{};
  final pending = roots.toList();
  while (pending.isNotEmpty) {
    final name = pending.removeLast();
    if (!reachable.add(name)) continue;
    for (final definition in byName[name]!) {
      final body = code.substring(definition.bodyStart, definition.end);
      for (final call in _callPattern.allMatches(body)) {
        final callee = call.group(1)!;
        if (byName.containsKey(callee)) pending.add(callee);
      }
    }
  }
  return reachable;
}

// [source] with each of [definitions] turned to spaces, newlines kept.
String _blankDefinitions(
  String source,
  Iterable<_FunctionDefinition> definitions,
) {
  final chars = source.split('');
  for (final definition in definitions) {
    for (var i = definition.start; i < definition.end; i++) {
      if (chars[i] != '\n') chars[i] = ' ';
    }
  }
  return chars.join();
}

final _callPattern = RegExp(r'\b([A-Za-z_]\w*)\s*\(');
final _identifierStart = RegExp(r'[A-Za-z_]');
final _identifierPart = RegExp(r'\w');

/// One top-level function definition: from its first token ([start]) to just
/// past its closing brace ([end]), with its body opening at [bodyStart].
typedef _FunctionDefinition = ({
  String name,
  int start,
  int bodyStart,
  int end,
});

/// [source] with comments and preprocessor lines turned to spaces, newlines
/// kept, so offsets match and only code is parsed.
String _codeOnly(String source) {
  final out = source.split('');
  var i = 0;
  var lineStart = true;
  while (i < source.length) {
    final c = source[i];
    if (source.startsWith('//', i) || (lineStart && c == '#')) {
      // A preprocessor line or line comment runs to the end of the line,
      // including a backslash continuation.
      while (i < source.length && source[i] != '\n') {
        if (source[i] == '\\' && i + 1 < source.length) out[i++] = ' ';
        out[i++] = ' ';
      }
      continue;
    }
    if (source.startsWith('/*', i)) {
      final close = source.indexOf('*/', i + 2);
      final end = close < 0 ? source.length : close + 2;
      for (; i < end; i++) {
        if (source[i] != '\n') out[i] = ' ';
      }
      continue;
    }
    if (c == '\n') {
      lineStart = true;
    } else if (c != ' ' && c != '\t' && c != '\r') {
      lineStart = false;
    }
    i++;
  }
  return out.join();
}

/// The top-level function definitions in [code] (see [_codeOnly]). A name
/// followed by a parameter list and then a body at brace depth 0 is one;
/// prototypes, global initializers, and layout qualifiers are not.
List<_FunctionDefinition> _functionDefinitions(String code) {
  final definitions = <_FunctionDefinition>[];
  var depth = 0;
  // Just past the last top-level `;` or `}`, where a definition's leading
  // qualifiers and return type begin.
  var boundary = 0;
  var i = 0;
  while (i < code.length) {
    final c = code[i];
    if (c == '{') {
      depth++;
      i++;
      continue;
    }
    if (c == '}') {
      depth--;
      i++;
      if (depth == 0) boundary = i;
      continue;
    }
    if (depth == 0 && c == ';') {
      boundary = ++i;
      continue;
    }
    if (depth != 0 || !_identifierStart.hasMatch(c)) {
      i++;
      continue;
    }
    final nameStart = i;
    while (i < code.length && _identifierPart.hasMatch(code[i])) {
      i++;
    }
    final name = code.substring(nameStart, i);
    var j = i;
    while (j < code.length && code[j].trim().isEmpty) {
      j++;
    }
    if (j >= code.length || code[j] != '(') continue;
    var parens = 0;
    for (; j < code.length; j++) {
      if (code[j] == '(') parens++;
      if (code[j] == ')' && --parens == 0) break;
    }
    j++;
    while (j < code.length && code[j].trim().isEmpty) {
      j++;
    }
    if (j >= code.length || code[j] != '{') {
      i = j;
      continue;
    }
    final bodyStart = j;
    var braces = 0;
    for (; j < code.length; j++) {
      if (code[j] == '{') braces++;
      if (code[j] == '}' && --braces == 0) break;
    }
    if (j >= code.length) break;
    var start = boundary;
    while (start < nameStart && code[start].trim().isEmpty) {
      start++;
    }
    definitions.add((
      name: name,
      start: start,
      bodyStart: bodyStart,
      end: j + 1,
    ));
    i = boundary = j + 1;
  }
  return definitions;
}

/// Whether [material] ships its own depth-pass fragments for every depth pass:
/// an opaque cutout (`alpha_to_coverage` or `alpha_hash`) or `effects_depth`
/// material whose shader reads no engine scene inputs.
bool materialHasDepthSurface(FmatDocument material) =>
    (material.alphaToCoverage ||
        material.alphaHash ||
        material.effectsDepth ||
        material.writesDepthOverride) &&
    material.engineInputs.isEmpty;

/// Which depth-pass fragments [material] emits. Cutouts, `effects_depth`, and
/// depth-overriding materials emit all three depth passes. Opaque lit/physical
/// surface materials that opt in via `depth_normal_surface: true` (with no
/// engine scene inputs) emit `linearDepthNormal` so the depth+normal prepass
/// carries their per-pixel bump normals, roughness, metallic, and base color
/// for SSR and SSGI.
List<DepthSurfaceKind> materialDepthSurfaceKinds(FmatDocument material) {
  if (materialHasDepthSurface(material)) {
    return DepthSurfaceKind.values;
  }
  if (material.depthNormalSurface &&
      material.domain == FmatDomain.surface &&
      material.blending == FmatBlending.opaque &&
      (material.shadingModel == FmatShadingModel.lit ||
          material.shadingModel == FmatShadingModel.physical) &&
      material.engineInputs.isEmpty &&
      !_fragmentReadsEngineEnvironment(material.fragmentSource)) {
    return const [DepthSurfaceKind.linearDepthNormal];
  }
  return const [];
}

final RegExp _engineEnvAccessPattern = RegExp(
  r'\b(prefiltered_radiance|SampleRadianceEnv|SampleEnvironment|irradiance_field)\b',
);

bool _fragmentReadsEngineEnvironment(String fragmentSource) =>
    _engineEnvAccessPattern.hasMatch(fragmentSource);

/// The bundle entry name of [material]'s depth-pass fragment for [kind].
String depthSurfaceEntryName(FmatDocument material, DepthSurfaceKind kind) =>
    '${material.name}${kind.suffix}';

/// Emits the fragment GLSL of [material], with each of [defines] defined
/// ahead of it. [depthSurface] asks for one of its depth passes, [text] for
/// the variant that shades glyph quads, and [shadowTransmission] for the one
/// that writes `ShadowTransmission()` into a light's transmission tile.
///
/// With [fixedFeatures], the material's features in it are compiled in and
/// its others out, for a variant built for one definition. Without, each
/// feature follows the hidden parameter the runtime sets from the material's
/// definition, so one shader draws every definition.
String emitFragmentGlsl(
  FmatDocument material, {
  Iterable<String> defines = const [],
  DepthSurfaceKind? depthSurface,
  bool text = false,
  bool shadowTransmission = false,
  Set<String>? fixedFeatures,
}) {
  assert(!shadowTransmission || depthSurface == null);
  if (material.domain == FmatDomain.sky) {
    return _emitSkyGlsl(
      material,
      defines: defines,
      fixedFeatures: fixedFeatures,
    );
  }
  if (material.domain == FmatDomain.canvas) {
    return emitCanvasGlsl(
      material,
      CanvasMaterialOutput.color,
      fixedFeatures: fixedFeatures,
    );
  }
  final sb = StringBuffer();
  final lit = material.shadingModel != FmatShadingModel.unlit;
  // A light's view has no scene color or depth to offer, so the transmission
  // entry declares none of the scene inputs and the hook cannot read them.
  final engineInputs = shadowTransmission
      ? const <String>[]
      : material.engineInputs;

  sb.writeln(
    '// Generated from a .fmat material by flutter_scene. '
    'Do not edit.',
  );
  if (material.writesDepthOverride) {
    sb.writeln('#define FLUTTER_SCENE_DEPTH_OVERRIDE');
  }
  for (final define in defines) {
    sb.writeln('#define $define');
  }
  if (text) sb.writeln('#define $kTextDefine');
  if (material.shadingModel == FmatShadingModel.physical) {
    sb.writeln('#define FLUTTER_SCENE_PHYSICAL_MATERIAL');
  }
  if (material.shadingModel == FmatShadingModel.shadowCatcher) {
    sb.writeln('#define FLUTTER_SCENE_SHADOW_CATCHER');
  }
  // A text variant trades the SSAO sampler for its glyph data, which keeps
  // it inside the lit sampler budget.
  if (text ||
      engineInputs.contains('filtered_scene_color') ||
      !material.environmentLighting) {
    sb.writeln('#define FLUTTER_SCENE_SKIP_SSAO');
  }
  if (!material.environmentLighting) {
    sb.writeln('#define FLUTTER_SCENE_CUSTOM_AMBIENT');
  }
  if (!material.directionalLight) {
    sb.writeln('#define FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT');
  }
  // A depth surface of a lit material runs only Surface(), so it carries none
  // of the lighting framework. Every resource it declares and never reads is
  // reflected at set 0, binding 0, where on Vulkan it collides with the vertex
  // stage's FrameInfo and the draw is dropped, and where the WGSL sidecar
  // cannot match it to Tint's bindings.
  final surfaceOnly = (depthSurface != null || shadowTransmission) && lit;
  if (lit &&
      material.shadingModel != FmatShadingModel.shadowCatcher &&
      !surfaceOnly) {
    for (final hook in lightingHooksIn(material.fragmentSource)) {
      sb.writeln('#define ${_lightingHookDefines[hook]}');
    }
  }
  // Compile the scene-input samplers and their accessors in or out by what the
  // material declares (see material_scene_inputs.glsl); a declared-but-unread
  // resource has backend-dependent liveness, so it is never a bind-time choice.
  // `blending: min|max` also compiles in `scene_opaque_color` so backends
  // without hardware min/max blend can emulate it against the scene snapshot.
  final minMaxEmulation =
      depthSurface == null &&
      !shadowTransmission &&
      (material.blending == FmatBlending.min ||
          material.blending == FmatBlending.max);
  var emittedSceneColorDefine = false;
  for (final input in engineInputs) {
    final define = _engineInputDefines[input];
    if (define != null) {
      sb.writeln('#define $define');
      if (define == 'FLUTTER_SCENE_SCENE_COLOR') emittedSceneColorDefine = true;
    }
  }
  if (minMaxEmulation && !emittedSceneColorDefine) {
    sb.writeln('#define FLUTTER_SCENE_SCENE_COLOR');
  }
  // Fragment math defaults to mediump; the engine includes opt positions,
  // coordinates, and depth back into highp (see shaders/PRECISION.md). The
  // material body below inherits the default like any engine source, and the
  // define lets an include that runs in highp restore it.
  sb.writeln('#define FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION mediump');
  sb.writeln('precision mediump float;');
  sb.writeln('precision highp int;');
  if (!lit &&
      material.shadingModel != FmatShadingModel.shadowCatcher &&
      (!material.useEnvironment || shadowTransmission)) {
    // An unlit material that never samples the engine environment must not
    // carry texture.glsl's RadianceLayoutInfo block. Nothing binds it (see
    // FmatMaterial.bind), and a fragment-stage uniform block that no
    // draw writes is reflected at set 0 / binding 0, where it collides with
    // the vertex stage's FrameInfo. GLES resolves uniforms per stage and
    // ignores the clash; Vulkan builds one descriptor set layout for both
    // stages, so the duplicate binding makes every draw with the material
    // disappear.
    sb.writeln('#define FLUTTER_SCENE_NO_ENGINE_RADIANCE');
  } else if (surfaceOnly &&
      material.shadingModel != FmatShadingModel.shadowCatcher) {
    // The lit model reads the environment only through the lighting it skips.
    sb.writeln('#define FLUTTER_SCENE_NO_ENGINE_RADIANCE');
  } else if (!material.environmentLighting) {
    // `environment_lighting: false` compiles the environment out of the lit
    // model (FLUTTER_SCENE_CUSTOM_AMBIENT), so nothing reads or binds the
    // block and it collides with FrameInfo the same way.
    sb.writeln('#define FLUTTER_SCENE_NO_ENGINE_RADIANCE');
  }
  sb.writeln('#include <material_varyings.glsl>');
  if (text) sb.writeln('#include <text.glsl>');
  sb.writeln('#include <pbr.glsl>');
  if (material.shadingModel != FmatShadingModel.shadowCatcher) {
    sb.writeln('#include <texture.glsl>');
  }
  sb.writeln('#include <normals.glsl>');
  // The parallax helpers, for the entries built with parallax occlusion. A
  // material that calls them itself includes parallax.glsl in its source.
  sb.writeln('#ifdef $kParallaxOcclusionDefine');
  sb.writeln('#include <parallax.glsl>');
  sb.writeln('#endif');
  sb.writeln('#include <material_inputs.glsl>');
  sb.writeln('#include <material_debug.glsl>');
  // Only the color entry writes coverage. A depth surface cuts with discard
  // instead, and must not even declare the sample mask: an output it never
  // writes reaches Vulkan and WebGPU as a mask of 0, dropping every sample.
  // A text entry's glyph coverage takes its place.
  final alphaToCoverage = material.alphaToCoverage && !text;
  if (alphaToCoverage && depthSurface == null && !shadowTransmission) {
    sb.writeln('#include <material_coverage.glsl>');
  }
  if (material.alphaHash) {
    sb.writeln('#include <alpha_hash.glsl>');
  }
  if (surfaceOnly) {
    // FragInfo and the scene-input accessors Surface() may read, without the
    // lighting samplers, RadianceLayoutInfo, or FogInfo.
    sb.writeln('#include <material_scene_inputs.glsl>');
  } else if (material.shadingModel == FmatShadingModel.shadowCatcher) {
    // The catcher samples the shadow atlas and occlusion chain but never
    // evaluates the lighting, so it takes the engine bindings plus the
    // sampling utilities without the full framework (whose dead code would
    // keep the image-based-lighting samplers in the binding surface).
    sb.writeln('#include <material_engine_lighting.glsl>');
    sb.writeln('#include <material_shadow_sampling.glsl>');
  } else if (lit) {
    sb.writeln('#include <material_engine_lighting.glsl>');
    sb.writeln('#include <material_lighting.glsl>');
  } else if (engineInputs.isNotEmpty || minMaxEmulation || shadowTransmission) {
    // An unlit material with engine inputs (or min/max blend emulation) takes
    // the FragInfo block and the scene-input accessors without any of the
    // lighting samplers. The block costs no texture unit.
    sb.writeln('#include <material_scene_inputs.glsl>');
  }
  sb.writeln();

  // Custom interpolants the vertex stage wrote, read by name in Surface().
  _writeVaryings(sb, material, 'in');
  _writeInstanceAccessors(sb, material);

  final uniforms = material.uniformParameters.toList();
  final samplers = material.fragmentSamplerParameters.toList();
  if (uniforms.isNotEmpty) {
    // The vertex stage declares the same block at its highp default, and a
    // block shared by both stages must match member precision to link on
    // WebGL2, so the members stay highp under the fragment mediump default.
    sb.writeln('uniform $kMaterialParamsBlock {');
    for (final p in uniforms) {
      sb.writeln('  highp ${p.type.glslType} ${p.name};');
    }
    sb.writeln('}');
    sb.writeln('$kMaterialParamsInstance;');
    sb.writeln();
  }
  _writeFeatureSymbols(sb, material, fixedFeatures);
  if (uniforms.isNotEmpty ||
      samplers.isNotEmpty ||
      engineInputs.isNotEmpty ||
      material.writesDepthOverride ||
      minMaxEmulation) {
    // Bound to zero by the runtime; main() folds the parameters and the engine
    // scene inputs into a term multiplied by it so no declared resource can be
    // optimized out (the runtime binds them all unconditionally, and binding an
    // optimized-out uniform or sampler is unsafe).
    sb.writeln('uniform $kFragmentKeepAliveBlock { vec4 keep_alive; }');
    sb.writeln('$kFragmentKeepAliveInstance;');
    sb.writeln();
  }
  if (material.writesDepthOverride) {
    sb.writeln('// Active pass view-projection (camera in color/depth passes,');
    sb.writeln('// light in shadow passes) and linear-depth recovery terms.');
    sb.writeln('uniform PassDepthInfo {');
    sb.writeln('  highp mat4 view_projection;');
    sb.writeln('  highp vec4 depth_params;');
    sb.writeln('} pass_depth_info;');
    sb.writeln('highp mat4 GetPassViewProjection() {');
    sb.writeln('  return pass_depth_info.view_projection;');
    sb.writeln('}');
    sb.writeln();
  }

  // TODO(fmat-sampler-precision): Let a sampler parameter ask for highp. These
  // take the stage's mediump default, which rounds a depth or data texture on
  // mobile GPUs.
  for (final p in samplers) {
    sb.writeln('uniform ${p.type.glslType} ${p.name};');
  }
  if (samplers.isNotEmpty) sb.writeln();

  // The roughness-filtered scene-color atlas, sampled through
  // GetSceneColorFiltered. Its sampler follows scene_opaque_color, which the
  // shared include declared above.
  if (engineInputs.contains('filtered_scene_color')) {
    sb.writeln('#include <filtered_scene_color.glsl>');
    sb.writeln();
  }
  if (engineInputs.contains('planar_reflection')) {
    sb.writeln("// This surface's planar reflection capture (linear HDR),");
    sb.writeln('// with the view-projection that rendered it.');
    sb.writeln('uniform sampler2D planar_reflection;');
    sb.writeln('uniform PlanarReflectionInfo {');
    sb.writeln('  mat4 view_projection;');
    sb.writeln('  vec4 params; // x: bound, y: max mip, z: max roughness');
    sb.writeln('}');
    sb.writeln('planar_reflection_info;');
    sb.writeln('// The mirrored scene color reflected at this fragment. a is');
    sb.writeln('// 1 when a capture is bound this draw and 0 otherwise (no');
    sb.writeln('// reflector routed one, or the draw is inside a capture);');
    sb.writeln('// fall back to the environment reflection at a == 0.');
    sb.writeln('vec4 GetPlanarReflection() {');
    sb.writeln('  if (planar_reflection_info.params.x < 0.5) {');
    sb.writeln('    return vec4(0.0);');
    sb.writeln('  }');
    sb.writeln('  vec4 clip = planar_reflection_info.view_projection *');
    sb.writeln('      vec4(GetWorldPosition(), 1.0);');
    sb.writeln('  if (clip.w <= 0.0) {');
    sb.writeln('    return vec4(0.0);');
    sb.writeln('  }');
    sb.writeln('  vec2 uv = vec2(0.5 + 0.5 * clip.x / clip.w,');
    sb.writeln('                 0.5 - 0.5 * clip.y / clip.w);');
    sb.writeln('  uv = clamp(uv, vec2(0.001), vec2(0.999));');
    sb.writeln('  return vec4(texture(planar_reflection, uv).rgb, 1.0);');
    sb.writeln('}');
    sb.writeln('// Roughness-blurred planar reflection. Samples the filtered');
    sb.writeln('// mip chain when enabled on the reflector and fades alpha');
    sb.writeln('// out cleanly as roughness approaches maxRoughness.');
    sb.writeln('vec4 GetPlanarReflection(float roughness) {');
    sb.writeln('  if (planar_reflection_info.params.x < 0.5) {');
    sb.writeln('    return vec4(0.0);');
    sb.writeln('  }');
    sb.writeln('  float max_rough = planar_reflection_info.params.z;');
    sb.writeln('  float r = clamp(roughness, 0.0, 1.0);');
    sb.writeln('  float fade = max_rough < 0.999');
    sb.writeln('      ? 1.0 - smoothstep(max_rough * 0.75, max_rough, r)');
    sb.writeln('      : 1.0;');
    sb.writeln('  if (fade <= 0.0) {');
    sb.writeln('    return vec4(0.0);');
    sb.writeln('  }');
    sb.writeln('  vec4 clip = planar_reflection_info.view_projection *');
    sb.writeln('      vec4(GetWorldPosition(), 1.0);');
    sb.writeln('  if (clip.w <= 0.0) {');
    sb.writeln('    return vec4(0.0);');
    sb.writeln('  }');
    sb.writeln('  vec2 uv = vec2(0.5 + 0.5 * clip.x / clip.w,');
    sb.writeln('                 0.5 - 0.5 * clip.y / clip.w);');
    sb.writeln('  uv = clamp(uv, vec2(0.001), vec2(0.999));');
    sb.writeln('  float max_mip = planar_reflection_info.params.y;');
    sb.writeln('  vec3 rgb = max_mip > 0.0');
    sb.writeln('      ? textureLod(planar_reflection, uv,');
    sb.writeln('                   r * (1.7 - 0.7 * r) * max_mip).rgb');
    sb.writeln('      : texture(planar_reflection, uv).rgb;');
    sb.writeln('  return vec4(rgb, fade);');
    sb.writeln('}');
    sb.writeln();
  }

  // Map compiler errors in the author's code back to the .fmat source line.
  sb.writeln('#line ${material.fragmentSourceLine}');
  // The transmission entry keeps only what its hook reaches, whatever the
  // shading model, so a Surface() that reads the scene stays out of it.
  final fragmentSource = shadowTransmission
      ? _reachableSource(material.fragmentSource, 'ShadowTransmission')
      : (surfaceOnly
            ? _reachableSource(material.fragmentSource)
            : _withoutShadowTransmissionHook(material.fragmentSource));
  sb.write(fragmentSource);
  if (!fragmentSource.endsWith('\n')) sb.writeln();
  sb.writeln();

  if (depthSurface != null) {
    _writeDepthSurfaceMain(sb, material, uniforms, samplers, depthSurface);
    return sb.toString();
  }
  if (shadowTransmission) {
    _writeShadowTransmissionMain(sb, material, uniforms, samplers);
    return sb.toString();
  }

  // The shaded output, in a function so main() can pick it, the debug view,
  // or a per-pixel split of the two without duplicating the tail.
  sb.writeln('vec4 MaterialOutput(MaterialInputs material) {');
  final additive = material.blending == FmatBlending.additive;
  if (material.shadingModel == FmatShadingModel.shadowCatcher) {
    sb.writeln(
      '  // Shadow catcher: the surface color is the composed overlay,',
    );
    sb.writeln('  // output premultiplied without running the lighting.');
    sb.writeln(
      '  return vec4(material.base_color.rgb, 1.0) * material.base_color.a;',
    );
  } else if (lit) {
    if (additive) {
      // Zero the output alpha so an additive draw never darkens the
      // destination, keeping the premultiplied color.
      sb.writeln('  vec4 lit = EvaluateLighting(material);');
      sb.writeln('  return vec4(lit.rgb, 0.0);');
    } else if (material.blending == FmatBlending.min) {
      // Lift transparent regions toward white so min(src, dst) leaves them
      // transparent instead of darkening to black; when the pass sets
      // scene_inputs.x > 1.5 (replace-blend emulation on backends without
      // hardware min), combine in-shader against the pre-batch snapshot.
      // One return, as for max below: an early one would put the lighting's
      // derivatives in a loop that exits early, which Direct3D reads as zero.
      sb.writeln('  vec4 lit = EvaluateLighting(material);');
      sb.writeln('  vec4 src = vec4(lit.rgb + vec3(1.0 - lit.a), lit.a);');
      sb.writeln('  if (frag_info.scene_inputs.x > 1.5) {');
      sb.writeln('    src.rgb = min(src.rgb, GetSceneColor(vec2(0.0)));');
      sb.writeln('  }');
      sb.writeln('  return src;');
    } else if (material.blending == FmatBlending.max) {
      sb.writeln('  vec4 src = EvaluateLighting(material);');
      sb.writeln('  if (frag_info.scene_inputs.x > 1.5) {');
      sb.writeln('    src.rgb = max(src.rgb, GetSceneColor(vec2(0.0)));');
      sb.writeln('  }');
      sb.writeln('  return src;');
    } else {
      sb.writeln('  return EvaluateLighting(material);');
    }
  } else {
    sb.writeln('  // Unlit: output the surface color, premultiplied by alpha.');
    if (additive) {
      sb.writeln(
        '  return vec4(material.base_color.rgb * material.base_color.a, 0.0);',
      );
    } else if (material.blending == FmatBlending.min) {
      sb.writeln(
        '  vec4 src = vec4(mix(vec3(1.0), material.base_color.rgb, '
        'material.base_color.a), material.base_color.a);',
      );
      sb.writeln('  if (frag_info.scene_inputs.x > 1.5) {');
      sb.writeln('    src.rgb = min(src.rgb, GetSceneColor(vec2(0.0)));');
      sb.writeln('  }');
      sb.writeln('  return src;');
    } else if (material.blending == FmatBlending.max) {
      sb.writeln(
        '  vec4 src = vec4(material.base_color.rgb, 1.0) * '
        'material.base_color.a;',
      );
      sb.writeln('  if (frag_info.scene_inputs.x > 1.5) {');
      sb.writeln('    src.rgb = max(src.rgb, GetSceneColor(vec2(0.0)));');
      sb.writeln('  }');
      sb.writeln('  return src;');
    } else {
      sb.writeln(
        '  return vec4(material.base_color.rgb, 1.0) * material.base_color.a;',
      );
    }
  }
  sb.writeln('}');
  sb.writeln();

  sb.writeln('void main() {');
  if (text) {
    // Before Surface(), whose branches would leave the derivatives
    // undefined.
    sb.writeln('  float text_coverage = TextBegin();');
  }
  sb.writeln('  MaterialInputs material = InitMaterialInputs();');
  sb.writeln('  Surface(material);');
  if (material.writesDepthOverride) {
    sb.writeln('  gl_FragDepth = material.depth_override;');
  }
  if (alphaToCoverage) {
    // Coverage carries the alpha; the covered samples take the full color.
    sb.writeln('  ApplyAlphaToCoverage(material.base_color.a);');
    sb.writeln('  material.base_color.a = 1.0;');
  } else if (material.alphaHash) {
    sb.writeln('  ApplyAlphaHash(material.base_color.a, v_position);');
    sb.writeln('  material.base_color.a = 1.0;');
  }
  final keepAlive = _fragmentKeepAliveTerm(
    material,
    uniforms,
    samplers,
    includeMinMaxSceneColor: minMaxEmulation,
  );
  _writeDebugViewSelect(sb);
  if (keepAlive != null) {
    // Folded into the final output, since a lighting hook may never read the
    // surface color, under a uniform branch that is never taken.
    sb.writeln('  if ($kFragmentKeepAliveInstance.keep_alive.x != 0.0) {');
    sb.writeln(
      '    frag_color.r += '
      '$kFragmentKeepAliveInstance.keep_alive.x * $keepAlive;',
    );
    sb.writeln('  }');
  }
  if (text) {
    sb.writeln('  frag_color = TextFinish(frag_color, text_coverage);');
  }
  sb.writeln('}');

  return sb.toString();
}

/// Writes the `main()` of a shadow transmission fragment: the tint
/// `ShadowTransmission()` returns in rgb and the fragment's depth in a, which
/// is what a receiver compares against to know it is behind the caster.
void _writeShadowTransmissionMain(
  StringBuffer sb,
  FmatDocument material,
  List<FmatParameter> uniforms,
  List<FmatParameter> samplers,
) {
  // The main shader declares the keep-alive block only when the material
  // has a resource to keep; this one always keeps the camera blocks.
  if (uniforms.isEmpty && samplers.isEmpty && !material.writesDepthOverride) {
    sb.writeln('uniform $kFragmentKeepAliveBlock { vec4 keep_alive; }');
    sb.writeln('$kFragmentKeepAliveInstance;');
  }
  sb.writeln();
  sb.writeln('void main() {');
  sb.writeln(
    '  frag_color = vec4(max(ShadowTransmission(), vec3(0.0)), '
    'gl_FragCoord.z);',
  );
  // The engine blocks the pass binds are kept, so binding them is always
  // valid.
  final keepAlive = [
    ?_fragmentKeepAliveTerm(material, uniforms, samplers, engineInputs: false),
    'view_info.camera_forward.x',
    // Every transmission entry carries FragInfo, for GetTime().
    'frag_info.camera_position.x',
    if (material.writesDepthOverride) 'pass_depth_info.depth_params.x',
  ].join(' + ');
  sb.writeln('  if ($kFragmentKeepAliveInstance.keep_alive.x != 0.0) {');
  sb.writeln(
    '    frag_color.r += '
    '$kFragmentKeepAliveInstance.keep_alive.x * ($keepAlive);',
  );
  sb.writeln('  }');
  sb.writeln('}');
}

/// Writes the `main()` of a depth-pass fragment: the material's own
/// `Surface()` decides coverage, and a fragment below half is cut the way
/// alpha to coverage would drop it on a single sample.
void _writeDepthSurfaceMain(
  StringBuffer sb,
  FmatDocument material,
  List<FmatParameter> uniforms,
  List<FmatParameter> samplers,
  DepthSurfaceKind kind,
) {
  switch (kind) {
    case DepthSurfaceKind.linearDepth:
      sb.writeln('uniform DepthInfo {');
      sb.writeln('  vec4 camera_forward;');
      sb.writeln('}');
      sb.writeln('depth_info;');
    case DepthSurfaceKind.linearDepthNormal:
      // The engine prepass block's layout, so the pass binds it unchanged.
      sb.writeln('uniform DepthNormalInfo {');
      sb.writeln('  vec4 camera_forward;');
      sb.writeln('  vec4 camera_right;');
      sb.writeln('  vec4 camera_up;');
      sb.writeln('  vec4 roughness_uv_transform;');
      sb.writeln('  vec4 roughness_uv_rotation;');
      sb.writeln('  vec4 base_color_uv_transform;');
      sb.writeln('  vec4 base_color_uv_rotation;');
      sb.writeln('}');
      sb.writeln('info;');
      sb.writeln('vec2 DepthSurfaceOctEncode(vec3 n) {');
      sb.writeln('  n /= (abs(n.x) + abs(n.y) + abs(n.z));');
      sb.writeln('  return n.z >= 0.0 ? n.xy : (1.0 - abs(n.yx)) *');
      sb.writeln(
        '      vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);',
      );
      sb.writeln('}');
      sb.writeln(
        'float DepthSurfacePackSsr(float r, float m, vec3 base_color) {',
      );
      sb.writeln('  r = clamp(r, 0.0, 1.0);');
      sb.writeln('  m = clamp(m, 0.0, 1.0);');
      sb.writeln('  if (m <= 0.001) return r;');
      sb.writeln('  float mq = floor(m * 6.0 + 0.5);');
      sb.writeln('  if (mq < 0.5) return r;');
      sb.writeln('  mq = min(mq, 6.0);');
      sb.writeln(
        '  vec3 f0 = mix(vec3(0.04), clamp(base_color, vec3(0.0), vec3(1.0)), m);',
      );
      sb.writeln('  vec3 q = floor(sqrt(f0) * 63.0 + 0.5);');
      sb.writeln('  float rq = floor(r * 20.0 + 0.5);');
      sb.writeln('  bool high_m = mq >= 4.0;');
      sb.writeln('  float mb = mq - (high_m ? 4.0 : 1.0);');
      sb.writeln(
        '  highp float payload = 2.0 + q.r + q.g * 64.0 + q.b * 4096.0 + '
        'rq * 262144.0 + mb * 5505024.0;',
      );
      sb.writeln('  return high_m ? -payload : payload;');
      sb.writeln('}');
    case DepthSurfaceKind.shadow:
      break;
  }
  // The main shader declares the keep-alive block only when the material
  // has a resource to keep; this one always keeps the camera blocks.
  if (uniforms.isEmpty &&
      samplers.isEmpty &&
      material.engineInputs.isEmpty &&
      !material.writesDepthOverride) {
    sb.writeln('uniform $kFragmentKeepAliveBlock { vec4 keep_alive; }');
    sb.writeln('$kFragmentKeepAliveInstance;');
  }
  sb.writeln();
  sb.writeln('void main() {');
  sb.writeln('  MaterialInputs material = InitMaterialInputs();');
  sb.writeln('  Surface(material);');
  if (material.writesDepthOverride) {
    sb.writeln('  gl_FragDepth = material.depth_override;');
  }
  if (material.alphaHash) {
    sb.writeln('  ApplyAlphaHash(material.base_color.a, v_position);');
  } else if (material.alphaToCoverage || material.effectsDepth) {
    sb.writeln('  if (material.base_color.a < 0.5) {');
    sb.writeln('    discard;');
    sb.writeln('  }');
  }
  switch (kind) {
    case DepthSurfaceKind.linearDepth:
      sb.writeln(
        '  float view_depth = -dot(v_viewvector, depth_info.camera_forward.xyz);',
      );
      if (material.writesDepthOverride) {
        sb.writeln('  if (material.depth_override != gl_FragCoord.z) {');
        sb.writeln('    if (pass_depth_info.depth_params.z > 0.5) {');
        sb.writeln(
          '      view_depth = pass_depth_info.depth_params.x + '
          'material.depth_override * pass_depth_info.depth_params.y;',
        );
        sb.writeln('    } else {');
        sb.writeln(
          '      float denom = material.depth_override - '
          'pass_depth_info.depth_params.x;',
        );
        sb.writeln('      if (abs(denom) > 1e-6) {');
        sb.writeln(
          '        view_depth = pass_depth_info.depth_params.y / denom;',
        );
        sb.writeln('      }');
        sb.writeln('    }');
        sb.writeln('  }');
      }
      sb.writeln('  frag_color = vec4(view_depth, 0.0, 0.0, 1.0);');
    case DepthSurfaceKind.linearDepthNormal:
      sb.writeln(
        '  float view_depth = -dot(v_viewvector, info.camera_forward.xyz);',
      );
      if (material.writesDepthOverride) {
        sb.writeln('  if (material.depth_override != gl_FragCoord.z) {');
        sb.writeln('    if (pass_depth_info.depth_params.z > 0.5) {');
        sb.writeln(
          '      view_depth = pass_depth_info.depth_params.x + '
          'material.depth_override * pass_depth_info.depth_params.y;',
        );
        sb.writeln('    } else {');
        sb.writeln(
          '      float denom = material.depth_override - '
          'pass_depth_info.depth_params.x;',
        );
        sb.writeln('      if (abs(denom) > 1e-6) {');
        sb.writeln(
          '        view_depth = pass_depth_info.depth_params.y / denom;',
        );
        sb.writeln('      }');
        sb.writeln('    }');
        sb.writeln('  }');
      }
      sb.writeln('  vec3 n = normalize(material.normal);');
      sb.writeln('  vec3 view_normal = normalize(vec3(');
      sb.writeln('      dot(n, info.camera_right.xyz),');
      sb.writeln('      dot(n, info.camera_up.xyz),');
      sb.writeln('      dot(n, info.camera_forward.xyz)));');
      sb.writeln('  vec2 oct = DepthSurfaceOctEncode(view_normal);');
      sb.writeln('  bool skip_ssr = info.camera_forward.w > 1.5;');
      sb.writeln(
        '  frag_color = vec4(view_depth, oct.x, oct.y, '
        'DepthSurfacePackSsr(skip_ssr ? 1.0 : material.roughness, '
        'skip_ssr ? 0.0 : material.metallic, material.base_color.rgb));',
      );
    case DepthSurfaceKind.shadow:
      if (material.writesDepthOverride) {
        sb.writeln(
          '  frag_color = vec4(material.depth_override, 1.0, 1.0, 1.0);',
        );
      } else {
        sb.writeln('  frag_color = vec4(gl_FragCoord.z, 1.0, 1.0, 1.0);');
      }
  }
  // The engine blocks the pass binds (the camera ones Surface() may read)
  // are kept too, so binding them is always valid.
  final lit = material.shadingModel != FmatShadingModel.unlit;
  final keepAlive = [
    ?_fragmentKeepAliveTerm(material, uniforms, samplers),
    'view_info.camera_forward.x',
    if (lit) 'frag_info.camera_position.x',
    if (material.writesDepthOverride) 'pass_depth_info.depth_params.x',
  ].join(' + ');
  sb.writeln('  if ($kFragmentKeepAliveInstance.keep_alive.x != 0.0) {');
  sb.writeln(
    '    frag_color.r += '
    '$kFragmentKeepAliveInstance.keep_alive.x * ($keepAlive);',
  );
  sb.writeln('  }');
  sb.writeln('}');
}

/// Writes the tail of a material's `main()`: the surface debug view when one
/// is active, the shaded `MaterialOutput` otherwise, or two outputs selected
/// per pixel for a split (against the shaded result or another view). The
/// shaded path runs under a uniform branch, never a per-pixel one.
///
/// `MaterialOutput` and the debug view each have exactly one call site.
/// Every call is inlined, so a second one duplicates that code. A second
/// lighting copy pushed the shadowed variants past what Apple's M3 and newer
/// GPU compilers can build under fast math, and extra debug view copies
/// doubled the link time under ANGLE's D3D11 backend.
void _writeDebugViewSelect(StringBuffer sb) {
  sb.writeln('  vec4 shaded = vec4(0.0);');
  sb.writeln('  if (DebugViewNeedsShaded()) {');
  sb.writeln('    shaded = MaterialOutput(material);');
  sb.writeln('  }');
  sb.writeln('  frag_color = DebugViewOutput(material, shaded);');
}

/// The uniform parameters a `.fmat`'s velocity variant carries at this
/// frame's value and the last one's, which are the ones its `vertex { }`
/// source reads plus the hidden parameters behind its declared features.
/// Every parameter when the source names `material_params` without a member
/// or includes another file.
///
/// Carrying only what the hook reads keeps a material with a wide
/// vertex-stage block inside the stage's uniform budget.
List<FmatParameter> velocityUniformParameters(FmatDocument material) {
  if (!materialVertexDisplacesPosition(material)) return const [];
  final source = material.vertexSource!.replaceAll(_glslCommentPattern, ' ');
  if (_materialParamsOpaquePattern.hasMatch(source)) {
    return material.uniformParameters.toList();
  }
  final read = {
    for (final m in _materialParamsReadPattern.allMatches(source)) m.group(1)!,
    for (final feature in material.features) featureParameterName(feature),
  };
  return [
    for (final p in material.uniformParameters)
      if (read.contains(p.name)) p,
  ];
}

final RegExp _glslCommentPattern = RegExp(r'//[^\n]*|/\*[\s\S]*?\*/');
final RegExp _materialParamsReadPattern = RegExp(
  r'\bmaterial_params\s*\.\s*(\w+)',
);
// A use this scan cannot follow, the block named without a member or code
// pulled in from another file.
final RegExp _materialParamsOpaquePattern = RegExp(
  r'\bmaterial_params\b(?!\s*\.)|#\s*include\b',
);

/// Whether [material]'s `vertex { }` hook may read the camera position, which
/// moves its vertices when the camera moves.
bool materialVertexReadsCameraPosition(FmatDocument material) {
  final source = material.vertexSource;
  if (source == null) return false;
  return _cameraPositionPattern.hasMatch(
    source.replaceAll(_glslCommentPattern, ' '),
  );
}

final RegExp _cameraPositionPattern = RegExp(r'\bcamera_position\b');

/// A scalar GLSL expression reading one component of [p] through the
/// MaterialParams instance. Both stages fold it into their zero-bound
/// keep-alive term so the optimizer cannot strip the block when the author's
/// code reads no parameter (the runtime binds it unconditionally, and binding
/// an optimized-out block is unsafe).
String _paramsKeepAliveScalar(
  FmatParameter p, {
  String instance = kMaterialParamsInstance,
  String prefix = '',
}) {
  final member = '$instance.$prefix${p.name}';
  return switch (p.type) {
    FmatType.float_ => member,
    FmatType.int_ => 'float($member)',
    FmatType.mat4 => '$member[0].x',
    _ => '$member.x',
  };
}

/// The define that compiles each `engine_inputs` entry's sampler and accessors
/// into `material_scene_inputs.glsl`. `filtered_scene_color` has none; it rides
/// `scene_color` and brings its own include.
const Map<String, String> _engineInputDefines = <String, String>{
  'scene_color': 'FLUTTER_SCENE_SCENE_COLOR',
  'scene_depth': 'FLUTTER_SCENE_SCENE_DEPTH',
};

/// The sampler each entry declares, for the keep-alive fetch.
const Map<String, String> _engineInputSamplers = <String, String>{
  'scene_color': 'scene_opaque_color',
  'filtered_scene_color': 'scene_filtered_color',
  'scene_depth': 'scene_depth',
  'planar_reflection': 'planar_reflection',
};

/// The scalar keep-alive term for a fragment (or sky) shader, or null when the
/// material declares no parameters and no engine inputs (no keep-alive block is
/// emitted then).
///
/// Folds in a MaterialParams read plus a zero-multiplied fetch of every
/// declared sampler and engine input, so the runtime can bind every declared
/// resource safely, and an unlit material also reads FragInfo so the block it
/// binds survives. Callers emit it under a branch on the zero-bound block, so
/// the fetches never run.
String? _fragmentKeepAliveTerm(
  FmatDocument material,
  List<FmatParameter> uniforms,
  List<FmatParameter> samplers, {
  bool includeMinMaxSceneColor = false,
  bool engineInputs = true,
}) {
  final inputs = engineInputs ? material.engineInputs : const <String>[];
  final hasMinMaxSceneColor =
      includeMinMaxSceneColor && !inputs.contains('scene_color');
  if (uniforms.isEmpty &&
      samplers.isEmpty &&
      inputs.isEmpty &&
      !material.writesDepthOverride &&
      !hasMinMaxSceneColor) {
    return null;
  }
  // Every sampler, even one the source names: a reference in dead code (a
  // lighting hook that ignores a term) still lets the compiler drop it. The
  // caller puts these under a branch the zero-bound block never takes, so the
  // fetches cost nothing at runtime.
  final terms = <String>[
    if (uniforms.isNotEmpty) _paramsKeepAliveScalar(uniforms.first),
    for (final p in samplers) _samplerKeepAliveFetch(p),
    if (material.shadingModel == FmatShadingModel.unlit &&
        (inputs.isNotEmpty || hasMinMaxSceneColor))
      'frag_info.scene_inputs.x',
    for (final input in inputs)
      'texture(${_engineInputSamplers[input]!}, vec2(0.0)).x',
    if (hasMinMaxSceneColor) 'texture(scene_opaque_color, vec2(0.0)).x',
    if (material.writesDepthOverride) 'pass_depth_info.depth_params.x',
  ];
  // Every declared resource is already referenced; the block still needs a
  // live operand of its own so it cannot be folded away.
  if (terms.isEmpty) {
    return '$kFragmentKeepAliveInstance.keep_alive.y';
  }
  return '(${terms.join(' + ')})';
}

/// A fetch from sampler [p] that keeps it in the compiled shader, with the
/// coordinate its sampler type takes.
String _samplerKeepAliveFetch(FmatParameter p) => switch (p.type) {
  FmatType.samplerCube => 'texture(${p.name}, vec3(0.0, 0.0, 1.0)).x',
  FmatType.sampler2DArray => 'texture(${p.name}, vec3(0.0)).x',
  FmatType.sampler3d => 'texture(${p.name}, vec3(0.0)).x',
  _ => 'texture(${p.name}, vec2(0.0)).x',
};

/// Whether [material]'s `vertex { }` stage reads vertex attributes that the
/// position-only depth body zeroes out (`color`, `normal`, `tangent`, `uv`,
/// `uv1`), requiring depth and shadow passes to bind the full vertex stream.
bool materialVertexUsesFullAttributes(FmatDocument material) {
  final src = material.vertexSource;
  if (src == null) return false;
  return _fullVertexAttrPattern.hasMatch(src);
}

final RegExp _fullVertexAttrPattern = RegExp(
  r'\bvertex\s*\.\s*(color|normal|world_normal|tangent|world_tangent|uv|uv1)\b',
);

/// Whether [material]'s `vertex { }` hook may modify vertex positions.
///
/// Defaults to true whenever a `vertex { }` block is present so depth and
/// shadow passes never detach from displaced geometry. Authors with
/// varying-only vertex hooks can opt out via `vertex_displaces_position: false`.
bool materialVertexDisplacesPosition(FmatDocument material) =>
    material.hasVertexStage && material.vertexDisplacesPosition;

/// Emits the vertex-shader GLSL for each variant of [material], keyed by the
/// shader-bundle entry name. Empty when the material has no `vertex { }` block
/// (the draw then uses the engine's standard vertex shader for its geometry).
///
/// Each variant declares the shared `MaterialParams` block (so a parameter is
/// readable in both stages), splices the author's `Vertex()` after the
/// `VertexInputs` struct, and `#include`s the engine body for its mesh type,
/// which builds the struct, calls `Vertex()`, and writes the stage outputs.
Map<String, String> emitVertexGlsl(FmatDocument material) {
  if (!material.hasVertexStage) return const <String, String>{};
  final result = <String, String>{};
  kVertexVariants.forEach((variant, bodyInclude) {
    if (variant == 'velocity' && !materialVertexDisplacesPosition(material)) {
      return;
    }
    result[vertexVariantEntryName(material, variant)] = _emitVertexVariant(
      material,
      bodyInclude,
      isDepth: variant == 'depth',
      isVelocity: variant == 'velocity',
      jointPaletteCapacity: variant == 'skinned'
          ? skinnedVariantJointPaletteCapacity(material)
          : null,
      // The unskinned color and velocity variants fetch the instance-rate
      // slot the custom attributes ride in. The skinned variant takes its
      // transform from FrameInfo and the depth variant binds a
      // transform-only buffer.
      fetchesInstanceAttributes:
          variant == 'unskinned' || variant == 'velocity',
    );
  });
  return result;
}

/// The GLSL zero literal for a varying/attribute [type].
String _zeroLiteral(FmatType type) =>
    type == FmatType.float_ ? '0.0' : '${type.glslType}(0.0)';

/// Writes a vertex variant's custom-attribute declarations into [sb]. In the
/// color variants they are real vertex `in`s (bound from the mesh's streams by
/// name); in the depth variant, which fetches only position, they are
/// zero-initialized globals so the author's `Vertex()` still compiles.
void _writeAttributes(
  StringBuffer sb,
  FmatDocument material, {
  required bool isDepth,
}) {
  if (material.attributes.isEmpty) return;
  if (isDepth) {
    sb.writeln(
      '// Position-only depth variant fallback; materials with custom '
      'attributes run',
    );
    sb.writeln(
      '// their full vertex variant in depth and shadow passes instead.',
    );
    for (final a in material.attributes) {
      sb.writeln('${a.type.glslType} ${a.name} = ${_zeroLiteral(a.type)};');
    }
  } else {
    sb.writeln('// Custom per-vertex attributes supplied by the mesh.');
    for (final a in material.attributes) {
      sb.writeln('in ${a.type.glslType} ${a.name};');
    }
  }
  sb.writeln();
}

/// Writes a vertex variant's instance-attribute declarations into [sb]. The
/// unskinned color variant reads them from the instance-rate slot; the other
/// variants never bind that data, so they read zero. Depth and shadow passes
/// run the color variant for such a material, so its displacement still casts.
void _writeInstanceAttributes(
  StringBuffer sb,
  FmatDocument material, {
  required bool fetchesInstanceAttributes,
  bool forwardsToFragment = true,
}) {
  if (material.instanceAttributes.isEmpty) return;
  if (fetchesInstanceAttributes) {
    sb.writeln('// Custom per-instance attributes (instance-rate slot).');
    for (final a in material.instanceAttributes) {
      sb.writeln('in ${a.type.glslType} ${a.inputName};');
    }
  } else {
    sb.writeln('// This variant binds no per-instance attribute data; they');
    sb.writeln('// read zero here.');
    // TODO(instance-attributes-skinned): a skinned mesh takes its transform
    // from FrameInfo and binds no instance-rate slot, so instancing it means
    // giving it one before these can carry real values.
    for (final a in material.instanceAttributes) {
      sb.writeln(
        '${a.type.glslType} ${a.inputName} = ${_zeroLiteral(a.type)};',
      );
    }
  }
  // The velocity fragment reads only the object motion clips, so its variant
  // does not forward instance attributes to a fragment accessor.
  final forwarded = forwardsToFragment
      ? forwardedInstanceAttributes(material)
      : const <FmatInstanceAttribute>[];
  for (final a in forwarded) {
    sb.writeln('out ${a.type.glslType} ${a.varyingName};');
  }
  if (forwarded.isNotEmpty) {
    // The body include invokes this after writing the stage outputs, so the
    // fragment accessors see the drawn instance's values.
    final assignments = forwarded
        .map((a) => '${a.varyingName} = ${a.inputName};')
        .join(' ');
    sb.writeln('#define MATERIAL_INSTANCE_VARYINGS $assignments');
  }
  sb.writeln();
}

/// The joints per palette of the engine's skinned vertex body, where a
/// target reads joints from uniform blocks (flutter_scene_joint_palette.glsl).
const int kDefaultJointPaletteCapacity = 96;

// The most bytes impellerc lets one stage's uniform blocks declare in total
// (kMaxUniformBufferSize).
const int _kMaxStageUniformBytes = 6208;

// The declared sizes of the skinned body's own blocks besides the palette:
// FrameInfo, JointRemap, and the vertex keep-alive.
const int _kSkinnedBodyUniformBytes = 176 + 512 + 16;

/// The std140 declared size of [material]'s `MaterialParams` block, as
/// impellerc counts it against the stage's uniform budget.
int materialParamsDeclaredSize(FmatDocument material) {
  var offset = 0;
  for (final p in material.uniformParameters) {
    final (align, size) = switch (p.type) {
      FmatType.float_ || FmatType.int_ => (4, 4),
      FmatType.vec2 => (8, 8),
      FmatType.vec3 => (16, 12),
      FmatType.vec4 => (16, 16),
      FmatType.mat4 => (16, 64),
      _ => (4, 0),
    };
    offset = (offset + align - 1) ~/ align * align + size;
  }
  return offset;
}

/// The joints per palette [material]'s skinned vertex variant holds where a
/// target reads joints from uniform blocks: the engine default, lowered so
/// the material's own vertex-stage blocks still fit the stage's budget.
///
/// Never lower than 12, so one triangle's joints fit a palette; a material
/// whose parameters leave less than that fails its skinned variant's build.
// TODO(vulkan-vertex-barrier): remove with the palette path once the minimum
// Flutter makes texture uploads visible to the vertex stage on Vulkan
// (flutter/flutter#193371, fixed by flutter/flutter#197569).
int skinnedVariantJointPaletteCapacity(FmatDocument material) {
  final free =
      _kMaxStageUniformBytes -
      _kSkinnedBodyUniformBytes -
      materialParamsDeclaredSize(material);
  final capacity = free ~/ 48;
  if (capacity > kDefaultJointPaletteCapacity) {
    return kDefaultJointPaletteCapacity;
  }
  return capacity < 12 ? 12 : capacity;
}

String _emitVertexVariant(
  FmatDocument material,
  String bodyInclude, {
  required bool isDepth,
  required bool isVelocity,
  required bool fetchesInstanceAttributes,
  int? jointPaletteCapacity,
}) {
  final sb = StringBuffer();
  sb.writeln(
    '// Generated from a .fmat material by flutter_scene. Do not edit.',
  );
  if (jointPaletteCapacity != null &&
      jointPaletteCapacity != kDefaultJointPaletteCapacity) {
    // The material's own blocks share the stage's uniform budget with the
    // joint palette, so it holds fewer joints.
    sb.writeln(
      '#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY $jointPaletteCapacity',
    );
  }

  final uniforms = isVelocity
      ? velocityUniformParameters(material)
      : material.uniformParameters.toList();
  if (isVelocity) {
    // One flat block holds each parameter at this frame's value, then at the
    // last one's. The hook reads `material_params`, a plain global here that
    // the body fills with one frame's values before each Vertex() call.
    if (uniforms.isNotEmpty) {
      sb.writeln('uniform $kVelocityMaterialParamsBlock {');
      for (final p in uniforms) {
        sb.writeln('  ${p.type.glslType} current_${p.name};');
      }
      for (final p in uniforms) {
        sb.writeln('  ${p.type.glslType} previous_${p.name};');
      }
      sb.writeln('} velocity_material_params;');
      sb.writeln();
      sb.writeln('struct VelocityMaterialParamsFrame {');
      for (final p in uniforms) {
        sb.writeln('  ${p.type.glslType} ${p.name};');
      }
      sb.writeln('};');
      sb.writeln('VelocityMaterialParamsFrame $kMaterialParamsInstance;');
      sb.writeln();
    }
    sb.writeln('void SelectVelocityMaterialParams(bool previous) {');
    if (uniforms.isNotEmpty) {
      sb.writeln('  if (previous) {');
      for (final p in uniforms) {
        sb.writeln(
          '    $kMaterialParamsInstance.${p.name} = '
          'velocity_material_params.previous_${p.name};',
        );
      }
      sb.writeln('  } else {');
      for (final p in uniforms) {
        sb.writeln(
          '    $kMaterialParamsInstance.${p.name} = '
          'velocity_material_params.current_${p.name};',
        );
      }
      sb.writeln('  }');
    }
    sb.writeln('}');
    sb.writeln();
    if (uniforms.isNotEmpty) {
      _writeFeatureSymbols(sb, material, null);
      final keepAlive = _paramsKeepAliveScalar(
        uniforms.first,
        instance: 'velocity_material_params',
        prefix: 'current_',
      );
      sb.writeln('#define MATERIAL_PARAMS_KEEP_ALIVE ($keepAlive)');
      sb.writeln();
    }
  } else if (uniforms.isNotEmpty) {
    // The same block the fragment stage declares; the runtime binds the packed
    // bytes to both stages so `material_params.<name>` reads the same value in
    // Vertex() as in Surface().
    sb.writeln('uniform $kMaterialParamsBlock {');
    for (final p in uniforms) {
      sb.writeln('  ${p.type.glslType} ${p.name};');
    }
    sb.writeln('}');
    sb.writeln('$kMaterialParamsInstance;');
    sb.writeln();
    // The vertex shaders are shared by every definition, so they always read
    // the parameter.
    _writeFeatureSymbols(sb, material, null);
    // The body include folds this into the zero-bound keep-alive so the block
    // survives even when Vertex() reads no parameter; the runtime binds it to
    // both stages unconditionally, and binding an optimized-out block crashes
    // the Metal backend.
    sb.writeln(
      '#define MATERIAL_PARAMS_KEEP_ALIVE '
      '(${_paramsKeepAliveScalar(uniforms.first)})',
    );
    sb.writeln();
  }

  // Bound to zero by the runtime; the body include multiplies the mesh inputs
  // by it so a hook that fully replaces the outputs cannot strip a declared
  // vertex attribute (which would break shader reflection).
  sb.writeln('uniform $kVertexKeepAliveBlock { vec4 keep_alive; }');
  sb.writeln('$kVertexKeepAliveInstance;');
  sb.writeln();

  // Samplers Vertex() reads (`stage: vertex`), bound by the runtime to this
  // stage only.
  final vertexSamplers = material.vertexSamplerParameters.toList();
  for (final p in vertexSamplers) {
    sb.writeln('uniform ${p.type.glslType} ${p.name};');
  }
  if (vertexSamplers.isNotEmpty) sb.writeln();

  // The material supplies its own Vertex(), so suppress the no-op hook in
  // material_vertex.glsl. The velocity variant declares only the velocity
  // fragment's inputs as standard outputs, ahead of any custom varyings, so
  // they occupy the fragment shader's leading interpolant slots.
  if (isVelocity) {
    sb.writeln('#define FLUTTER_SCENE_VELOCITY_VERTEX');
  }
  sb.writeln('#define HAS_MATERIAL_VERTEX');
  sb.writeln('#include <material_vertex.glsl>');
  sb.writeln();
  if (isVelocity) {
    sb.writeln('out vec4 v_current_clip;');
    sb.writeln('out vec4 v_previous_clip;');
    sb.writeln('out vec4 v_static_clip;');
    sb.writeln('out float v_view_depth;');
    sb.writeln();
  }

  // Custom interpolants Vertex() writes by name, declared before forwarded
  // instance attributes so vertex `out` slots match fragment `in` order. The
  // velocity fragment consumes no custom interpolants, so there they are plain
  // globals rather than extra vertex outputs.
  _writeVaryings(sb, material, 'out', plain: isVelocity);

  // Custom per-vertex attributes Vertex() reads by name (real inputs in the
  // color variants, zero in the depth variant).
  _writeAttributes(sb, material, isDepth: isDepth);
  _writeInstanceAttributes(
    sb,
    material,
    fetchesInstanceAttributes: fetchesInstanceAttributes,
    forwardsToFragment: !isVelocity,
  );
  // Folded into the zero-bound keep-alive by the body include so an attribute
  // Vertex() never reads survives compilation; the geometry supplies its
  // buffer unconditionally and a stripped input breaks reflection and the
  // pipeline's vertex layout. The instance-rate inputs join it only in the
  // variant that actually declares them as inputs.
  final keepAliveTerms = <String>[
    for (final a in material.attributes)
      a.type == FmatType.float_ ? a.name : '${a.name}.x',
    if (fetchesInstanceAttributes)
      for (final a in material.instanceAttributes)
        a.type == FmatType.float_ ? a.inputName : '${a.inputName}.x',
    // The runtime binds every vertex sampler, so none may be stripped.
    for (final p in vertexSamplers)
      switch (p.type) {
        FmatType.samplerCube =>
          'textureLod(${p.name}, vec3(0.0, 0.0, 1.0), 0.0).x',
        FmatType.sampler2DArray => 'textureLod(${p.name}, vec3(0.0), 0.0).x',
        FmatType.sampler3d => 'textureLod(${p.name}, vec3(0.0), 0.0).x',
        _ => 'textureLod(${p.name}, vec2(0.0), 0.0).x',
      },
  ];
  if (keepAliveTerms.isNotEmpty) {
    sb.writeln(
      '#define MATERIAL_ATTRIBUTES_KEEP_ALIVE (${keepAliveTerms.join(' + ')})',
    );
    sb.writeln();
  }

  // Map compiler errors in the author's code back to the .fmat source line.
  sb.writeln('#line ${material.vertexSourceLine}');
  sb.write(material.vertexSource);
  if (!material.vertexSource!.endsWith('\n')) sb.writeln();
  sb.writeln();

  // The engine body for this mesh type builds VertexInputs, calls Vertex(),
  // and writes the stage outputs.
  sb.writeln('#include <$bodyInclude>');
  return sb.toString();
}

/// What a 2D draw with a canvas material writes, each its own bundle entry.
///
/// The first four are a layer's color: as drawn to the screen, decoded to
/// linear light for a layer that takes part in the 3D scene's exposure, and
/// each of those cut out for a layer that writes depth. The last three are
/// the depth prepass, shadow and motion vector draws of a cut out layer
/// standing in the 3D world.
enum CanvasMaterialOutput {
  color(''),
  scene('Scene'),
  cutout('Cutout'),
  sceneCutout('SceneCutout'),
  depth('Depth'),
  shadow('Shadow'),
  velocity('Velocity');

  const CanvasMaterialOutput(this.suffix);

  /// What the output adds to the material's name to make its entry name.
  final String suffix;
}

/// The kinds of 2D draw record a canvas material draws, each with bundle
/// entries of its own from the one `Canvas()` body.
enum CanvasMaterialKind {
  /// Sprites, images, tiles and paths drawn from an atlas.
  quad('', 'QUAD', 'canvas_quad.glsl', 'sprite_texture'),

  /// Analytic shapes, lines and filled path triangles.
  shape('Shape', 'SHAPE', 'canvas_shape.glsl', 'gradient_ramp'),

  /// Text drawn from glyph curves.
  glyph('Glyph', 'GLYPH', 'canvas_glyph.glsl', 'glyph_data'),

  /// Text drawn from a coverage atlas.
  textAtlas(
    'TextAtlas',
    'TEXT_ATLAS',
    'canvas_text_atlas.glsl',
    'glyph_coverage',
  ),

  /// Color glyphs.
  colorGlyph(
    'ColorGlyph',
    'COLOR_GLYPH',
    'canvas_color_glyph.glsl',
    'glyph_data',
  );

  const CanvasMaterialKind(
    this.infix,
    this._define,
    this._include,
    this.engineSampler,
  );

  /// What the kind adds to the material's name in its entry names.
  final String infix;
  final String _define;
  final String _include;

  /// The sampler the engine binds for the kind.
  final String engineSampler;

  /// What a `.fmat` lists in `draws:` to have entries for the kind. Null for
  /// quads, which every material has entries for, since a sprite, a tile
  /// and a path drawn from an atlas are all quads.
  FmatCanvasDraw? get draw => switch (this) {
    quad => null,
    shape => FmatCanvasDraw.shapes,
    glyph || textAtlas => FmatCanvasDraw.text,
    colorGlyph => FmatCanvasDraw.colorGlyphs,
  };

  /// The outputs the kind can have an entry for. Only quads have entries for
  /// a scene-referred or cut out layer's color. The other kinds' color entry
  /// reads which it is from the draw.
  List<CanvasMaterialOutput> get outputs => this == quad
      ? CanvasMaterialOutput.values
      : const [
          CanvasMaterialOutput.color,
          CanvasMaterialOutput.depth,
          CanvasMaterialOutput.shadow,
          CanvasMaterialOutput.velocity,
        ];

  /// The output whose entry draws [output] for this kind.
  CanvasMaterialOutput entryOutput(CanvasMaterialOutput output) =>
      outputs.contains(output) ? output : CanvasMaterialOutput.color;

  // Whether the kind's fragment reads the text contrast and gamma block.
  bool get _readsTextInfo => this == glyph || this == textAtlas;
}

/// The outputs of [kind] records that [material] has an entry for. Every
/// one for quads. For the other kinds, none when its `draws:` leaves the
/// kind out, and the depth, shadow and velocity ones only with
/// `world_passes:`. A draw with no entry uses the engine's own shader.
List<CanvasMaterialOutput> canvasMaterialOutputs(
  FmatDocument material,
  CanvasMaterialKind kind,
) {
  final draw = kind.draw;
  if (draw == null) return kind.outputs;
  if (!material.canvasDraws.contains(draw)) return const [];
  if (material.canvasWorldPasses) return kind.outputs;
  return const [CanvasMaterialOutput.color];
}

/// The uniform blocks and samplers the runtime binds for a canvas
/// [material]'s fragment drawing [kind], whatever it writes, for the bundle
/// lint.
List<String> canvasMaterialBoundResources(
  FmatDocument material, [
  CanvasMaterialKind kind = CanvasMaterialKind.quad,
]) => [
  kind.engineSampler,
  if (kind._readsTextInfo) 'TextInfo',
  'CanvasMaterialInfo',
  kFragmentKeepAliveBlock,
  if (material.uniformParameters.isNotEmpty) kMaterialParamsBlock,
  for (final p in material.fragmentSamplerParameters) p.name,
];

/// The bundle entry name of [material]'s fragment shader for [kind] records
/// writing [output].
String canvasMaterialEntryName(
  FmatDocument material,
  CanvasMaterialOutput output, [
  CanvasMaterialKind kind = CanvasMaterialKind.quad,
]) => '${material.name}${kind.infix}${kind.entryOutput(output).suffix}';

/// Emits the fragment GLSL of a `canvas { }` material for [kind] records
/// writing [output], one of the kind's [CanvasMaterialKind.outputs].
///
/// The engine's shader for the kind works out the draw's color and
/// coverage, the author's `Canvas()` changes the color, and the engine
/// applies the coverage and writes the output, so one body serves every
/// kind and output. [fixedFeatures] is [emitFragmentGlsl]'s.
String emitCanvasGlsl(
  FmatDocument material,
  CanvasMaterialOutput output, {
  CanvasMaterialKind kind = CanvasMaterialKind.quad,
  Set<String>? fixedFeatures,
}) {
  assert(kind.outputs.contains(output));
  final quad = kind == CanvasMaterialKind.quad;
  final sb = StringBuffer()
    ..writeln(
      '// Generated from a .fmat canvas material by flutter_scene. '
      'Do not edit.',
    )
    ..writeln('precision highp float;')
    ..writeln()
    ..writeln('#define CANVAS_MATERIAL')
    ..writeln('#define CANVAS_MATERIAL_${kind._define}');
  // The fragment declares the item varyings only when the material reads
  // per-item values, which then draws through the item vertex stages.
  final items = material.instanceAttributes;
  if (items.isNotEmpty) sb.writeln('#define CANVAS_MATERIAL_ITEM');
  // The cut out outputs read the cutoff, and the world outputs the layer's
  // normal and roughness beside it, from the block this declares.
  if (quad &&
      output != CanvasMaterialOutput.color &&
      output != CanvasMaterialOutput.scene) {
    sb.writeln('#define CANVAS_QUAD_CUTOUT');
  }
  sb.writeln('#include <${kind._include}>');
  // The quad include ends with it.
  if (!quad) sb.writeln('#include <canvas_linear.glsl>');
  sb
    ..writeln('#include <canvas_material.glsl>')
    ..writeln();

  final uniforms = material.uniformParameters.toList();
  final samplers = material.fragmentSamplerParameters.toList();
  if (uniforms.isNotEmpty) {
    sb.writeln('uniform $kMaterialParamsBlock {');
    for (final p in uniforms) {
      sb.writeln('  highp ${p.type.glslType} ${p.name};');
    }
    sb
      ..writeln('}')
      ..writeln('$kMaterialParamsInstance;')
      ..writeln();
  }
  _writeFeatureSymbols(sb, material, fixedFeatures);
  // Each per-item value, read from its place in the item's two vec4s.
  for (final item in items) {
    final at = item.byteOffset ~/ 4;
    final swizzle = 'xyzw'.substring(at % 4, at % 4 + item.components);
    sb.writeln(
      '${item.type.glslType} ${item.accessorName}() { '
      'return v_item${at ~/ 4}.$swizzle; }',
    );
  }
  if (items.isNotEmpty) sb.writeln();
  // Bound to zero. Every declared resource is folded into a term multiplied
  // by it, so none can be optimized out from under the runtime's binding.
  sb
    ..writeln('uniform $kFragmentKeepAliveBlock { vec4 keep_alive; }')
    ..writeln('$kFragmentKeepAliveInstance;')
    ..writeln();
  for (final p in samplers) {
    sb.writeln('uniform ${p.type.glslType} ${p.name};');
  }
  if (samplers.isNotEmpty) sb.writeln();
  if (quad && output == CanvasMaterialOutput.velocity) {
    sb
      ..writeln('uniform MotionJitter {')
      ..writeln(
        '  // zw last frame\'s jitter in normalized device coordinates.',
      )
      ..writeln('  vec4 jitter;')
      ..writeln('}')
      ..writeln('motion_jitter;')
      ..writeln()
      // After the quad's and the material's varyings, as the motion vertex
      // stage writes them.
      ..writeln('in vec4 v_previous_clip;')
      ..writeln('in vec4 v_still_clip;')
      ..writeln();
  }
  // The other kinds' depth, shadow and motion outputs declare theirs.
  if (quad || output == CanvasMaterialOutput.color) {
    sb
      ..writeln('out vec4 frag_color;')
      ..writeln();
  }
  sb
    // Map compiler errors in the author's code back to the .fmat source line.
    ..writeln('#line ${material.fragmentSourceLine}')
    ..write(material.fragmentSource);
  if (!material.fragmentSource.endsWith('\n')) sb.writeln();
  sb.writeln();

  final keepAlive = [
    'CanvasMaterialKeepAlive()',
    if (uniforms.isNotEmpty) _paramsKeepAliveScalar(uniforms.first),
    for (final p in samplers) _samplerKeepAliveFetch(p),
    // Both item varyings, so the vertex inputs behind them stay live
    // whichever the author reads.
    if (items.isNotEmpty) ...['v_item0.x', 'v_item1.x'],
  ].join(' + ');
  sb
    ..writeln('// The draw\'s color after Canvas(), premultiplied by alpha.')
    ..writeln('vec4 CanvasMaterialColor() {')
    ..writeln('  CanvasInputs canvas = CanvasMaterialInputs();')
    ..writeln('  Canvas(canvas);')
    ..writeln('  vec4 color = canvas.color * canvas.coverage;')
    // Into alpha, the one channel every output reads: the depth, shadow and
    // motion vector draws only test it against the cutoff.
    ..writeln('  if ($kFragmentKeepAliveInstance.keep_alive.x != 0.0) {')
    ..writeln(
      '    color.a += $kFragmentKeepAliveInstance.keep_alive.x * '
      '($keepAlive);',
    )
    ..writeln('  }')
    ..writeln('  return color;')
    ..writeln('}')
    ..writeln();
  if (!quad) {
    // Whether a layer is scene-referred or cut out reaches these kinds with
    // the draw.
    final (cutoff, scene) = kind == CanvasMaterialKind.textAtlas
        ? ('text_info.params.w', 'text_info.params.z')
        : ('v_cutout', 'v_scene');
    switch (output) {
      case CanvasMaterialOutput.color:
        sb
          ..writeln('void main() {')
          ..writeln(
            '  frag_color = CanvasLinearIf(\n'
            '      CanvasCutoutIf(CanvasMaterialColor(), $cutoff), $scene);',
          )
          ..writeln('}');
      case CanvasMaterialOutput.depth ||
          CanvasMaterialOutput.shadow ||
          CanvasMaterialOutput.velocity:
        sb
          ..writeln('#define CANVAS_KIND_COLOR CanvasMaterialColor')
          ..writeln('#define CANVAS_OUTPUT_${output.name.toUpperCase()}')
          ..writeln('#include <canvas_output.glsl>');
      case CanvasMaterialOutput.scene ||
          CanvasMaterialOutput.cutout ||
          CanvasMaterialOutput.sceneCutout:
        throw ArgumentError.value(output, 'output', 'Only quads have one');
    }
    return sb.toString();
  }
  sb.writeln('void main() {');
  switch (output) {
    case CanvasMaterialOutput.color:
      sb.writeln('  frag_color = CanvasMaterialColor();');
    case CanvasMaterialOutput.scene:
      sb.writeln('  frag_color = CanvasLinear(CanvasMaterialColor());');
    case CanvasMaterialOutput.cutout:
      sb.writeln('  frag_color = CanvasQuadCutout(CanvasMaterialColor());');
    case CanvasMaterialOutput.sceneCutout:
      sb.writeln(
        '  frag_color = CanvasLinear(CanvasQuadCutout(CanvasMaterialColor()));',
      );
    case CanvasMaterialOutput.depth:
      sb
        ..writeln('  CanvasQuadCutout(CanvasMaterialColor());')
        ..writeln('  frag_color = vec4(v_view_depth, cutout_info.cutout.yzw);');
    case CanvasMaterialOutput.shadow:
      sb
        ..writeln('  CanvasQuadCutout(CanvasMaterialColor());')
        ..writeln('  frag_color = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0);');
    case CanvasMaterialOutput.velocity:
      sb
        ..writeln('  CanvasQuadCutout(CanvasMaterialColor());')
        ..writeln(
          '  vec2 previous = v_previous_clip.xy / '
          'max(v_previous_clip.w, 1e-6) -',
        )
        ..writeln('                  motion_jitter.jitter.zw;')
        ..writeln('  vec2 still =')
        ..writeln(
          '      v_still_clip.xy / max(v_still_clip.w, 1e-6) - '
          'motion_jitter.jitter.zw;',
        )
        ..writeln('  frag_color = vec4((still.x - previous.x) * 0.5,')
        ..writeln(
          '                    -(still.y - previous.y) * 0.5, 1.0, 1.0);',
        );
  }
  sb.writeln('}');
  return sb.toString();
}

// Writes the symbol the shader reads each of [material]'s features through.
// With [fixed], the ones in it are true and the rest false. Without, each
// follows its hidden parameter.
void _writeFeatureSymbols(
  StringBuffer sb,
  FmatDocument material,
  Set<String>? fixed,
) {
  if (material.features.isEmpty) return;
  for (final feature in material.features) {
    final value = fixed == null
        ? '($kMaterialParamsInstance.${featureParameterName(feature)} > 0.5)'
        : '${fixed.contains(feature)}';
    sb.writeln('#define ${featureSymbol(feature)} $value');
  }
  sb.writeln();
}

/// Emits the full-screen sky fragment GLSL for a `sky { }` material.
///
/// The engine's sky vertex shader supplies the world view direction as
/// `v_ray`; the generated `main()` calls the author's `Sky()` and outputs
/// linear HDR radiance with premultiplied alpha.
String _emitSkyGlsl(
  FmatDocument material, {
  required Iterable<String> defines,
  Set<String>? fixedFeatures,
}) {
  final sb = StringBuffer();
  sb.writeln('// Generated from a .fmat sky by flutter_scene. Do not edit.');
  for (final define in defines) {
    sb.writeln('#define $define');
  }
  if (!material.useEnvironment) {
    // Same dead-block hazard as an unlit surface material; the skybox vertex
    // stage owns binding 0.
    sb.writeln('#define FLUTTER_SCENE_NO_ENGINE_RADIANCE');
  }
  sb.writeln('#include <pbr.glsl>');
  sb.writeln('#include <texture.glsl>');
  sb.writeln();

  final uniforms = material.uniformParameters.toList();
  final samplers = material.fragmentSamplerParameters.toList();
  if (uniforms.isNotEmpty) {
    // The vertex stage declares the same block at its highp default, and a
    // block shared by both stages must match member precision to link on
    // WebGL2, so the members stay highp under the fragment mediump default.
    sb.writeln('uniform $kMaterialParamsBlock {');
    for (final p in uniforms) {
      sb.writeln('  highp ${p.type.glslType} ${p.name};');
    }
    sb.writeln('}');
    sb.writeln('$kMaterialParamsInstance;');
    sb.writeln();
  }
  _writeFeatureSymbols(sb, material, fixedFeatures);
  if (uniforms.isNotEmpty || samplers.isNotEmpty || material.useEnvironment) {
    // Same keep-alive as the surface fragment shader; see
    // _fragmentKeepAliveTerm.
    sb.writeln('uniform $kFragmentKeepAliveBlock { vec4 keep_alive; }');
    sb.writeln('$kFragmentKeepAliveInstance;');
    sb.writeln();
  }

  for (final p in samplers) {
    sb.writeln('uniform ${p.type.glslType} ${p.name};');
  }
  if (samplers.isNotEmpty) sb.writeln();

  if (material.useEnvironment) {
    sb.writeln(
      '// The environment\'s prefiltered radiance, bound by the engine in',
    );
    sb.writeln(
      '// whichever layout it uses (2D equirect or cube). Sample through',
    );
    sb.writeln('// SampleEnvironment(direction, roughness).');
    sb.writeln('uniform RadianceSampler prefiltered_radiance;');
    sb.writeln();
    sb.writeln('vec3 SampleEnvironment(vec3 direction, float roughness) {');
    sb.writeln(
      '  return SampleRadianceEnv(prefiltered_radiance, direction, roughness);',
    );
    sb.writeln('}');
    sb.writeln();
  }

  sb.writeln('in vec3 v_ray;');
  sb.writeln('out vec4 frag_color;');
  sb.writeln();

  // Map compiler errors in the author's code back to the .fmat source line.
  sb.writeln('#line ${material.fragmentSourceLine}');
  sb.write(material.fragmentSource);
  if (!material.fragmentSource.endsWith('\n')) sb.writeln();
  sb.writeln();

  sb.writeln('void main() {');
  sb.writeln('  // Linear HDR radiance, premultiplied alpha (opaque sky).');
  sb.writeln('  frag_color = vec4(Sky(normalize(v_ray)), 1.0);');
  var keepAlive = _fragmentKeepAliveTerm(material, uniforms, samplers);
  // A sky that requires the environment but never calls SampleEnvironment
  // would let the compiler strip the radiance samplers and layout block the
  // engine binds unconditionally; a zero-multiplied sample keeps them live.
  if (material.useEnvironment &&
      !RegExp(r'\bSampleEnvironment\b').hasMatch(material.fragmentSource)) {
    const envTerm = 'SampleEnvironment(vec3(0.0, 1.0, 0.0), 1.0).x';
    keepAlive = keepAlive == null ? envTerm : '($keepAlive + $envTerm)';
  }
  if (keepAlive != null) {
    sb.writeln('  if ($kFragmentKeepAliveInstance.keep_alive.x != 0.0) {');
    sb.writeln(
      '    frag_color.r += '
      '$kFragmentKeepAliveInstance.keep_alive.x * $keepAlive;',
    );
    sb.writeln('  }');
  }
  sb.writeln('}');

  return sb.toString();
}

/// Builds the JSON-serializable metadata sidecar for [material].
Map<String, Object?> buildSidecar(FmatDocument material) {
  return <String, Object?>{
    'name': material.name,
    'framework_varying_schema': kFrameworkVaryingSchemaVersion,
    'domain': material.domain.name,
    if (material.useEnvironment) 'use_environment': true,
    'shading_model': material.shadingModel.name,
    if (!material.environmentLighting) 'environment_lighting': false,
    if (material.alphaToCoverage) 'alpha_to_coverage': true,
    if (material.alphaHash) 'alpha_hash': true,
    if (material.writesDepthOverride) 'writes_depth_override': true,
    if (material.text) 'text': textEntryName(material.name),
    'blending': material.blending.name,
    if (material.blendEquation != null)
      'blend_equation': material.blendEquation!.toJson(),
    'culling': material.culling.name,
    if (material.depthWrite) 'depth_write': true,
    if (material.effectsDepth) 'effects_depth': true,
    if (material.depthTest != FmatDepthTest.lessEqual)
      'depth_test': material.depthTest.token,
    if (material.depthLayer != 0) 'depth_layer': material.depthLayer,
    if (material.renderOrder != 0) 'render_order': material.renderOrder,
    if (material.engineInputs.isNotEmpty)
      'engine_inputs': material.engineInputs,
    if (material.sceneColorReach != null)
      'scene_color_reach': material.sceneColorReach,
    if (material.features.isNotEmpty) 'features': material.features,
    if (material.domain == FmatDomain.canvas)
      // Entry names by record kind, then by output, of the entries built.
      'canvas': <String, Object?>{
        for (final kind in CanvasMaterialKind.values)
          if (canvasMaterialOutputs(material, kind).isNotEmpty)
            kind.name: <String, Object?>{
              for (final output in canvasMaterialOutputs(material, kind))
                output.name: canvasMaterialEntryName(material, output, kind),
            },
      },
    'uniform_block': kMaterialParamsBlock,
    // Always written, so a sidecar without it is from an older build.
    'attributes': [
      for (final a in material.attributes)
        <String, Object?>{'name': a.name, 'components': a.components},
    ],
    // Declared order plus the resolved record offsets, so the runtime lays out
    // the instance-rate buffer without re-deriving the padding rule.
    if (material.instanceAttributes.isNotEmpty)
      'instance_attributes': [
        for (final a in material.instanceAttributes)
          <String, Object?>{
            'name': a.name,
            'type': a.type.glslType,
            'offset': a.byteOffset,
          },
      ],
    if (material.instanceAttributes.isNotEmpty)
      'instance_record_bytes': material.instanceRecordBytes,
    if (materialDepthSurfaceKinds(material) case final depthKinds
        when depthKinds.isNotEmpty)
      'depth_surface': <String, Object?>{
        for (final kind in depthKinds)
          kind.sidecarKey: depthSurfaceEntryName(material, kind),
      },
    if (materialHasShadowTransmission(material))
      'shadow_transmission': shadowTransmissionEntryName(material),
    if (material.hasVertexStage)
      'vertex': <String, Object?>{
        for (final variant in kVertexVariants.keys)
          if (variant != 'velocity' ||
              materialVertexDisplacesPosition(material))
            variant: vertexVariantEntryName(material, variant),
      },
    if (materialVertexDisplacesPosition(material))
      'velocity_parameters': [
        for (final p in velocityUniformParameters(material)) p.name,
      ],
    if (materialVertexDisplacesPosition(material) &&
        materialVertexReadsCameraPosition(material))
      'vertex_reads_camera_position': true,
    if (materialVertexUsesFullAttributes(material))
      'vertex_needs_full_attributes': true,
    if (material.hasVertexStage && !materialVertexDisplacesPosition(material))
      'vertex_displaces_position': false,
    'parameters': [
      for (final p in material.uniformParameters)
        <String, Object?>{
          'name': p.name,
          'type': p.type.glslType,
          if (p.defaultValue != null) 'default': p.defaultValue,
          if (p.hint != null) 'hint': _hintJson(p.hint!),
        },
    ],
    'samplers': [
      for (final p in material.samplerParameters)
        <String, Object?>{
          'name': p.name,
          'type': p.type.glslType,
          if (p.vertexStage) 'stage': 'vertex',
          if (p.hint != null) 'hint': _hintJson(p.hint!),
        },
    ],
  };
}

Map<String, Object?> _hintJson(FmatHint hint) {
  return switch (hint.kind) {
    FmatHintKind.range => <String, Object?>{
      'kind': 'range',
      'min': hint.rangeMin,
      'max': hint.rangeMax,
      'step': hint.rangeStep,
    },
    FmatHintKind.sourceColor => const {'kind': 'source_color'},
    FmatHintKind.defaultWhite => const {'kind': 'default_white'},
    FmatHintKind.defaultBlack => const {'kind': 'default_black'},
    FmatHintKind.defaultNormal => const {'kind': 'default_normal'},
    FmatHintKind.defaultTransparent => const {'kind': 'default_transparent'},
  };
}
