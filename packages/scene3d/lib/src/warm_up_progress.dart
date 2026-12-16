/// How far a `Scene.warmUp` has got, for a loading screen.
///
/// [total] is the pipelines the warm-up has found it needs so far, which
/// grows while it is still finding them, so [fraction] can step back. A
/// warm-up given a `sliceBudget` reports between its slices. One without
/// reports once it has started every compile and once they finish.
///
/// {@category Assets and loading}
final class WarmUpProgress {
  /// Creates a report of [prepared] pipelines ready out of [total].
  const WarmUpProgress({
    required this.prepared,
    required this.total,
    required this.done,
  });

  /// The pipelines compiled and ready to draw with.
  final int prepared;

  /// The pipelines the warm-up has found it needs so far, [prepared]
  /// included.
  final int total;

  /// Whether the warm-up has finished.
  final bool done;

  /// [prepared] over [total], from 0 to 1, and 1 once [done].
  double get fraction =>
      done || total == 0 ? (done ? 1.0 : 0.0) : prepared / total;

  @override
  String toString() =>
      'WarmUpProgress($prepared of $total${done ? ', done' : ''})';
}
