// Checks a compiled shader bundle for the shapes that compile cleanly but
// misbehave on some backends.

import 'dart:convert';

import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;

/// Problems in [bundle] by entry name, one sentence each. [glsl] maps entry
/// names to the GLSL each was compiled from, when known. Only the backends
/// the bundle still carries are checked.
///
/// - A fragment resource left at binding 0 was never assigned one, because
///   the shader declares it and never reads it. Vulkan builds one descriptor
///   layout for both stages, so it collides with the vertex stage's binding 0
///   and the draw is dropped, and the WGSL sidecar cannot match it to Tint's
///   output.
/// - A sample mask output in an entry that never writes coverage reaches
///   Vulkan and WebGPU as a mask of 0, which discards every sample. It is read
///   from the SPIR-V, since the Metal output may already have dropped it.
/// - A screen-space derivative in a loop that exits early, which is what a
///   function with early returns compiles to, reads as zero on Direct3D (see
///   [derivativesInsideLoops]). It is read from the OpenGL ES source, the
///   one translated for Direct3D.
/// - A uniform block or sampler the runtime binds for an entry ([bound], by
///   entry name) that the compiled entry does not declare under that name.
///   Either nothing that reaches its output reads it, or the compiler
///   renamed it because the name is reserved in some shading language (a
///   sampler named `noise` comes out as `_noise`). Binding it by name then
///   throws on the web and crashes Metal.
Map<String, List<String>> lintShaderBundle(
  fb.ShaderBundle bundle, [
  Map<String, String> glsl = const {},
  Map<String, List<String>> bound = const {},
]) {
  final problems = <String, List<String>>{};
  void add(String name, String problem) => (problems[name] ??= []).add(problem);
  for (final shader in bundle.shaders ?? const <fb.Shader>[]) {
    final name = shader.name ?? '?';
    final expected = bound[name];
    if (expected != null) {
      final missing = <String>{};
      for (final backend in [
        shader.vulkan,
        shader.openglEs,
        shader.metalDesktop,
        shader.metalIos,
      ].nonNulls) {
        final declared = {
          for (final u
              in backend.uniformStructs ?? const <fb.ShaderUniformStruct>[])
            u.name,
          for (final t
              in backend.uniformTextures ?? const <fb.ShaderUniformTexture>[])
            t.name,
        };
        for (final resource in expected) {
          if (declared.contains(resource)) continue;
          missing.add(
            declared.contains('_$resource')
                ? '$resource, which the compiler renamed _$resource because '
                      'the name is reserved'
                : resource,
          );
        }
      }
      if (missing.isNotEmpty) {
        add(
          name,
          'compiles without resources the runtime binds by name '
          '(${missing.join('; ')})',
        );
      }
    }
    final vulkan = shader.vulkan;
    if (vulkan != null && vulkan.stage == fb.ShaderStage.kFragment) {
      final dead = [
        for (final u
            in vulkan.uniformStructs ?? const <fb.ShaderUniformStruct>[])
          if (u.binding == 0) 'block ${u.name}',
        for (final t
            in vulkan.uniformTextures ?? const <fb.ShaderUniformTexture>[])
          if (t.binding == 0) 'sampler ${t.name}',
      ];
      if (dead.isNotEmpty) {
        add(
          name,
          'declares resources it never reads, left at binding 0 '
          '(${dead.join(', ')})',
        );
      }
      final writesCoverage =
          glsl[name]?.contains('ApplyAlphaToCoverage(') ?? true;
      if (!writesCoverage && declaresSampleMask(vulkan.shader ?? const [])) {
        add(
          name,
          'declares a sample mask it never writes, which drops every sample '
          'on Vulkan and WebGPU',
        );
      }
    }
    final gles = shader.openglEs;
    if (gles != null && gles.stage == fb.ShaderStage.kFragment) {
      final inside = derivativesInsideLoops(
        utf8.decode(gles.shader ?? const [], allowMalformed: true),
      );
      if (inside.isNotEmpty) {
        add(
          name,
          'takes a screen-space derivative (${inside.toSet().join(', ')}) in '
          'a function that returns or discards early, or one called from it, '
          'which reads as zero on Direct3D',
        );
      }
    }
  }
  return problems;
}

