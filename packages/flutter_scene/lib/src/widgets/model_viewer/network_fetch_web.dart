import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:flutter_scene/src/widgets/model_viewer/network_model_source.dart'
    show NetworkModelException;

/// Downloads [url], reporting bytes received against the expected total
/// (null when the server does not say) through [onProgress].
// TODO(viewer): Report progress on the web. Read the response body
// through its ReadableStream reader, chunk by chunk, against the
// Content-Length header, in place of one arrayBuffer() call.
Future<Uint8List> fetchModelBytes(
  String url,
  Map<String, String>? headers,
  void Function(int received, int? total) onProgress,
) async {
  final init = web.RequestInit();
  if (headers != null) {
    final requestHeaders = web.Headers();
    headers.forEach((name, value) => requestHeaders.set(name, value));
    init.headers = requestHeaders;
  }
  final response = await web.window.fetch(url.toJS, init).toDart;
  if (!response.ok) {
    throw NetworkModelException(url, statusCode: response.status);
  }
  final buffer = await response.arrayBuffer().toDart;
  return buffer.toDart.asUint8List();
}
