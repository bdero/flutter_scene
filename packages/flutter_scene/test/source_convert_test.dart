// FBX and USD sources build through a stamped .glb conversion. These cover the
// stamp, the command, and what the build hook does with a current, stale and
// missing conversion, with and without Blender.

@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks/hooks.dart';
import 'package:scene/scene.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_3d/src/generated_assets/generated_file_names.dart';
import 'package:scene_3d/src/importer/build_hooks.dart';
import 'package:scene_3d/src/importer/convert_command.dart';
import 'package:scene_3d/src/importer/in_memory_import.dart';
import 'package:scene_3d/src/importer/source_convert.dart';

final Uri _corpus = Directory.current.uri.resolve('../../examples/assets_src/');

Uint8List _corpusBytes(String name) =>
    File.fromUri(_corpus.resolve(name)).readAsBytesSync();

BuildInput _input(Uri packageRoot) {
  final builder = BuildInputBuilder()
    ..setupShared(
      packageRoot: packageRoot,
      packageName: 'app',
      outputDirectoryShared: packageRoot.resolve('.dart_tool/hook/'),
      outputFile: packageRoot.resolve('.dart_tool/hook/output.json'),
    )
    ..setupBuildInput();
  builder.config.setupBuild(linkingEnabled: false);
  return builder.build();
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fs_convert');
    File.fromUri(temp.uri.resolve('pubspec.yaml')).writeAsStringSync(
      'name: app\nflutter:\n  assets:\n    - $generatedAssetsEntry\n',
    );
    Directory.fromUri(temp.uri.resolve('assets/')).createSync();
    // No test finds a Blender unless it says so.
    debugFindBlender = () => null;
  });
  tearDown(() {
    debugFindBlender = null;
    temp.deleteSync(recursive: true);
  });

  File asset(String name) => File.fromUri(temp.uri.resolve('assets/$name'));

  // A source stands in for a real FBX, since nothing here parses it.
  File addSource(String name, {String content = 'not really an fbx'}) =>
      asset(name)..writeAsStringSync(content);

  // A real glTF file stamped as the conversion of [source].
  void addConversion(File source, String name) {
    asset(name).writeAsBytesSync(
      stampConvertedGlb(
        _corpusBytes('two_triangles.glb'),
        ConvertedSourceStamp(
          name: source.uri.pathSegments.last,
          sha256: sourceSha256(source.readAsBytesSync()),
          converter: 'test',
        ),
      ),
    );
  }

  BuildOutput run() {
    final output = BuildOutputBuilder();
    buildScenes(buildInput: _input(temp.uri), buildOutput: output);
    return output.build();
  }

  File built(String id) => File.fromUri(
    temp.uri.resolve(
      '$generatedAssetsEntry'
      '${generatedFileName(GeneratedAssetFamily.scene, id, '.fsceneb')}',
    ),
  );

  group('the stamp', () {
    test('rides asset.extras and leaves the scene alone', () {
      final glb = _corpusBytes('two_triangles.glb');
      expect(readConvertedGlbStamp(glb), isNull);
      final stamped = stampConvertedGlb(
        glb,
        const ConvertedSourceStamp(name: 'a.fbx', sha256: 'abc'),
      );
      final stamp = readConvertedGlbStamp(stamped)!;
      expect(stamp.name, 'a.fbx');
      expect(stamp.sha256, 'abc');
      expect(stamp.converter, isNull);
      final before = importGlbToSceneDocument(glb);
      final after = importGlbToSceneDocument(stamped);
      expect(after.nodes.length, before.nodes.length);
      expect(after.payloads.length, before.payloads.length);
    });

    test('tells a current conversion from a stale or missing one', () {
      final source = addSource('model.fbx');
      final glb = asset('model.glb');
      expect(convertedGlbState(source, glb), ConvertedGlbState.missing);
      addConversion(source, 'model.glb');
      expect(convertedGlbState(source, glb), ConvertedGlbState.current);
      source.writeAsStringSync('edited');
      expect(convertedGlbState(source, glb), ConvertedGlbState.stale);
      // A hand-made .glb of the same name carries no stamp.
      glb.writeAsBytesSync(_corpusBytes('two_triangles.glb'));
      expect(convertedGlbState(source, glb), ConvertedGlbState.stale);
      expect(readConvertedGlbStamp(Uint8List(4)), isNull);
    });

    test('paths swap any convertible extension for .glb', () {
      expect(convertedGlbPath('a/b.fbx'), 'a/b.glb');
      expect(convertedGlbPath('a/b.FBX'), 'a/b.glb');
      expect(convertedGlbPath('scene.usdz'), 'scene.glb');
      expect(isConvertibleSource('a.usda'), isTrue);
      expect(isConvertibleSource('a.glb'), isFalse);
    });
  });

  group('the build hook', () {
    test('builds from a current conversion with no Blender', () {
      final source = addSource('model.fbx');
      addConversion(source, 'model.glb');
      // The pair is one scene, listed by its source.
      expect(discoverSceneSources(temp.uri), ['assets/model.fbx']);
      final output = run();
      expect(built('assets/model').existsSync(), isTrue);
      expect(
        readFsceneb(built('assets/model').readAsBytesSync()).nodes,
        hasLength(4),
      );
      // Editing either file reruns the hook.
      expect(
        output.dependencies.map((d) => d.pathSegments.last),
        containsAll(['model.fbx', 'model.glb']),
      );
    });

    test('fails on a missing conversion, naming the file and both fixes', () {
      addSource('model.fbx');
      expect(
        run,
        throwsA(
          isA<SourceConversionException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('assets/model.fbx has no assets/model.glb'),
              contains('dart run flutter_scene:convert assets/model.fbx'),
              contains('install Blender 5.0 or newer'),
              contains('FLUTTER_SCENE_BLENDER'),
            ),
          ),
        ),
      );
      expect(built('assets/model').existsSync(), isFalse);
    });

    test('never builds from a stale conversion', () {
      final source = addSource('model.usdz');
      addConversion(source, 'model.glb');
      source.writeAsStringSync('edited after converting');
      expect(
        run,
        throwsA(
          isA<SourceConversionException>().having(
            (e) => e.message,
            'message',
            contains('assets/model.usdz has a stale assets/model.glb'),
          ),
        ),
      );
    });

    test('says when the Blender it found is too old', () {
      addSource('model.fbx');
      debugFindBlender = null;
      final old = File.fromUri(temp.uri.resolve('old_blender'))
        ..writeAsStringSync('#!/bin/sh\necho "Blender 4.2.3 LTS"\n');
      Process.runSync('chmod', ['+x', old.path]);
      final skipped = <String>[];
      expect(findBlender(explicit: old.path, onSkip: skipped.add), isNull);
      expect(skipped.single, contains('Blender 4.2.3'));
      expect(skipped.single, contains('older than 5.0'));
    }, testOn: '!windows');

    test('a plain .glb with no source beside it still builds', () {
      asset('plain.glb').writeAsBytesSync(_corpusBytes('two_triangles.glb'));
      expect(discoverSceneSources(temp.uri), ['assets/plain.glb']);
      run();
      expect(built('assets/plain').existsSync(), isTrue);
    });
  });

  group('the convert command', () {
    test('--check passes a current pair and fails a stale one', () {
      final source = addSource('model.fbx');
      addConversion(source, 'model.glb');
      final out = StringBuffer();
      final err = StringBuffer();
      expect(
        runConvertCommand(['--check', source.path], out: out, err: err),
        0,
      );
      expect('$out', contains('is current'));
      source.writeAsStringSync('edited');
      expect(
        runConvertCommand(['--check', source.path], out: out, err: err),
        1,
      );
      expect('$err', contains('is stale'));
    });

    test('leaves a current conversion alone', () {
      final source = addSource('model.fbx');
      addConversion(source, 'model.glb');
      final before = asset('model.glb').lastModifiedSync();
      final out = StringBuffer();
      expect(runConvertCommand([source.path], out: out, err: out), 0);
      expect('$out', contains('is current'));
      expect(asset('model.glb').lastModifiedSync(), before);
    });

    test('reports a missing Blender and a source it cannot convert', () {
      final source = addSource('model.fbx');
      final err = StringBuffer();
      expect(runConvertCommand([source.path], out: err, err: err), 69);
      expect('$err', contains('No Blender 5.0 or newer was found'));
      err.clear();
      expect(runConvertCommand(['model.obj'], out: err, err: err), 1);
      expect('$err', contains('is not a source this converts'));
    });
  });

  group('the committed corpus', () {
    // The pairs under examples/assets_src/formats were converted with the
    // command and are checked in, which is the workflow an app follows.
    for (final (source, triangles) in [('crate.fbx', 12), ('block.usda', 12)]) {
      test('$source has a current conversion that imports', () {
        final sourceFile = File.fromUri(_corpus.resolve('formats/$source'));
        final glb = File(convertedGlbPath(sourceFile.path));
        expect(convertedGlbState(sourceFile, glb), ConvertedGlbState.current);
        final stamp = readConvertedGlbStamp(glb.readAsBytesSync())!;
        expect(stamp.name, source);
        expect(stamp.converter, startsWith('Blender '));
        final document = importGlbToSceneDocument(glb.readAsBytesSync());
        final geometry = document.resources.values
            .whereType<GeometryResource>()
            .single;
        final indices = document.payload(geometry.indices!)!;
        expect(indices.bytes!.length ~/ 2, triangles * 3);
      });
    }
  });

  group('with Blender', () {
    debugFindBlender = null;
    final blender = findBlender();

    test('converts a USD source during the build when none is committed', () {
      debugFindBlender = null;
      asset('block.usda').writeAsBytesSync(_corpusBytes('formats/block.usda'));
      run();
      expect(built('assets/block').existsSync(), isTrue);
      // The project is left as it was.
      expect(asset('block.glb').existsSync(), isFalse);
      final document = readFsceneb(built('assets/block').readAsBytesSync());
      expect(
        document.resources.values.whereType<GeometryResource>(),
        hasLength(1),
      );
    }, skip: blender == null ? 'needs Blender 5.0 or newer' : false);

    test('the command converts an FBX source beside itself', () {
      debugFindBlender = null;
      final source = asset('crate.fbx')
        ..writeAsBytesSync(_corpusBytes('formats/crate.fbx'));
      final out = StringBuffer();
      expect(runConvertCommand([source.path], out: out, err: out), 0);
      expect(
        convertedGlbState(source, asset('crate.glb')),
        ConvertedGlbState.current,
      );
      run();
      expect(built('assets/crate').existsSync(), isTrue);
    }, skip: blender == null ? 'needs Blender 5.0 or newer' : false);
  });
}