/// Whether the SPIR-V module in [bytes] decorates a variable as the
/// `SampleMask` builtin.
bool declaresSampleMask(List<int> bytes) {
  // SPIR-V 1.6 section 2.3: a 5-word header, then instructions whose first
  // word holds the word count (high 16 bits) and opcode (low 16 bits).
  // OpDecorate is opcode 71, Decoration BuiltIn is 11, BuiltIn SampleMask
  // is 20.
  if (bytes.length < 20 || bytes.length % 4 != 0) return false;
  int word(int i) =>
      bytes[i * 4] |
      bytes[i * 4 + 1] << 8 |
      bytes[i * 4 + 2] << 16 |
      bytes[i * 4 + 3] << 24;
  if (word(0) != 0x07230203) return false;
  final count = bytes.length ~/ 4;
  var i = 5;
  while (i < count) {
    final head = word(i);
    final length = head >> 16;
    if (length == 0) return false;
    if ((head & 0xFFFF) == 71 &&
        length >= 4 &&
        word(i + 2) == 11 &&
        word(i + 3) == 20) {
      return true;
    }
    i += length;
  }
  return false;
}

/// [problems] from [lintShaderBundle], one `entry: problem` line each.
String describeLintProblems(Map<String, List<String>> problems) => [
  for (final MapEntry(key: entry, value: list) in problems.entries)
    for (final problem in list) '$entry: $problem',
].join('\n');

final RegExp _loopToken = RegExp(
  r'\bdo\b|\bfor\s*\(|\bwhile\s*\(|[{}]|'
  r'\b(dFdx|dFdy|dfdx|dfdy|fwidth)\s*\(|'
  r'\b(break|continue|return|discard|discard_fragment)\b',
);

// An open brace: a loop body, or a block.
final class _Scope {
  _Scope(this.isLoop);

  final bool isLoop;
  bool exitsEarly = false;
  final List<int> derivatives = [];
}

/// The screen-space derivative calls in [source] (compiled GLSL or MSL) that
/// sit inside a loop a `break`, `continue`, `return` or `discard` leaves
/// early, by name.
///
/// A function with early returns is inlined as a single-pass loop its
/// returns break out of, around its whole body. Direct3D rejects derivatives
/// inside a loop that exits early, so shaders translated for it read them as
/// zero there, which hardens every edge antialiased from them. A function
/// that takes a derivative, and every function that calls it, must return
/// once.
///
/// Implicit-LOD texture reads in such a loop sample level 0 there as well.
/// They are not reported, since the engine's own are all of textures with
/// one level, and the compiled source does not say which those are.
List<String> derivativesInsideLoops(String source) {
  final names = <String>[];
  final flagged = <int>{};
  final scopes = <_Scope>[];
  var loopAhead = false;
  for (final match in _loopToken.allMatches(source)) {
    final token = match.group(0)!;
    final derivative = match.group(1);
    if (derivative != null) {
      for (final scope in scopes) {
        if (scope.isLoop) scope.derivatives.add(names.length);
      }
      names.add(derivative);
    } else if (match.group(2) != null) {
      for (final scope in scopes) {
        scope.exitsEarly = true;
      }
    } else if (token == '{') {
      scopes.add(_Scope(loopAhead));
      loopAhead = false;
    } else if (token == '}') {
      if (scopes.isEmpty) continue;
      final scope = scopes.removeLast();
      if (scope.isLoop && scope.exitsEarly) flagged.addAll(scope.derivatives);
    } else if (token == 'do' || token.startsWith('for')) {
      loopAhead = true;
    } else {
      // A `while` after a closing brace ends a do loop rather than opening
      // a loop of its own.
      final before = source.substring(0, match.start).trimRight();
      if (!before.endsWith('}')) loopAhead = true;
    }
  }
  return [
    for (var i = 0; i < names.length; i++)
      if (flagged.contains(i)) names[i],
  ];
}
