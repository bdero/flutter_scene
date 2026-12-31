/// Conversion of FBX and USD sources to glTF with a headless Blender.
///
/// Neither format has a reader in the engine. A source is converted once to
/// a `.glb` that is kept beside it and committed, stamped with the hash of
/// the source it came from, so a build knows whether the pair still agree.
/// Build-time only, since it runs a process.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import 'src/gltf/glb.dart';

/// The source extensions that are converted and not read directly.
const List<String> convertibleSourceExtensions = [
  '.fbx',
  '.usd',
  '.usda',
  '.usdc',
  '.usdz',
];

/// The oldest Blender whose importers and glTF writer this conversion is
/// written against.
const int minimumBlenderMajor = 5;

/// The environment variable that names the Blender executable to use.
const String blenderEnvironmentVariable = 'FLUTTER_SCENE_BLENDER';

/// The `asset.extras` key a converted `.glb` carries its stamp under.
const String convertedSourceStampKey = 'flutter_scene_source';

/// Whether [path] names a source that needs conversion.
bool isConvertibleSource(String path) {
  final lower = path.toLowerCase();
  return convertibleSourceExtensions.any(lower.endsWith);
}

/// [path] with its convertible extension replaced by `.glb`.
String convertedGlbPath(String path) {
  final lower = path.toLowerCase();
  final extension = convertibleSourceExtensions.firstWhere(lower.endsWith);
  return '${path.substring(0, path.length - extension.length)}.glb';
}

/// Thrown when a source cannot be converted. [message] says what to do.
class SourceConversionException implements Exception {
  /// Creates an exception carrying [message].
  const SourceConversionException(this.message);

  /// What failed and how to fix it.
  final String message;

  @override
  String toString() => message;
}

/// The stamp of a converted `.glb`, naming the source it was made from.
class ConvertedSourceStamp {
  /// Creates a stamp.
  const ConvertedSourceStamp({
    required this.name,
    required this.sha256,
    this.converter,
  });

  /// The source's file name.
  final String name;

  /// The SHA-256 of the source's bytes, in hex.
  final String sha256;

  /// The tool and version that converted it, when recorded.
  final String? converter;
}

/// The SHA-256 of [bytes] in hex, the hash a stamp records.
String sourceSha256(List<int> bytes) => sha256.convert(bytes).toString();

/// [glb] with a stamp for [stamp]'s source written into its `asset.extras`.
Uint8List stampConvertedGlb(Uint8List glb, ConvertedSourceStamp stamp) {
  final contents = parseGlb(glb);
  final json = Map<String, Object?>.of(contents.json);
  final asset = Map<String, Object?>.of(
    (json['asset'] as Map?)?.cast<String, Object?>() ?? {'version': '2.0'},
  );
  final extras = Map<String, Object?>.of(
    (asset['extras'] as Map?)?.cast<String, Object?>() ?? const {},
  );
  extras[convertedSourceStampKey] = {
    'name': stamp.name,
    'sha256': stamp.sha256,
    if (stamp.converter != null) 'converter': stamp.converter,
  };
  asset['extras'] = extras;
  json['asset'] = asset;
  return writeGlb(utf8.encode(jsonEncode(json)), contents.binaryChunk);
}

/// The stamp [glb] carries, or null when it has none or is not a GLB file.
ConvertedSourceStamp? readConvertedGlbStamp(Uint8List glb) {
  final Map<String, Object?> json;
  try {
    json = parseGlb(glb).json;
  } on FormatException {
    return null;
  }
  final asset = json['asset'];
  final extras = asset is Map ? asset['extras'] : null;
  final stamp = extras is Map ? extras[convertedSourceStampKey] : null;
  if (stamp is! Map) return null;
  final name = stamp['name'];
  final hash = stamp['sha256'];
  if (name is! String || hash is! String) return null;
  final converter = stamp['converter'];
  return ConvertedSourceStamp(
    name: name,
    sha256: hash,
    converter: converter is String ? converter : null,
  );
}

/// How a source and the `.glb` beside it stand.
enum ConvertedGlbState {
  /// The `.glb` was converted from the source as it is now.
  current,

  /// The `.glb` was converted from an earlier version of the source, or
  /// carries no stamp.
  stale,

  /// There is no `.glb` beside the source.
  missing,
}

/// Compares [source] with the converted [glb] beside it.
ConvertedGlbState convertedGlbState(File source, File glb) {
  if (!glb.existsSync()) return ConvertedGlbState.missing;
  final stamp = readConvertedGlbStamp(glb.readAsBytesSync());
  if (stamp == null) return ConvertedGlbState.stale;
  return stamp.sha256 == sourceSha256(source.readAsBytesSync())
      ? ConvertedGlbState.current
      : ConvertedGlbState.stale;
}

/// A Blender executable and the version it reports.
class BlenderInstall {
  /// Creates a record of an install.
  const BlenderInstall(this.executable, this.major, this.minor, this.version);

  /// The path of the executable.
  final String executable;

  /// The major version.
  final int major;

  /// The minor version.
  final int minor;

  /// The version as reported, `5.2.1` say.
  final String version;
}

/// Replaces the search [findBlender] does, so a test decides whether a
/// machine has Blender.
@visibleForTesting
BlenderInstall? Function()? debugFindBlender;

