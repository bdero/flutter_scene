// Imports each .glb it is given and writes it back out with the engine's
// exporter, for a glTF validator to check.
//
//   dart run tool/export_corpus_glb.dart <output dir> <model.glb>...
//
// Each `name.glb` becomes `<output dir>/name.export.glb`.
import 'dart:io';

import 'package:scene_3d/export.dart';

void main(List<String> arguments) {
  if (arguments.length < 2) {
    stderr.writeln('usage: export_corpus_glb.dart <output dir> <model.glb>...');
    exitCode = 64;
    return;
  }
  final output = Directory(arguments.first)..createSync(recursive: true);
  for (final path in arguments.skip(1)) {
    final name = path.split(Platform.pathSeparator).last;
    final stem = name.substring(0, name.length - '.glb'.length);
    final warnings = <String>[];
    final exported = exportGlb(
      importGlbToSceneDocument(File(path).readAsBytesSync()),
      onWarning: warnings.add,
    );
    File('${output.path}/$stem.export.glb').writeAsBytesSync(exported);
    stdout.writeln(
      '$name: ${exported.length} bytes, ${warnings.length} warnings',
    );
    for (final warning in warnings) {
      stdout.writeln('  $warning');
    }
  }
}
