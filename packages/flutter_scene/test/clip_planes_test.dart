// User clip planes and section boxes on the CPU side: how they pack, which
// draws they cut or cull, and which raycast hits they remove.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' hide Material;
import 'package:flutter_scene/scene.dart' as scene show Material;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/render/clip_state.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_core/src/gpu/gpu.dart'
    as gpu
    show IndexType, RenderPass, Shader;
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

/// A square in the XZ plane at [y], two triangles wide enough to hit.
class _Slab extends Geometry {
  _Slab(double y, {double half = 1})
    : _positions = Float32List.fromList([
        -half, y, -half, half, y, -half, half, y, half, //
        -half, y, -half, half, y, half, -half, y, half,
      ]) {
    setLocalBounds(
      Aabb3.minMax(Vector3(-half, y, -half), Vector3(half, y, half)),
      null,
    );
  }

  final Float32List _positions;

  @override
  ({
    ByteData? vertices,
    Float32List? positions,
    Float32List? texCoords,
    ByteData? indices,
    gpu.IndexType indexType,
    int vertexCount,
    int indexCount,
  })
  get cpuMeshData => (
    vertices: null,
    positions: _positions,
    texCoords: null,
    indices: null,
    indexType: gpu.IndexType.int16,
    vertexCount: 6,
    indexCount: 0,
  );

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {}
}

class _Plain extends scene.Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {}
}

/// Keeps what is above [height].
Plane _above(double height) => Plane.normalconstant(Vector3(0, 1, 0), -height);

Ray _down(double x, double z) =>
    Ray.originDirection(Vector3(x, 10, z), Vector3(0, -1, 0));

