import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'package:scene3d/src/viewer/network_model_source.dart'
    show NetworkModelException;

/// Downloads [url], reporting bytes received against the expected total
/// (null when the server does not say) through [onProgress].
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
  final body = response.body;
  if (body == null) return Uint8List(0);
  // The length is of the body as sent, so it means nothing for a compressed
  // one, whose chunks arrive decoded.
  final encoding = response.headers.get('content-encoding');
  final total = encoding == null || encoding == 'identity'
      ? int.tryParse(response.headers.get('content-length') ?? '')
      : null;
  final bytes = BytesBuilder(copy: false);
  onProgress(0, total);
  final reader = body.getReader() as web.ReadableStreamDefaultReader;
  while (true) {
    final chunk = await reader.read().toDart;
    if (chunk.done) break;
    bytes.add((chunk.value! as JSUint8Array).toDart);
    onProgress(bytes.length, total);
  }
  return bytes.takeBytes();
}
