import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../node.dart';
import 'render_graph.dart';

/// Per-view handoff from strand visibility to the temporal resolve.
final class StrandTaaFrame extends RenderGraphPass {
  StrandTaaFrame({
    required this.previousViewProjection,
    required this.previousModels,
    this.previousWetness = const {},
  });

  static const key = 'strand_taa_frame';

  final Matrix4? previousViewProjection;
  final Map<Node, Matrix4> previousModels;
  final Map<Node, Matrix4> currentModels = {};
  final Map<Object, double> previousWetness;
  final Map<Object, double> currentWetness = {};
  gpu.Texture? metadata;

  @override
  String get name => 'Strand temporal inputs';

  @override
  void execute(RenderGraphContext context) => context.blackboard.set(key, this);
}
