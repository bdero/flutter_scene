/// The part of compiling a `.fmat` outside a build that is the same whatever
/// runs the compiler, a process on a desktop or a module in a page: which
/// shaders it takes, the lint over what comes out, and building again
/// without the depth passes that fail.
library;

import 'dart:typed_data';

import 'package:scene3d/src/fmat/depth_surface_fallback.dart';
import 'package:scene3d/src/fmat/fmat.dart';
import 'package:scene3d/src/fmat/fmat_emitter.dart'
    show
        depthSurfaceEntryName,
        kDebugViewsDefine,
        kRadianceCubeDefine,
        materialDepthSurfaceKinds,
        materialSamplesEnvironment,
        radianceCubeEntryName,
        textEntryName;
import 'package:scene3d/src/fmat/material_bound_resources.dart';
import 'package:scene3d/src/fmat/shader_bundle_lint.dart';
import 'package:scene3d/src/shader_reflection/shader_diagnostics.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

/// A failed `.fmat` runtime compile. A parse error surfaces as the underlying
/// [FmatException]; this carries the compiler's GLSL errors.
/// {@category Materials}
final class FmatCompileException implements Exception {
  /// A compile that failed with [message].
  FmatCompileException(this.message);

  /// What the compiler said.
  final String message;

  /// The compiler's messages parsed out of [message], with lines where it
  /// reported them. Empty when the log matched no known format.
  List<ShaderCompileDiagnostic> get diagnostics =>
      parseShaderCompileErrors(message);

  @override
  String toString() => message;
}

/// One shader to compile into a material's bundle.
typedef FmatShaderSource = ({bool isVertex, String glsl});

/// What a compiler made of a set of shaders, a bundle or the log of why not.
typedef FmatBundleAttempt = ({Uint8List? bundle, String log});

/// A compiled material, with the metadata that describes what its bundle
/// holds.
typedef FmatBundle = ({Uint8List bytes, Map<String, Object?> sidecar});

/// The shaders a material compiled outside a build draws with, by bundle
/// entry name.
///
/// An environment-sampling material gets the cubemap-radiance twin the
/// offline build emits, because each entry declares only its own sampler
/// type and the runtime resolves the twin whenever the sidecar says the
/// material samples the environment.
Map<String, FmatShaderSource> fmatRuntimeEntries(
  FmatCompilation compiled, {
  bool debugViews = false,
}) {
  final material = compiled.material;
  final name = material.name;
  final needsCube = materialSamplesEnvironment(material);
  final shaded = [if (debugViews) kDebugViewsDefine];
  FmatShaderSource fragment(String glsl) => (isVertex: false, glsl: glsl);
  return {
    name: fragment(
      debugViews ? emitFragmentGlsl(material, defines: shaded) : compiled.glsl,
    ),
    if (needsCube)
      radianceCubeEntryName(name): fragment(
        emitFragmentGlsl(material, defines: [...shaded, kRadianceCubeDefine]),
      ),
    // The text variant and its cube twin, as the offline build emits them.
    if (material.text)
      for (final cube in [false, if (needsCube) true])
        cube
            ? radianceCubeEntryName(textEntryName(name))
            : textEntryName(name): fragment(
          emitFragmentGlsl(
            material,
            defines: [...shaded, if (cube) kRadianceCubeDefine],
            text: true,
          ),
        ),
    for (final kind in materialDepthSurfaceKinds(material))
      depthSurfaceEntryName(material, kind): fragment(
        emitFragmentGlsl(material, depthSurface: kind),
      ),
    for (final MapEntry(:key, :value) in compiled.vertexGlsl.entries)
      key: (isVertex: true, glsl: value),
  };
}

/// Compiles [entries] of [compiled] with [compile] and lints what comes out.
///
/// A material whose own depth passes are all that fails is built again
/// without them, and so is one whose velocity vertex variant does, with what
/// that costs it told to [warn]. [translate] runs on a bundle that passed,
/// for a backend that reads something else, and a [FmatCompileException] it
/// throws is a failure like any other. Throws a [FmatCompileException] for anything
/// else that fails.
Future<FmatBundle> buildFmatBundle(
  FmatCompilation compiled,
  Map<String, FmatShaderSource> entries, {
  required Future<FmatBundleAttempt> Function(
    Map<String, FmatShaderSource> entries,
  )
  compile,
  required void Function(String message) warn,
  Future<Uint8List> Function(Uint8List bundle)? translate,
}) async {
  final material = compiled.material;
  final name = material.name;
  entries = {...entries};
  // Depth-override materials mark `depth_override_fallback` in the sidecar
  // once rebuilt, so the runtime skips the prepass and shadows instead of
  // drawing disagreeing proxy depth.
  final depthEntries = {
    for (final kind in materialDepthSurfaceKinds(material))
      depthSurfaceEntryName(material, kind),
  }.intersection(entries.keys.toSet());
  var withoutDepthPasses = false;
  // The velocity vertex variant is dropped the same way, leaving the
  // engine's motion vectors.
  var velocityEntry = velocityVertexEntryName(compiled.sidecar);
  if (!entries.containsKey(velocityEntry)) velocityEntry = null;
  var withoutVelocity = false;
  final bound = materialBoundResources(material, [
    for (final MapEntry(:key, :value) in entries.entries)
      if (!value.isVertex) key,
  ]);

  Uint8List bytes;
  while (true) {
    final attempt = await compile(entries);
    final bundle = attempt.bundle;
    var log = attempt.log;
    if (bundle != null) {
      final problems = lintShaderBundle(fb.ShaderBundle(bundle), {
        for (final MapEntry(:key, :value) in entries.entries) key: value.glsl,
      }, bound);
      if (problems.isEmpty) {
        if (translate == null) {
          bytes = bundle;
          break;
        }
        try {
          bytes = await translate(bundle);
          break;
        } on FmatCompileException catch (error) {
          log = error.message;
        }
      } else {
        log = describeLintProblems(problems);
      }
    }
    final blamed = entriesFailingOnlyIn(log, {
      if (!withoutDepthPasses) ...depthEntries,
      ?velocityEntry,
    }, entries.keys.toSet());
    if (blamed == null) {
      throw FmatCompileException('"$name" does not compile:\n$log');
    }
    if (velocityEntry != null && blamed.contains(velocityEntry)) {
      entries.remove(velocityEntry);
      velocityEntry = null;
      withoutVelocity = true;
      warn(
        'flutter_scene: material "$name" draws without its velocity vertex '
        'variant, so its motion vectors follow its node and not its vertex '
        'stage. The variant failed to build:\n$log',
      );
    }
    if (!blamed.any(depthEntries.contains)) continue;
    depthEntries.forEach(entries.remove);
    withoutDepthPasses = true;
    final fallbackBehavior = material.writesDepthOverride
        ? 'so it skips depth prepass and shadow casting'
        : 'so it casts shadows and writes depth as solid geometry';
    warn(
      'flutter_scene: material "$name" draws without its own depth passes, '
      '$fallbackBehavior. Its depth fragments failed to build:\n$log',
    );
  }

  var sidecar = compiled.sidecar;
  if (withoutDepthPasses) sidecar = withoutDepthSurfaces(sidecar);
  if (withoutVelocity) sidecar = withoutVelocityVertex(sidecar);
  // The combined sidecar shape: the fragment entry's metadata under its
  // entry name (vertex variants are referenced through its `vertex` map).
  return (bytes: bytes, sidecar: {name: sidecar});
}
