// Regression test: cloning a node must give each clone its own
// MeshPrimitive slots, so
// reassigning one instance's material does not leak onto sibling clones
// or the template. The geometry stays shared (it is the heavy GPU
// resource). Uses stub geometry / material so no GPU context is required
// (same pattern as mesh_removal_test).

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

class _StubGeometry extends Geometry {
  _StubGeometry() {
    setLocalBounds(
      Aabb3.minMax(Vector3.all(-1), Vector3.all(1)),
      Sphere.centerRadius(Vector3.zero(), 1.732),
    );
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) => throw UnsupportedError('Stub geometry is not renderable');
}

class _StubMaterial extends Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) => throw UnsupportedError('Stub material is not renderable');
}

// Draws a mesh, and says nothing about cloning.
class _CustomMeshComponent extends MeshComponent {
  _CustomMeshComponent(super.mesh);
}

void main() {
  test('clones get independent materials but share geometry', () {
    final geometry = _StubGeometry();
    final original = _StubMaterial();
    final template = Node(mesh: Mesh(geometry, original));

    final a = template.clone();
    final b = template.clone();

    // Reassign one clone's material.
    final replacement = _StubMaterial();
    a.mesh!.primitives.single.material = replacement;

    // The other clone and the template keep the original material.
    expect(a.mesh!.primitives.single.material, same(replacement));
    expect(b.mesh!.primitives.single.material, same(original));
    expect(template.mesh!.primitives.single.material, same(original));

    // Geometry (the GPU-heavy resource) stays shared across clones.
    expect(a.mesh!.primitives.single.geometry, same(geometry));
    expect(b.mesh!.primitives.single.geometry, same(geometry));

    // Each clone has its own Mesh and primitive objects.
    expect(a.mesh, isNot(same(b.mesh)));
    expect(a.mesh, isNot(same(template.mesh)));
    expect(a.mesh!.primitives.single, isNot(same(b.mesh!.primitives.single)));
  });

  test('a clone keeps the settings of every node', () {
    Node authored() => Node()
      ..visible = false
      ..layers = 4
      ..lightChannelMask = 2
      ..renderOrder = 7
      ..shadowStatic = true
      ..raycastable = false
      ..frustumCulled = false;

    final copy = (authored()..add(authored())).clone();
    for (final node in [copy, copy.children.single]) {
      expect(node.visible, isFalse);
      expect(node.layers, 4);
      expect(node.lightChannelMask, 2);
      expect(node.renderOrder, 7);
      expect(node.shadowStatic, isTrue);
      expect(node.raycastable, isFalse);
      expect(node.frustumCulled, isFalse);
    }
  });

  test('changing a clone leaves the original', () {
    final original = Node(mesh: Mesh(_StubGeometry(), _StubMaterial()))
      ..visible = false;
    original.mesh!.primitives.single.visible = false;

    final copy = original.clone()..visible = true;
    copy.mesh!.primitives.single.visible = true;
    expect(original.visible, isFalse);
    expect(original.mesh!.primitives.single.visible, isFalse);
  });

  test('a clone keeps which parts of a mesh draw and cast', () {
    final mesh = Mesh.primitives(
      primitives: [
        for (var i = 0; i < 3; i++)
          MeshPrimitive(_StubGeometry(), _StubMaterial()),
      ],
    );
    mesh.primitives[1].visible = false;
    mesh.primitives[2].castsShadow = false;

    final copy = Node(mesh: mesh).clone().mesh!;
    expect([for (final p in copy.primitives) p.visible], [true, false, true]);
    expect(
      [for (final p in copy.primitives) p.castsShadow],
      [true, true, false],
    );
  });

  test('a clone is not highlighted or debugged', () {
    final original = Node()
      ..highlightColor = Vector4(1, 0, 0, 1)
      ..debugView = DebugView.none;
    addTearDown(() => original.debugView = null);

    final copy = original.clone();
    expect(copy.highlightColor, isNull);
    expect(copy.debugView, isNull);
  });

  test('a clone keeps its levels of detail', () {
    final levels = [
      for (final size in [0.4, 0.1, 0.0])
        LodLevel(
          geometry: _StubGeometry(),
          material: _StubMaterial(),
          screenSize: size,
        ),
    ];
    final lod = LodComponent(
      levels,
      lodBias: 2,
      hysteresis: 0.3,
      blendRange: 0.05,
      shadowFollowsLod: true,
    );
    final clone = (Node()..addComponent(lod)).clone();

    final copy = clone.getComponents<MeshComponent>().single as LodComponent;
    expect(copy.levels, levels);
    expect(copy.lodBias, 2);
    expect(copy.hysteresis, 0.3);
    expect(copy.blendRange, 0.05);
    expect(copy.shadowFollowsLod, isTrue);

    // Tuning or reskinning the clone leaves the original alone.
    copy.lodBias = 1;
    clone.mesh!.primitives.single.material = _StubMaterial();
    expect(lod.lodBias, 2);
    expect(lod.mesh.primitives.single.material, same(levels.first.material));
  });

  test('a clone keeps every mesh of a node', () {
    final meshes = [
      for (var i = 0; i < 2; i++) Mesh(_StubGeometry(), _StubMaterial()),
    ];
    final node = Node();
    for (final mesh in meshes) {
      node.addComponent(MeshComponent(mesh));
    }

    final copies = node.clone().getComponents<MeshComponent>().toList();
    expect(
      [for (final copy in copies) copy.mesh.primitives.single.geometry],
      [for (final mesh in meshes) mesh.primitives.single.geometry],
    );
    expect(copies.first.mesh, isNot(same(meshes.first)));
  });

  test('a mesh component that does not clone leaves its mesh', () {
    final geometry = _StubGeometry();
    final node = Node()
      ..addComponent(_CustomMeshComponent(Mesh(geometry, _StubMaterial())));

    final copy = node.clone().getComponents<MeshComponent>().single;
    expect(copy, isNot(isA<_CustomMeshComponent>()));
    expect(copy.mesh.primitives.single.geometry, same(geometry));
  });
}
