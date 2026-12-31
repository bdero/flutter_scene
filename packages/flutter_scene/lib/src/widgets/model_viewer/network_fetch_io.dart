import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/src/widgets/model_viewer/network_model_source.dart'
    show NetworkModelException;

/// Downloads [url], reporting bytes received against the expected total
/// (null when the server does not say) through [onProgress].
Future<Uint8List> fetchModelBytes(
  String url,
  Map<String, String>? headers,
  void Function(int received, int? total) onProgress,
) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse(url));
    headers?.forEach(request.headers.set);
    final response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>();
      throw NetworkModelException(url, statusCode: response.statusCode);
    }
    // Negative when the length is unknown, as for a compressed body.
    final total = response.contentLength >= 0 ? response.contentLength : null;
    final bytes = BytesBuilder(copy: false);
    onProgress(0, total);
    await for (final chunk in response) {
      bytes.add(chunk);
      onProgress(bytes.length, total);
    }
    return bytes.takeBytes();
  } finally {
    client.close(force: true);
  }
}