/// Finds a Blender of at least [minimumBlenderMajor], or returns null.
///
/// Looks at [explicit] when given, then the [blenderEnvironmentVariable]
/// variable, then `blender` on the path, then where each platform installs
/// it. An install that is too old is passed over, and [onSkip] hears why.
BlenderInstall? findBlender({
  String? explicit,
  Map<String, String>? environment,
  void Function(String message)? onSkip,
}) {
  final override = debugFindBlender;
  if (override != null) return override();
  final env = environment ?? Platform.environment;
  final candidates = <String>[
    ?explicit,
    if (explicit == null) ...[
      ?env[blenderEnvironmentVariable],
      'blender',
      if (Platform.isMacOS) ...[
        '/Applications/Blender.app/Contents/MacOS/Blender',
        '${env['HOME']}/Applications/Blender.app/Contents/MacOS/Blender',
      ],
      if (Platform.isWindows) ..._windowsBlenders(env),
      if (Platform.isLinux) ...[
        '/usr/bin/blender',
        '/usr/local/bin/blender',
        '/snap/bin/blender',
        '/var/lib/flatpak/exports/bin/org.blender.Blender',
      ],
    ],
  ];
  for (final candidate in candidates) {
    final install = _probeBlender(candidate);
    if (install == null) continue;
    if (install.major < minimumBlenderMajor) {
      onSkip?.call(
        'Blender ${install.version} at ${install.executable} is older than '
        '$minimumBlenderMajor.0.',
      );
      continue;
    }
    return install;
  }
  return null;
}

List<String> _windowsBlenders(Map<String, String> env) {
  final out = <String>[];
  for (final root in [env['ProgramFiles'], env['ProgramW6432']]) {
    if (root == null) continue;
    final foundation = Directory('$root\\Blender Foundation');
    if (!foundation.existsSync()) continue;
    final versions =
        foundation.listSync().whereType<Directory>().map((d) => d.path).toList()
          ..sort();
    // Newest first.
    for (final directory in versions.reversed) {
      out.add('$directory\\blender.exe');
    }
  }
  return out;
}

BlenderInstall? _probeBlender(String executable) {
  final ProcessResult result;
  try {
    result = Process.runSync(executable, ['--version']);
  } on ProcessException {
    return null;
  }
  if (result.exitCode != 0) return null;
  final match = RegExp(
    r'Blender (\d+)\.(\d+)(?:\.(\d+))?',
  ).firstMatch('${result.stdout}');
  if (match == null) return null;
  return BlenderInstall(
    executable,
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    [match.group(1), match.group(2), ?match.group(3)].join('.'),
  );
}

/// The two ways out when [source] has no current `.glb`, for an error text.
String conversionFixes(String source) =>
    'Either run `dart run flutter_scene:convert $source` on a machine with '
    'Blender $minimumBlenderMajor.0 or newer and commit the .glb it writes '
    'beside the source, or install Blender $minimumBlenderMajor.0 or newer '
    'here (or point $blenderEnvironmentVariable at its executable) so the '
    'build converts it.';

// Imports one FBX or USD file into an empty scene and writes it as GLB.
const String _conversionScript = r'''
import sys

import bpy

source, output = sys.argv[sys.argv.index("--") + 1:][:2]
bpy.ops.wm.read_factory_settings(use_empty=True)
try:
    import addon_utils
    addon_utils.enable("io_scene_gltf2")
except Exception:
    pass

extension = source.lower().rsplit(".", 1)[-1]
if extension == "fbx":
    if hasattr(bpy.ops.wm, "fbx_import"):
        bpy.ops.wm.fbx_import(filepath=source)
    else:
        bpy.ops.import_scene.fbx(filepath=source)
else:
    bpy.ops.wm.usd_import(filepath=source)

bpy.ops.export_scene.gltf(
    filepath=output,
    export_format="GLB",
    export_yup=True,
    export_apply=False,
    export_animations=True,
    export_skins=True,
    export_morph=True,
    export_cameras=False,
    export_lights=True,
)
''';

/// Converts [source] to a stamped `.glb` at [output] with [blender], or with
/// the one [findBlender] returns.
///
/// Throws a [SourceConversionException] when no usable Blender is found or
/// the conversion fails, naming the file and what to do.
ConvertedSourceStamp convertSourceToGlb(
  File source,
  File output, {
  BlenderInstall? blender,
  void Function(String message)? log,
}) {
  final skipped = <String>[];
  final install = blender ?? findBlender(onSkip: skipped.add);
  if (install == null) {
    throw SourceConversionException(
      'flutter_scene: ${source.path} needs converting to glTF, and no '
      'Blender $minimumBlenderMajor.0 or newer was found. '
      '${skipped.join(' ')}${skipped.isEmpty ? '' : ' '}'
      '${conversionFixes(source.path)}',
    );
  }
  final work = Directory.systemTemp.createTempSync('flutter_scene_convert');
  try {
    final script = File('${work.path}/convert.py')
      ..writeAsStringSync(_conversionScript);
    final converted = File('${work.path}/converted.glb');
    log?.call(
      'flutter_scene: converting ${source.path} with Blender '
      '${install.version}',
    );
    final result = Process.runSync(install.executable, [
      '--background',
      '--factory-startup',
      '--python-exit-code',
      '1',
      '--python',
      script.path,
      '--',
      source.absolute.path,
      converted.path,
    ]);
    if (result.exitCode != 0 || !converted.existsSync()) {
      final output = '${result.stdout}\n${result.stderr}'.trim().split('\n');
      final tail = output.skip(output.length > 15 ? output.length - 15 : 0);
      throw SourceConversionException(
        'flutter_scene: Blender ${install.version} could not convert '
        '${source.path} (exit code ${result.exitCode}).\n${tail.join('\n')}',
      );
    }
    final stamp = ConvertedSourceStamp(
      name: source.uri.pathSegments.last,
      sha256: sourceSha256(source.readAsBytesSync()),
      converter: 'Blender ${install.version}',
    );
    output.parent.createSync(recursive: true);
    output.writeAsBytesSync(
      stampConvertedGlb(converted.readAsBytesSync(), stamp),
    );
    return stamp;
  } finally {
    work.deleteSync(recursive: true);
  }
}
