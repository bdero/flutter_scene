import 'package:scene3d/src/fmat/fmat.dart';
import 'package:scene3d/src/fmat/fmat_emitter.dart' show depthSurfaceEntryName;
import 'package:scene3d/src/shader_variants/fmat_variants.dart'
    show fmatBoundResources;

/// The uniform blocks and samplers the runtime binds by name for each of
/// [material]'s fragment [entries], for the bundle lint, which checks each
/// is still declared under that name once compiled.
///
/// A surface material's own depth passes are left out, since they declare
/// only what they read.
// TODO(material-bound-resources): list the engine's lighting blocks and
// samplers a surface entry is bound too.
Map<String, List<String>> materialBoundResources(
  FmatDocument material,
  Iterable<String> entries,
) {
  if (material.domain == FmatDomain.canvas) {
    return {
      for (final kind in CanvasMaterialKind.values)
        for (final output in canvasMaterialOutputs(material, kind))
          canvasMaterialEntryName(material, output, kind):
              canvasMaterialBoundResources(material, kind),
    };
  }
  final depthPasses = {
    for (final kind in DepthSurfaceKind.values)
      depthSurfaceEntryName(material, kind),
  };
  final bound = fmatBoundResources(material);
  return {
    if (bound.isNotEmpty)
      for (final entry in entries)
        if (!depthPasses.contains(entry)) entry: bound,
  };
}
