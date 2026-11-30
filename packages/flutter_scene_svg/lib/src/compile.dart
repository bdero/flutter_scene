import 'dart:typed_data';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart';

/// Compiles SVG [source] to the vector graphics format `SvgDrawing.decode`
/// reads, as Flutter's SVG rendering compiles at runtime: with the
/// optimizers that need native path operations off, so the commands are the
/// SVG's own. [debugName] names the source in warnings.
///
/// {@category SVG}
Uint8List compileSvg(String source, {String debugName = 'svg'}) => encodeSvg(
  xml: source,
  debugName: debugName,
  enableClippingOptimizer: false,
  enableMaskingOptimizer: false,
  enableOverdrawOptimizer: false,
);
