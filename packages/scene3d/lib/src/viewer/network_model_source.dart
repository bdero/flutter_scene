import 'dart:typed_data';

import 'package:scene_core/src/base/listenable.dart';
import 'package:scene3d/src/declarative/scene_model_binding.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/viewer/network_fetch_stub.dart'
    if (dart.library.io) 'package:scene3d/src/viewer/network_fetch_io.dart'
    if (dart.library.js_interop) 'package:scene3d/src/viewer/network_fetch_web.dart';

/// A [SceneModelSource] that can say how far its load has got.
///
/// A `ModelViewer` passes the fraction to its placeholder builder.
/// {@category Widgets}
abstract interface class ModelLoadProgress {
  /// The fraction loaded so far, from 0 to 1, of the load in flight, or
  /// null when none is. Its value is null while the total is unknown.
  SceneValueListenable<double?>? get loadProgress;
}

/// A model that could not be downloaded.
/// {@category Widgets}
class NetworkModelException implements Exception {
  /// A failed download of [url].
  const NetworkModelException(this.url, {this.statusCode, this.cause});

  /// The address that was requested.
  final String url;

  /// The response status, or null when no response arrived.
  final int? statusCode;

  /// The transport error behind the failure, if there was one.
  final Object? cause;

  @override
  String toString() {
    final reason = statusCode != null ? 'HTTP $statusCode' : '$cause';
    return 'NetworkModelException: could not load $url ($reason)';
  }
}

/// Downloads a `.glb` model, or a `.gltf` with the files beside it, over HTTP.
///
/// Models are shared by [url]. Viewers showing the same address download and
/// import it once, and requests made while a download is in flight join it.
/// A response outside the 200s and a transport failure both throw a
/// [NetworkModelException].
/// {@category Widgets}
class NetworkModelSource extends SceneModelSource implements ModelLoadProgress {
  /// Downloads the model at [url], sending [headers] with the request.
  const NetworkModelSource(this.url, {this.headers});

  /// The address of the `.glb` or `.gltf` file.
  final String url;

  /// Extra request headers, for an authorized download say. Not part of the
  /// model's identity.
  final Map<String, String>? headers;

  static final Map<String, _Download> _downloads = {};

  @override
  String get cacheKey => 'network:$url';

  @override
  SceneValueListenable<double?>? get loadProgress => _downloads[url]?.progress;

  // TODO(viewer): Keep downloaded models across an unmount. The shared
  // template is dropped with its last viewer, so a viewer scrolled out of a
  // lazy list and back downloads again unless the HTTP cache answers. Add a
  // bounded keep-alive to the template cache (TODO(model-cache-keepalive) in
  // declarative.dart) and this follows.
  // TODO(viewer): Cancel a download nobody is waiting for. A viewer
  // removed mid-load leaves its request running to the end. It needs
  // SceneModelSource to learn that its last user left, then an abort of the
  // HttpClientRequest, or an AbortController on the web.
  @override
  Future<Uint8List> load() {
    final existing = _downloads[url];
    if (existing != null) return existing.bytes;
    final download = _Download();
    _downloads[url] = download;
    download.bytes = _fetch(download);
    return download.bytes;
  }

  @override
  Future<Node> createNode() async {
    final bytes = await load();
    // Buffers and images a file keeps beside it resolve against its address.
    Future<Uint8List> beside(String uri) => fetchModelBytes(
      Uri.base.resolve(url).resolve(uri).toString(),
      headers,
      (_, _) {},
    );
    return _isBinary(bytes)
        ? Node.fromGlbBytes(bytes, resolveUri: beside)
        : Node.fromGltfBytes(bytes, resolveUri: beside);
  }

  // A `.glb` starts with `glTF`, and a `.gltf` is JSON.
  static bool _isBinary(Uint8List bytes) =>
      bytes.length >= 4 &&
      bytes[0] == 0x67 &&
      bytes[1] == 0x6c &&
      bytes[2] == 0x54 &&
      bytes[3] == 0x46;

  Future<Uint8List> _fetch(_Download download) async {
    try {
      final bytes = await fetchModelBytes(
        url,
        headers,
        (received, total) =>
            download.progress.value = total == null || total <= 0
            ? null
            : (received / total).clamp(0.0, 1.0),
      );
      download.progress.value = 1.0;
      return bytes;
    } on NetworkModelException {
      rethrow;
    } catch (error) {
      throw NetworkModelException(url, cause: error);
    } finally {
      _downloads.remove(url);
    }
  }
}

class _Download {
  final SceneValueNotifier<double?> progress = SceneValueNotifier<double?>(
    null,
  );
  late final Future<Uint8List> bytes;
}
