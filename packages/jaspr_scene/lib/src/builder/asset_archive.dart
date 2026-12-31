import 'dart:convert';
import 'dart:typed_data';

// The archive is a 4-byte big-endian header length, a JSON array of
// [path, length] pairs, then each file's bytes in that order.

/// Packs [files], keyed by path, into one archive.
Uint8List packAssetArchive(Map<String, List<int>> files) {
  final header = utf8.encode(
    jsonEncode([
      for (final file in files.entries) [file.key, file.value.length],
    ]),
  );
  final builder = BytesBuilder(copy: false)
    ..add((ByteData(4)..setUint32(0, header.length)).buffer.asUint8List())
    ..add(header);
  files.values.forEach(builder.add);
  return builder.takeBytes();
}

/// The files of an archive [packAssetArchive] made, keyed by path.
Map<String, Uint8List> unpackAssetArchive(List<int> archive) {
  final bytes = archive is Uint8List ? archive : Uint8List.fromList(archive);
  final headerLength = ByteData.sublistView(bytes, 0, 4).getUint32(0);
  final header =
      jsonDecode(utf8.decode(Uint8List.sublistView(bytes, 4, 4 + headerLength)))
          as List<Object?>;
  final files = <String, Uint8List>{};
  var offset = 4 + headerLength;
  for (final entry in header) {
    final [path as String, length as int] = entry as List<Object?>;
    files[path] = Uint8List.sublistView(bytes, offset, offset + length);
    offset += length;
  }
  return files;
}
