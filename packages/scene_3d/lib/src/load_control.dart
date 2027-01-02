import 'dart:async';

/// Stops a load that is no longer wanted.
///
/// Pass one to a loader and call [cancel] when its result will not be used,
/// when a screen closes or a newer request replaces an older one. The load
/// stops at its next step and its future completes with a
/// [LoadCancelledException]. Work already handed to the GPU or to another
/// isolate finishes, and what it made is collected.
///
/// ```dart
/// final token = LoadCancelToken();
/// final model = Node.fromGlbBytes(bytes, cancelToken: token);
/// // Later, when the model is no longer needed.
/// token.cancel();
/// ```
///
/// A loader started inside [runWithLoadControl] with no token of its own
/// uses that scope's, which is how a model source reaches the token of the
/// widget that asked for it. See [LoadCancelToken.current].
/// {@category Assets and loading}
class LoadCancelToken {
  /// Creates a token that has not been cancelled.
  LoadCancelToken();

  final Completer<void> _cancelled = Completer<void>();

  /// Whether [cancel] has been called.
  bool get isCancelled => _cancelled.isCompleted;

  /// Completes when [cancel] is called. A source uses it to abort work no
  /// step of the engine's can reach, a network request say.
  Future<void> get whenCancelled => _cancelled.future;

  /// Stops every load holding this token. Safe to call more than once.
  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }

  /// Throws a [LoadCancelledException] when [cancel] has been called.
  void throwIfCancelled() {
    if (isCancelled) throw const LoadCancelledException();
  }

  /// The token of the enclosing [runWithLoadControl], or null outside one.
  static LoadCancelToken? get current =>
      Zone.current[_tokenKey] as LoadCancelToken?;
}

/// Thrown by a load whose [LoadCancelToken] was cancelled.
/// {@category Assets and loading}
class LoadCancelledException implements Exception {
  /// Creates the exception.
  const LoadCancelledException();

  @override
  String toString() => 'LoadCancelledException: the load was cancelled';
}

/// What a load is doing, in the order the stages run.
/// {@category Assets and loading}
enum LoadStage {
  /// Fetching and parsing the file.
  reading(0.0, 0.15),

  /// Packing vertex and index data.
  geometry(0.15, 0.3),

  /// Decoding and uploading textures, the stage that counts items.
  textures(0.3, 0.9),

  /// Building materials.
  materials(0.9, 0.95),

  /// Assembling the node graph.
  building(0.95, 1.0);

  const LoadStage(this._start, this._end);

  // The share of the whole load each stage is taken to be, by where it
  // starts and ends.
  final double _start;
  final double _end;
}

/// How far a load has got.
/// {@category Assets and loading}
class LoadProgress {
  /// Creates a progress report.
  const LoadProgress(this.stage, {this.completed = 0, this.total = 0});

  /// A finished load.
  const LoadProgress.done()
    : stage = LoadStage.building,
      completed = 1,
      total = 1;

  /// The stage under way.
  final LoadStage stage;

  /// Items finished in [stage], out of [total].
  final int completed;

  /// Items in [stage], or zero when the stage does not count.
  final int total;

  /// The fraction of the whole load done, from 0 to 1.
  ///
  /// An estimate that only moves forward. Each stage is given a fixed share
  /// of the bar, with textures the largest, since their cost is not known
  /// before they decode.
  double get fraction {
    if (total <= 0 || completed <= 0) return stage._start;
    // The end itself, so the next stage never starts below this one.
    if (completed >= total) return stage._end;
    return stage._start + (stage._end - stage._start) * (completed / total);
  }

  @override
  String toString() => total > 0
      ? 'LoadProgress(${stage.name} $completed/$total)'
      : 'LoadProgress(${stage.name})';
}

/// Receives each [LoadProgress] a load reports.
/// {@category Assets and loading}
typedef LoadProgressCallback = void Function(LoadProgress progress);

const Symbol _tokenKey = #scene_3d.loadCancelToken;
const Symbol _progressKey = #scene_3d.loadProgress;

/// Runs [body] so that every loader it starts with no token or progress
/// callback of its own uses [cancelToken] and [onProgress].
///
/// This carries cancellation and progress through code that has no
/// parameter for them, a model source's `createNode` for one.
/// {@category Assets and loading}
R runWithLoadControl<R>(
  R Function() body, {
  LoadCancelToken? cancelToken,
  LoadProgressCallback? onProgress,
}) => runZoned(
  body,
  zoneValues: {
    if (cancelToken != null) _tokenKey: cancelToken,
    if (onProgress != null) _progressKey: onProgress,
  },
);

/// Reports [progress] to the enclosing [runWithLoadControl], and does
/// nothing outside one.
///
/// For a model source that does work of its own before the engine's
/// loaders start, a download say, reported as [LoadStage.reading].
/// {@category Assets and loading}
void reportLoadProgress(LoadProgress progress) =>
    ambientLoadProgress?.call(progress);

/// The progress callback of the enclosing [runWithLoadControl], or null.
LoadProgressCallback? get ambientLoadProgress =>
    Zone.current[_progressKey] as LoadProgressCallback?;

/// The token and progress callback a loader should use, its own when given
/// and the enclosing scope's otherwise.
({LoadCancelToken? token, LoadProgressCallback? progress}) resolveLoadControl(
  LoadCancelToken? cancelToken,
  LoadProgressCallback? onProgress,
) => (
  token: cancelToken ?? LoadCancelToken.current,
  progress: onProgress ?? ambientLoadProgress,
);
