import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:scene_world_3d/src/components/text_component.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart' as vm;

// Text in a lit 3D set: the same paragraph under an unlit material and a
// metallic physically based one, standing on a floor before a wall under a
// shadow-casting sun, plus a label lying on the floor and one turned away
// from the camera.
// Writes scene_text.png and a close-up, scene_text_close.png, to [dir].

const _size = Size(960, 540);

Future<void> captureSceneText(String dir) async {
  final cache =
      '${Platform.environment['HOME']}/projects/flutter/flutter/bin/cache/artifacts/material_fonts';
  final fonts = FontCollection()
    ..add(File('$cache/Roboto-Regular.ttf').readAsBytesSync(), family: 'Roboto')
    ..add(File('$cache/Roboto-Bold.ttf').readAsBytesSync(), family: 'Roboto');

  TextLayout paragraph() => TextLayout(fonts, maxWidth: 360, [
    const StyledText(
      'Glyphs in the scene ',
      TextRunStyle(family: 'Roboto', size: 40, weight: 700, color: 0xffffffff),
    ),
    const StyledText(
      'take the material, its lighting and shadows, at any distance.',
      TextRunStyle(family: 'Roboto', size: 28, color: 0xffffd27a),
    ),
  ]);

  final floor = PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(0.32, 0.34, 0.38, 1)
    ..roughnessFactor = 0.8;
  final gold = PhysicallyBasedMaterial()
    ..baseColorFactor = vm.Vector4(1, 0.78, 0.34, 1)
    ..metallicFactor = 1
    ..roughnessFactor = 0.28;
  final unlit = UnlitMaterial();

  final scene = Scene()
    ..add(
      Node(
        mesh: Mesh(PlaneGeometry(width: 12, depth: 8), floor),
        localTransform: vm.Matrix4.translationValues(0, 0, 0),
      ),
    )
    // A wall behind the text, facing the camera, to catch its shadows.
    ..add(
      Node(
        mesh: Mesh(PlaneGeometry(width: 12, depth: 5), floor),
        localTransform: vm.Matrix4.translationValues(0, 2.5, -0.7)
          ..rotateX(math.pi / 2),
      ),
    )
    ..directionalLight = DirectionalLight(
      direction: vm.Vector3(0.5, -0.7, -1),
      intensity: 4,
      castsShadow: true,
      shadowSoftness: 0.015,
    );

  Node text(TextComponent component, vm.Matrix4 transform) {
    final node = Node(localTransform: transform)..addComponent(component);
    scene.add(node);
    return node;
  }

  // Standing paragraphs, their bottoms on the floor.
  text(
    TextComponent(paragraph(), material: unlit, anchorY: 1),
    vm.Matrix4.translationValues(-2, 0.02, 0),
  );
  text(
    TextComponent(paragraph(), material: gold, anchorY: 1),
    vm.Matrix4.translationValues(2, 0.02, 0),
  );
  // A label on the floor, facing up, and a line tilted away from the eye.
  text(
    TextComponent(
      TextLayout(fonts, [
        const StyledText(
          'ON THE FLOOR',
          TextRunStyle(
            family: 'Roboto',
            size: 64,
            weight: 700,
            color: 0xff7ad0ff,
          ),
        ),
      ]),
      material: gold,
    ),
    // Facing up, its top away from the camera.
    vm.Matrix4.translationValues(0, 0.005, 1.6)..rotateX(-math.pi / 2),
  );
  text(
    TextComponent(
      TextLayout(fonts, [
        const StyledText(
          'small, turned and in perspective',
          TextRunStyle(family: 'Roboto', size: 20, color: 0xffffffff),
        ),
      ]),
      material: unlit,
    ),
    vm.Matrix4.translationValues(0, 3.1, 0.6)..rotateY(-0.6),
  );

  // Looking along -z, at the faces of the text.
  final camera = PerspectiveCamera(
    position: vm.Vector3(0, 2.2, 6.5),
    target: vm.Vector3(0, 0.9, 0),
  );
  await Scene.preload(canvas: true);
  for (var k = 0; k < 6; k++) {
    scene.update(1 / 60);
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      Canvas(recorder),
      viewport: Offset.zero & _size,
      pixelRatio: 1,
    );
    recorder.endRecording().dispose();
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  Future<void> write(String name, Camera view) async {
    scene.update(1 / 60);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawColor(const Color(0xff11131a), BlendMode.src);
    scene.render(view, canvas, viewport: Offset.zero & _size, pixelRatio: 1);
    final image = await recorder.endRecording().toImage(
      _size.width.toInt(),
      _size.height.toInt(),
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    File('$dir/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
    debugPrint('TEXT_LAB capture $dir/$name.png');
  }

  await write('scene_text', camera);
  // Close to the metallic paragraph's first line, for its edges.
  await write(
    'scene_text_close',
    PerspectiveCamera(
      position: vm.Vector3(1.4, 1.35, 1.3),
      target: vm.Vector3(1.2, 1.25, 0),
    ),
  );
}
