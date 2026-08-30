// Covers the material property binder: `material.<key>` tracks drive the live
// materials of a node's mesh, which are resources rather than components and
// so need their own resolver.

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'package:flutter_scene/scene.dart';
import 'package:scene/scene.dart' show AnimationTrackProperties;
// ignore: implementation_imports
import 'package:scene3d/src/animation.dart' as engine;
// ignore: implementation_imports
import 'package:scene3d/src/fscene/realize/material_animation.dart';

void main() {
  test('the animatable key set matches what the binder resolves', () {
    for (final key in {...continuousMaterialKeys, ...discreteMaterialKeys}) {
      expect(isAnimatableMaterialKey(key), isTrue, reason: key);
    }
    expect(isAnimatableMaterialKey('baseColorTexture'), isFalse);
    expect(isAnimatableMaterialKey('nonsense'), isFalse);
  });

  test('a material path is required', () {
    final binder = materialPropertyBinder();
    final node = Node();
    expect(
      binder(
        node,
        'components.pointLight.intensity',
        engine.TrackValueKind.scalar,
      ),
      isNull,
    );
    expect(
      binder(node, 'transform.translation', engine.TrackValueKind.vec3),
      isNull,
    );
  });

  test('a node with no mesh binds nothing', () {
    final binder = materialPropertyBinder();
    expect(
      binder(Node(), 'material.roughness', engine.TrackValueKind.scalar),
      isNull,
    );
  });

  test('unknown and mistyped keys bind nothing', () {
    final binder = materialPropertyBinder();
    final node = Node();
    expect(
      binder(node, 'material.notAThing', engine.TrackValueKind.scalar),
      isNull,
    );
    // doubleSided is discrete only; a scalar track must not claim it.
    expect(
      binder(node, 'material.doubleSided', engine.TrackValueKind.scalar),
      isNull,
    );
  });

  test('reading a material value on a mesh-less node returns null', () {
    expect(readMaterialValue(Node(), 'roughness'), isNull);
    expect(readMaterialValue(Node(), 'baseColor'), isNull);
  });

  test('the material property prefix matches the document vocabulary', () {
    expect(
      AnimationTrackProperties.material('roughness'),
      'material.roughness',
    );
    expect(
      AnimationTrackProperties.material('baseColor'),
      startsWith(materialPropertyPrefix),
    );
  });

  test('colour keys are continuous and flags are discrete', () {
    expect(continuousMaterialKeys, contains('baseColor'));
    expect(continuousMaterialKeys, contains('emissive'));
    expect(discreteMaterialKeys, contains('doubleSided'));
    expect(discreteMaterialKeys, contains('alphaMode'));
    expect(
      continuousMaterialKeys.intersection(discreteMaterialKeys),
      isEmpty,
      reason: 'a key blends one way or the other, never both',
    );
  });

  test('a physically based material exposes its factors to the writer', () {
    final material = PhysicallyBasedMaterial()
      ..roughnessFactor = 0.25
      ..metallicFactor = 0.75
      ..baseColorFactor = Vector4(0.1, 0.2, 0.3, 1);
    // The binder reads rest values off the live material, so the accessors it
    // depends on must be the ones the material actually exposes.
    expect(material.roughnessFactor, 0.25);
    expect(material.metallicFactor, 0.75);
    expect(material.baseColorFactor.x, closeTo(0.1, 1e-6));
    expect(material.doubleSided, isFalse);
  });
}
