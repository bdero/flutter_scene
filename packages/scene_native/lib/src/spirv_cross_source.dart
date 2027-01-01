/// Fetches the pinned SPIRV-Cross sources the Direct3D shim compiles in.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';

/// The SPIRV-Cross commit the shim is built against, tagged
/// `vulkan-sdk-1.4.370.0`.
const String spirvCrossCommit = '9386697ee5848b5244ebd39009568822a9d915bb';

/// The sha256 of that commit's source archive.
const String spirvCrossSha256 =
    '092a12319ae7d8d37ed9e98664e14d86e76ca7dcbe511e9deac8f59bb8ef8614';

/// The sources that make up the SPIR-V to HLSL translator.
const List<String> spirvCrossSources = [
  'spirv_cross.cpp',
  'spirv_cfg.cpp',
  'spirv_parser.cpp',
  'spirv_cross_parsed_ir.cpp',
  'spirv_glsl.cpp',
  'spirv_hlsl.cpp',
];

/// Unpacks the pinned SPIRV-Cross sources under [cache], downloading them
/// on first use, and returns their directory.
///
// TODO(native-d3d11-shader-build): translate and compile shaders when the
// app is built, so the shim carries no translator and a build needs no
// download.
Future<Directory> fetchSpirvCross(Directory cache) async {
  final directory = Directory('${cache.path}/spirv_cross_$spirvCrossCommit');
  final stamp = File('${directory.path}/.complete');
  if (stamp.existsSync()) return directory;

  final url = Uri.parse(
    'https://github.com/KhronosGroup/SPIRV-Cross/archive/'
    '$spirvCrossCommit.tar.gz',
  );
  final client = HttpClient();
  final List<int> bytes;
  try {
    final response = await (await client.getUrl(url)).close();
    if (response.statusCode != 200) {
      throw HttpException(
        'Fetching SPIRV-Cross returned ${response.statusCode}.',
        uri: url,
      );
    }
    bytes = await response
        .fold<BytesBuilder>(
          BytesBuilder(copy: false),
          (builder, chunk) => builder..add(chunk),
        )
        .then((builder) => builder.takeBytes());
  } finally {
    client.close();
  }
  final actual = sha256.convert(bytes).toString();
  if (actual != spirvCrossSha256) {
    throw StateError(
      'The SPIRV-Cross archive has sha256 $actual, and $spirvCrossSha256 '
      'was expected.',
    );
  }

  directory.createSync(recursive: true);
  final archive = TarDecoder().decodeBytes(GZipDecoder().decodeBytes(bytes));
  for (final entry in archive) {
    if (!entry.isFile) continue;
    // Only the library's own top level sources and its license are kept.
    final parts = entry.name.split('/');
    if (parts.length != 2) continue;
    final name = parts[1];
    final wanted =
        name == 'LICENSE' ||
        name.endsWith('.hpp') ||
        name.endsWith('.h') ||
        spirvCrossSources.contains(name);
    if (!wanted) continue;
    File('${directory.path}/$name').writeAsBytesSync(entry.content);
  }
  stamp.writeAsStringSync(spirvCrossCommit);
  return directory;
}
