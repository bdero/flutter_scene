import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'package:example_app/ice_cove/coat_light.dart';
import 'package:example_app/ice_cove/penguin.dart';

const studioAsset = 'assets/fur_strands/studio.exr';
const resolution = 900;
const framing = .86;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final directory = Directory.systemTemp.createTempSync('penguin-cheek-');
  final output = directory.path;
  debugPrint('Penguin cheek output: $output');
  await Scene.initializeStaticResources();
  final skin = await loadFmatMaterial('assets/ice_cove/chick_skin.fmat');
  final undercoat = await loadFmatMaterial('assets/ice_cove/undercoat.fmat');
  final strands = await loadFmatMaterial('assets/fur_strands.fmat');
  configureCoatLight(skin: skin, undercoat: undercoat, strands: strands);

  final target = Vector3(.35, 1.24, .45);
  final viewAxis = Vector3(.78, .12, .64).normalized();
  final eye = target + viewAxis * 4;
  final camera = OrthographicCamera(
    position: eye,
    target: target,
    projection: OrthographicProjection(
      size: const OrthographicSize.height(framing),
    ),
  );
  strands.strandMinimumPixelWidth = 0;
  strands.parameters
    ..setFloat('use_vertex_pigment', 1)
    ..setFloat('coat_lighting', 1)
    ..setVec3('view_axis', viewAxis);
  final penguin = Penguin(
    skin,
    undercoat,
    strands,
    detail: .56,
    tint: Vector3.all(1),
  );
  final coat = penguin.bodyCoat.children.cast<Node>().toList();
  final skinMesh = coat[0].mesh!.primitives.single.geometry.extractMeshData();
  final undercoatMesh = coat[1].mesh!.primitives.single.geometry
      .extractMeshData();
  final groom = coat[2].mesh!.primitives.single.geometry.extractMeshData();

  final curvePoints = <double>[];
  final radii = <double>[];
  final pigments = <double>[];
  for (var base = 0; base < groom.vertexCount; base += 9) {
    for (final offset in const [0, 2, 4, 6, 8]) {
      final i = base + offset;
      curvePoints.addAll(groom.positions.getRange(i * 3, i * 3 + 3));
      radii.add(groom.texCoords1![i * 2]);
    }
    pigments.addAll(groom.colors!.getRange(base * 4, base * 4 + 4));
  }
  Map<String, Object> substrate(MeshData mesh) => {
    'points': mesh.positions,
    'normals': mesh.normals!,
    'colors': mesh.colors!,
    'indices': mesh.indices!,
  };
  final manifest = {
    'eye': eye.storage,
    'target': target.storage,
    'framing': framing,
    'resolution': resolution,
    'studio': studioAsset,
    'skin': substrate(skinMesh),
    'undercoat': substrate(undercoatMesh),
    'curves': {'points': curvePoints, 'radii': radii, 'pigments': pigments},
  };
  File('$output/fixture.json').writeAsStringSync(jsonEncode(manifest));

  final scene = Scene()
    ..toneMapping = ToneMappingMode.linear
    ..environment = await EnvironmentMap.fromEquirectImageAsset(
      assetPath: studioAsset,
    );
  for (final part in coat) {
    scene.add(Node(mesh: part.mesh));
  }
  await _capture(scene, camera, directory, 'flutter-scene.png');
  strands.parameters.setFloat('fiber_shading', 1);
  await _capture(scene, camera, directory, 'flutter-fiber.png');
  strands.parameters.setFloat('fiber_shading', 0);

  for (final material in [skin, undercoat]) {
    material.parameters
      ..setVec3('coat_key_axis', Vector3(.65, .86, .95))
      ..setVec3('coat_rim_axis', Vector3(-.74, .53, -.65));
  }
  await _capture(scene, camera, directory, 'flutter-old-directions.png');
  scene.dispose();
  debugPrint(
    'Wrote cheek comparison and ${pigments.length ~/ 4} curves to $output',
  );
  exit(0);
}

Future<void> _capture(
  Scene scene,
  OrthographicCamera camera,
  Directory directory,
  String name,
) async {
  final recorder = ui.PictureRecorder();
  scene.render(
    camera,
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, resolution + 0.0, resolution + 0.0),
    pixelRatio: 1,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(resolution, resolution);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  await File(
    '${directory.path}/$name',
  ).writeAsBytes(bytes!.buffer.asUint8List());
  image.dispose();
  picture.dispose();
}
