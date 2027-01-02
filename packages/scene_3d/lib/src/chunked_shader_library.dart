import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// A shader library whose shaders arrive in chunks, each fetched when
/// something first needs one of its shaders.
///
/// [core] holds what loaded with the library. A shader of a chunk that has
/// not arrived reads as null, like one the library lacks, and [awaits] tells
/// the two apart.
@internal
final class ChunkedShaderLibrary extends gpu.ShaderLibrary {
  /// [chunkKeys] maps each chunk to the asset key of its bundle, and
  /// [chunkOf] an entry name to its chunk, or to null for [core].
  ChunkedShaderLibrary({
    required this.core,
    required Map<String, String> chunkKeys,
    required String? Function(String entry) chunkOf,
    Future<gpu.ShaderLibrary?> Function(String key)? load,
    void Function(gpu.ShaderLibrary library)? onLoaded,
  }) : _keys = chunkKeys,
       _chunkOf = chunkOf,
       _load = load ?? gpu.loadShaderLibraryAsync,
       _onLoaded = onLoaded {
    _unloaded += chunkKeys.length;
  }

  final gpu.ShaderLibrary core;
  final Map<String, String> _keys;
  final String? Function(String entry) _chunkOf;
  final Future<gpu.ShaderLibrary?> Function(String key) _load;
  final void Function(gpu.ShaderLibrary library)? _onLoaded;

  final Map<String, gpu.ShaderLibrary> _loaded = {};
  final Map<String, Future<void>> _loading = {};
  final Set<String> _failed = {};

  /// Every chunk this library was split into, loaded or not.
  Iterable<String> get chunks => _keys.keys;

  /// The chunk holding [entry], or null when [core] does or the library was
  /// built without that chunk.
  String? chunkOf(String entry) {
    final chunk = _chunkOf(entry);
    return chunk != null && _keys.containsKey(chunk) ? chunk : null;
  }

  /// Whether [chunk] has loaded. True for a chunk this library was built
  /// without, which has nothing to wait for.
  bool isLoaded(String chunk) =>
      _loaded.containsKey(chunk) || !_keys.containsKey(chunk);

  /// Whether [chunk] is still to arrive: not loaded, and its load has not
  /// failed.
  bool awaitsChunk(String chunk) =>
      !isLoaded(chunk) && !_failed.contains(chunk);

  /// Whether [entry]'s shader is in a chunk that has yet to arrive. False
  /// once its load failed, so nothing waits on it forever.
  bool awaits(String entry) {
    final chunk = chunkOf(entry);
    return chunk != null &&
        !_loaded.containsKey(chunk) &&
        !_failed.contains(chunk);
  }

  @override
  gpu.Shader? operator [](String shaderName) {
    final chunk = chunkOf(shaderName);
    if (chunk == null) return core[shaderName];
    return _loaded[chunk]?[shaderName];
  }

  /// Starts [chunk] loading without awaiting it. A failure is reported once
  /// and not retried from here.
  void request(String chunk) {
    if (isLoaded(chunk) ||
        _loading.containsKey(chunk) ||
        _failed.contains(chunk)) {
      return;
    }
    _start(chunk).then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        _failed.add(chunk);
        reportEngineError(
          error,
          stack,
          context:
              'while loading the "$chunk" shaders. What draws with them '
              'falls back or draws nothing',
        );
      },
    );
  }

  /// Loads [chunks] and completes when all have arrived. Retries one whose
  /// load failed, and completes with the first error.
  Future<void> load(Iterable<String> chunks) => Future.wait([
    for (final chunk in chunks)
      if (!isLoaded(chunk)) _start(chunk),
  ]);

  Future<void> _start(String chunk) {
    _failed.remove(chunk);
    return _loading[chunk] ??= () async {
      try {
        final key = _keys[chunk]!;
        final library = await _load(key);
        if (library == null) {
          throw StateError(
            'Could not load the shader bundle "$key". It is compiled for the '
            'engine and target that built the app, so rebuild after changing '
            'Flutter versions or platforms.',
          );
        }
        _onLoaded?.call(library);
        _loaded[chunk] = library;
        _generation++;
        _unloaded--;
      } finally {
        _loading.remove(chunk);
        _settled = null;
      }
    }();
  }

  /// Completes when the chunk loads in flight settle, successfully or not,
  /// or null when none is in flight. Never completes with an error. The same
  /// future while the same loads are in flight.
  Future<void>? get pendingLoad {
    if (_loading.isEmpty) return null;
    if (_settledCount != _loading.length) {
      _settledCount = _loading.length;
      _settled = null;
    }
    return _settled ??= Future.wait([
      for (final load in _loading.values)
        load.then<void>((_) {}, onError: (Object _) {}),
    ]).then<void>((_) {});
  }

  Future<void>? _settled;
  int _settledCount = 0;

  /// Whether a chunk load is in flight.
  bool get isLoading => _loading.isNotEmpty;

  /// Whether any chunked library has a chunk that has not loaded, which is
  /// the only time a draw can find its shader still to arrive.
  static bool get hasUnloadedChunks => _unloaded > 0;
  static int _unloaded = 0;

  /// The count of chunk arrivals across every chunked library, which a cache
  /// of lookups in one re-reads on a change of.
  static int get generation => _generation;
  static int _generation = 0;
}

/// Set while a frame is drawn that found a shader chunk still to arrive, so
/// the frame is incomplete and must not be shown. The scene clears it before
/// each view and reads it after.
@internal
bool shaderChunkMissed = false;
