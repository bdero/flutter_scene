/// Maintainer command. Normal builds only read the published Metal assets.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:scene3d/build_hooks.dart';
import 'package:scene3d/src/generated_assets/generated_file_names.dart';
import 'package:scene3d/src/generated_assets/generated_tree.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';

Future<void> main() async {
  final library = (await Isolate.resolvePackageUri(
    Uri.parse('package:scene_metal/scene_metal.dart'),
  ))!;
  final destination = Directory.fromUri(library.resolve('../assets/macos/'));
  final temp = await Directory.systemTemp.createTemp('scene_metal_');
  try {
    final root = temp.uri;
    final builder = BuildInputBuilder()
      ..setupShared(
        packageRoot: root,
        packageName: 'scene_metal',
        outputDirectoryShared: root.resolve('shared/'),
        outputFile: root.resolve('output.json'),
      )
      ..setupBuildInput()
      ..config.setupBuild(linkingEnabled: false);
    CodeAssetExtension(
      targetArchitecture: Architecture.arm64,
      targetOS: OS.macOS,
      macOS: MacOSCodeConfig(deploymentVersion: AppleVersion(13)),
      linkModePreference: LinkModePreference.dynamic,
    ).setupBuildInput(builder);
    generatedTreeShipsThroughPubspec = false;
    await buildEngineAssets(
      buildInput: builder.build(),
      buildOutput: BuildOutputBuilder(),
    );
    _publish(root.resolve('$generatedAssetsDirectory/'), destination);
  } finally {
    await temp.delete(recursive: true);
  }
}

void _publish(Uri tree, Directory destination) {
  final manifest = GeneratedAssetManifest.decode(
    File.fromUri(tree.resolve(generatedManifestFileName)).readAsStringSync(),
  )!;
  final published = GeneratedAssetManifest(package: 'scene_metal');
  destination.createSync(recursive: true);
  for (final entry in manifest.entries) {
    if (entry.target != 'metalDesktop') {
      throw StateError('Unexpected shader target ${entry.target}');
    }
    // The local compiler mtime is part of the build cache key. Discard it
    // from published names, including the references in the material index.
    final name = generatedNameWithoutTag(entry.file)!;
    final source = File.fromUri(tree.resolve(entry.file));
    var bytes = source.readAsBytesSync();
    if (name.endsWith('.index.json')) {
      final index = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      for (final field in ['shaderBundleFileName', 'sidecarFileName']) {
        index[field] = generatedNameWithoutTag(index[field] as String)!;
      }
      bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(index));
    }
    final bundle = name.endsWith('.shaderbundle');
    final file = destination.uri.resolve(bundle ? '$name.gz' : name);
    writeGeneratedBytes(file, bundle ? gzip.encode(bytes) : bytes);
    published.entries.add(
      GeneratedAssetEntry(
        family: entry.family,
        id: entry.id,
        owner: entry.owner,
        target: entry.target,
        file: name,
        stamp: fnv1aHex(bytes),
      ),
    );
  }
  writeGeneratedString(
    destination.uri.resolve(generatedManifestFileName),
    published.encode(),
  );
  print('Wrote ${published.entries.length} assets to ${destination.path}');
}