void main() {
  tearDown(() => FrameClip.current = FrameClip.none);

  group('SectionBox', () {
    test('contains points inside a turned box and not outside', () {
      final box = SectionBox(
        center: Vector3(1, 2, 3),
        halfExtents: Vector3(2, 0.5, 1),
        rotation: Quaternion.axisAngle(Vector3(0, 1, 0), math.pi / 2),
      );
      expect(box.contains(Vector3(1, 2, 3)), isTrue);
      // The box's long axis runs along world Z after the quarter turn.
      expect(box.contains(Vector3(1, 2, 4.9)), isTrue);
      expect(box.contains(Vector3(2.9, 2, 3)), isFalse);
      expect(box.contains(Vector3(1, 2.6, 3)), isFalse);
    });

    test('covers an Aabb3', () {
      final box = SectionBox.fromAabb(
        Aabb3.minMax(Vector3(-1, 0, -2), Vector3(3, 1, 2)),
      );
      expect(box.contains(Vector3(2.9, 0.1, -1.9)), isTrue);
      expect(box.contains(Vector3(3.1, 0.5, 0)), isFalse);
    });
  });

  group('FrameClip', () {
    test('is the shared empty state with nothing set', () {
      expect(
        identical(FrameClip.resolve(const [], null), FrameClip.none),
        isTrue,
      );
      expect(FrameClip.none.clips(_Plain()), isFalse);
      expect(FrameClip.none.sceneSignature, 0);
    });

    test('cuts points and culls bounds behind a scene plane', () {
      final clip = FrameClip.resolve([_above(1)], null);
      final material = _Plain();
      expect(clip.clips(material), isTrue);
      expect(clip.cuts(material, Vector3(0, 0.5, 0)), isTrue);
      expect(clip.cuts(material, Vector3(0, 1.5, 0)), isFalse);
      final below = Aabb3.minMax(Vector3(-1, -1, -1), Vector3(1, 0.9, 1));
      final across = Aabb3.minMax(Vector3(-1, -1, -1), Vector3(1, 1.1, 1));
      expect(clip.culls(material, below), isTrue);
      expect(clip.culls(material, across), isFalse);
    });

    test('a material opts out of the scene and brings its own', () {
      final clip = FrameClip.resolve([_above(1)], null);
      final whole = _Plain()..clipsToScene = false;
      expect(clip.clips(whole), isFalse);
      expect(clip.cuts(whole, Vector3(0, 0, 0)), isFalse);

      final own = _Plain()
        ..clipsToScene = false
        ..sectionBox = SectionBox(halfExtents: Vector3.all(1));
      expect(clip.clips(own), isTrue);
      expect(clip.cuts(own, Vector3(0, 0, 0)), isFalse);
      expect(clip.cuts(own, Vector3(0, 2, 0)), isTrue);
      expect(FrameClip.none.clips(own), isTrue);

      final both = _Plain()
        ..clipPlanes = [Plane.normalconstant(Vector3(1, 0, 0), 0)];
      expect(clip.cuts(both, Vector3(1, 2, 0)), isFalse);
      expect(clip.cuts(both, Vector3(-1, 2, 0)), isTrue);
      expect(clip.cuts(both, Vector3(1, 0, 0)), isTrue);
    });

    test('a depth pre-pass blend is cut by the planes and by its cutoff', () {
      final material = PhysicallyBasedMaterial()
        ..alphaMode = AlphaMode.blend
        ..blending = MaterialBlending.depthPrepass
        ..clipPlanes = [_above(1)];
      expect(clipCutsDraw(_Slab(0), material), isTrue);
      // The engine's coverage shader draws its depth, whose clip twin takes
      // the mask the material binds.
      expect(material.coverageSurfaceShader, isNull);
      expect(material.depthAlphaMasked, isTrue);
      // A custom blend state has no depth draw of its own, and the planes'
      // pre-draw then cuts nothing by alpha.
      material.blendState = MaterialBlendState.premultiplied;
      expect(clipCutsDraw(_Slab(0), material), isTrue);
      expect(material.depthAlphaMasked, isFalse);
    });

    test('the signature follows the planes', () {
      final plane = _above(1);
      final a = FrameClip.resolve([plane], null).sceneSignature;
      expect(FrameClip.resolve([_above(1)], null).sceneSignature, a);
      plane.constant = -2;
      expect(FrameClip.resolve([plane], null).sceneSignature, isNot(a));
      expect(a, isNot(0));
    });

    test('a material whose planes move bumps the shared epoch', () {
      final material = _Plain()..clipPlanes = [_above(1)];
      final clip = FrameClip.none;
      clip.cuts(material, Vector3.zero());
      final epoch = FrameClip.ownEpoch;
      clip.cuts(material, Vector3.zero());
      expect(FrameClip.ownEpoch, epoch);
      material.clipPlanes.first.constant = -3;
      clip.cuts(material, Vector3.zero());
      expect(FrameClip.ownEpoch, epoch + 1);
    });
  });

  group('culling', () {
    test('drops items a plane cuts away whole, for every pass', () {
      final renderScene = RenderScene();
      final material = _Plain();
      final whole = _Plain()..clipsToScene = false;
      RenderItem at(double y, scene.Material m) =>
          RenderItem(geometry: _Slab(y), material: m)
            ..worldBounds = Aabb3.minMax(
              Vector3(-1, y - 0.1, -1),
              Vector3(1, y + 0.1, 1),
            );
      final low = at(0, material);
      final high = at(2, material);
      final lowWhole = at(0, whole);
      for (final item in [low, high, lowWhole]) {
        renderScene.add(item);
      }
      renderScene.rebuildIfDirty();
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-5, 5, -5, 5, -50, 50),
      );

      List<RenderItem> visible() {
        final seen = <RenderItem>[];
        renderScene.cull(frustum, seen.add);
        return seen;
      }

      expect(visible(), unorderedEquals([low, high, lowWhole]));
      FrameClip.current = FrameClip.resolve([_above(1)], null);
      expect(visible(), unorderedEquals([high, lowWhole]));
      FrameClip.current = FrameClip.resolve(
        const [],
        SectionBox(center: Vector3(0, 0, 0), halfExtents: Vector3.all(0.5)),
      );
      expect(visible(), unorderedEquals([low, lowWhole]));
    });
  });

  group('raycast', () {
    Node stack(scene.Material top, scene.Material bottom) => Node()
      ..add(Node(name: 'top', mesh: Mesh(_Slab(2), top)))
      ..add(Node(name: 'bottom', mesh: Mesh(_Slab(0), bottom)));

    test('passes through what a plane cut away', () {
      final root = stack(_Plain(), _Plain());
      expect(raycastNode(root, _down(0, 0))!.node.name, 'top');
      // Cut away everything above y = 1.
      final below = Plane.normalconstant(Vector3(0, -1, 0), 1);
      final hit = raycastNode(root, _down(0, 0), clipPlanes: [below]);
      expect(hit!.node.name, 'bottom');
      expect(
        raycastNodeAll(
          root,
          _down(0, 0),
          clipPlanes: [below],
        ).map((hit) => hit.node.name),
        ['bottom'],
      );
    });

    test('a section box keeps only what is inside', () {
      final root = stack(_Plain(), _Plain());
      final box = SectionBox(
        center: Vector3(0.5, 2, 0),
        halfExtents: Vector3(0.25, 0.5, 0.25),
      );
      expect(
        raycastNode(root, _down(0.5, 0), sectionBox: box)!.node.name,
        'top',
      );
      expect(raycastNode(root, _down(-0.5, 0), sectionBox: box), isNull);
    });

    test('honors a material that opts out or brings its own planes', () {
      final below = Plane.normalconstant(Vector3(0, -1, 0), 1);
      final whole = _Plain()..clipsToScene = false;
      expect(
        raycastNode(
          stack(whole, _Plain()),
          _down(0, 0),
          clipPlanes: [below],
        )!.node.name,
        'top',
      );
      // The top slab keeps only its +X half.
      final halved = _Plain()
        ..clipPlanes = [Plane.normalconstant(Vector3(1, 0, 0), 0)];
      final root = stack(halved, _Plain());
      expect(raycastNode(root, _down(0.5, 0))!.node.name, 'top');
      expect(raycastNode(root, _down(-0.5, 0))!.node.name, 'bottom');
    });

    // A Scene needs a GPU context to exist.
    final needsGpu = gpuAvailable() ? null : 'Requires a GPU device.';

    test('a scene passes its own planes', skip: needsGpu, () {
      final scene = Scene();
      scene.add(stack(_Plain(), _Plain()));
      expect(scene.raycast(_down(0, 0))!.node.name, 'top');
      scene.clipPlanes = [Plane.normalconstant(Vector3(0, -1, 0), 1)];
      expect(scene.raycast(_down(0, 0))!.node.name, 'bottom');
      scene.clipPlanes = [];
      scene.sectionBox = SectionBox(
        center: Vector3(0, 0, 0),
        halfExtents: Vector3.all(0.5),
      );
      expect(scene.raycastAll(_down(0, 0)).single.node.name, 'bottom');
    });

    test(
      'a scene with no planes does not draw with another scene\'s',
      skip: needsGpu,
      () {
        final cut = Scene();
        final whole = Scene();
        cut.clipPlanes = [Plane.normalconstant(Vector3(0, -1, 0), 1)];
        cut.debugResolveClip();
        expect(FrameClip.current.sceneCount, 1);
        whole.debugResolveClip();
        expect(FrameClip.current, same(FrameClip.none));
        cut.debugResolveClip();
        expect(FrameClip.current.sceneCount, 1);
        // Clearing the planes clears them for its own frames too.
        cut.clipPlanes = [];
        cut.debugResolveClip();
        expect(FrameClip.current, same(FrameClip.none));
      },
    );
  });
}
