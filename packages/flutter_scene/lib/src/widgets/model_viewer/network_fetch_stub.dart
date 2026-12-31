import 'dart:typed_data';

/// Downloads [url], reporting bytes received against the expected total
/// (null when the server does not say) through [onProgress].
Future<Uint8List> fetchModelBytes(
  String url,
  Map<String, String>? headers,
  void Function(int received, int? total) onProgress,
) => throw UnsupportedError('This platform cannot download a model.');
