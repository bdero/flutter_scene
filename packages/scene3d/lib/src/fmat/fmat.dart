// The `.fmat` custom-material preprocessor: parse a declarative material into
// an AST, then emit standard GLSL plus a metadata sidecar for `impellerc` and
// the runtime. This is pure Dart with no GPU dependency; the build hook
// (package:flutter_scene/build.dart) drives it, and the runtime consumes the
// sidecar.

import 'package:scene3d/src/fmat/fmat_ast.dart';
import 'package:scene3d/src/fmat/fmat_emitter.dart';
import 'package:scene3d/src/fmat/fmat_parser.dart';

export 'package:scene3d/src/fmat/fmat_ast.dart';
export 'package:scene3d/src/fmat/fmat_emitter.dart'
    show
        CanvasMaterialKind,
        CanvasMaterialOutput,
        canvasMaterialBoundResources,
        canvasMaterialEntryName,
        canvasMaterialOutputs,
        emitCanvasGlsl,
        emitFragmentGlsl,
        emitVertexGlsl,
        forwardedInstanceAttributes,
        vertexVariantEntryName,
        kVertexVariants,
        buildSidecar,
        kFrameworkVaryingSchemaVersion,
        kMaterialParamsBlock,
        kMaterialParamsInstance,
        materialHasShadowTransmission,
        shadowTransmissionEntryName;
export 'package:scene3d/src/fmat/fmat_parser.dart' show parseFmat;

/// The result of preprocessing a `.fmat` source: the parsed material, the
/// emitted GLSL fragment shader, the per-variant vertex shaders (empty unless
/// the material has a `vertex { }` block), and the metadata sidecar.
class FmatCompilation {
  FmatCompilation({
    required this.material,
    required this.glsl,
    required this.vertexGlsl,
    required this.sidecar,
  });

  final FmatDocument material;
  final String glsl;

  /// The generated vertex shaders keyed by shader-bundle entry name, or empty
  /// when the material does not customize the vertex stage.
  final Map<String, String> vertexGlsl;
  final Map<String, Object?> sidecar;
}

/// Parses, validates, and emits [source]. Throws [FmatException] on error.
FmatCompilation compileFmat(String source, {String? fileName}) {
  final material = parseFmat(source, fileName: fileName);
  return FmatCompilation(
    material: material,
    glsl: emitFragmentGlsl(material),
    vertexGlsl: emitVertexGlsl(material),
    sidecar: buildSidecar(material),
  );
}
