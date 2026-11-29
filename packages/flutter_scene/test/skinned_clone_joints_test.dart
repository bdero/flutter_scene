// Regression tests for per-item skin state on shared SkinnedGeometry: cloned
// skeletons, unskinned bind-pose draws, and detaching Node.skin. Real GPU
// pixel readback of bind-pose and detached draws lives in
// examples/smoke_render/integration_test/skinned_bind_pose_test.dart.

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:flutter_scene/src/geometry/geometry.dart'
    show kSkinnedPositionOnlyLayout;
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:flutter_scene/src/importer/constants.dart'
    show kSkinnedPerVertexSize;
// ignore: implementation_imports
import 'package:flutter_scene/src/render/render_scene.dart';

import 'support/gpu_available.dart';

/// Records every [setJointsTexture] call so the test can assert which
/// skeleton each draw would bind.
class _RecordingGeometry extends Geometry {
  final List<(gpu.Texture?, int)> jointsCalls = [];

  @override
  void setJointsTexture(gpu.Texture? texture, int width) {
    jointsCalls.add((texture, width));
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

class _RecordingSkinnedGeometry extends SkinnedGeometry {
  final List<(gpu.Texture?, int)> jointsCalls = [];
  final List<gpu.BufferView?> preSkinnedCalls = [];

  @override
  void setJointsTexture(gpu.Texture? texture, int width) {
    super.setJointsTexture(texture, width);
    jointsCalls.add((texture, width));
  }

  @override
  void setPreSkinnedVertices(gpu.BufferView? vertices) {
    super.setPreSkinnedVertices(vertices);
    preSkinnedCalls.add(vertices);
  }
}

class _StubMaterial extends Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) => throw UnsupportedError('Stub material is not renderable');
}

/// A node with a mesh, a one-joint skin, and the joint as a child, so
/// [Node.clone] re-binds each clone's skin to its own joint.
Node _skinnedTemplate(Geometry geometry) {
  final joint = Node(name: 'joint');
  final template = Node(mesh: Mesh(geometry, _StubMaterial()));
  template.add(joint);
  template.skin = Skin()
    ..joints.add(joint)
    ..inverseBindMatrices.add(Matrix4.identity());
  return template;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hasGpu = gpuAvailable();

  RenderItem itemOf(RenderScene renderScene, Node node) =>
      renderScene.items.singleWhere((item) => identical(item.sourceNode, node));

  test('cloned skinned nodes carry their own joints textures', () {
    final renderScene = RenderScene();
    final root = Node()..debugMountInto(renderScene);

    final geometry = _RecordingGeometry();
    final template = _skinnedTemplate(geometry);
    final a = template.clone();
    final b = template.clone();
    root.add(a);
    root.add(b);
    root.scenePrePass(0.0);

    final itemA = itemOf(renderScene, a);
    final itemB = itemOf(renderScene, b);

    // The geometry (the heavy GPU resource) stays shared across clones...
    expect(itemA.geometry, same(geometry));
    expect(itemB.geometry, same(geometry));
    // ...so per-skeleton state must not be written into it by the pre-pass.
    expect(geometry.jointsCalls, isEmpty);

    // Each clone's item carries its own skin's texture.
    expect(itemA.jointsTexture, isNotNull);
    expect(itemB.jointsTexture, isNotNull);
    expect(itemA.jointsTexture, isNot(same(itemB.jointsTexture)));
    expect(itemA.jointsTextureWidth, greaterThan(0));
  }, skip: hasGpu ? false : 'no GPU context in this environment');

  test('applyJointsTexture binds each item\'s own skeleton per draw', () {
    final renderScene = RenderScene();
    final root = Node()..debugMountInto(renderScene);

    final geometry = _RecordingGeometry();
    final template = _skinnedTemplate(geometry);
    final a = template.clone();
    final b = template.clone();
    root.add(a);
    root.add(b);
    root.scenePrePass(0.0);

    final itemA = itemOf(renderScene, a);
    final itemB = itemOf(renderScene, b);

    // The render passes call this immediately before each draw's bind.
    itemA.applyJointsTexture(geometry);
    itemB.applyJointsTexture(geometry);
    expect(geometry.jointsCalls, [
      (itemA.jointsTexture, itemA.jointsTextureWidth),
      (itemB.jointsTexture, itemB.jointsTextureWidth),
    ]);
  }, skip: hasGpu ? false : 'no GPU context in this environment');

  test('applyJointsTexture is a no-op for unskinned items', () {
    final geometry = _RecordingGeometry();
    final item = RenderItem(geometry: geometry, material: _StubMaterial());
    item.applyJointsTexture(geometry);
    expect(geometry.jointsCalls, isEmpty);
  });

  test('unskinned item clears prior state on a shared SkinnedGeometry', () {
    final geometry = _RecordingSkinnedGeometry();
    final material = _StubMaterial();
    final unskinned = RenderItem(geometry: geometry, material: material);

    unskinned.applyJointsTexture(geometry);
    expect(geometry.jointsCalls, [(null, 0)]);
    expect(geometry.preSkinnedCalls, [null]);
  });

  test('SkinnedGeometry velocity layout uses the 104-byte skinned stride', () {
    final layout = SkinnedGeometry().velocityPositionLayout;
    expect(layout, same(kSkinnedPositionOnlyLayout));
    expect(layout!.buffers.first.strideInBytes, kSkinnedPerVertexSize);
  });

  test('clearing Node.skin detaches the item skeleton and settles motion', () {
    final renderScene = RenderScene();
    final root = Node()..debugMountInto(renderScene);

    final geometry = _RecordingSkinnedGeometry();
    final node = _skinnedTemplate(geometry);
    root.add(node);
    root.scenePrePass(0.0);

    final item = itemOf(renderScene, node);
    expect(item.jointsTexture, isNotNull);
    expect(item.skin, isNotNull);
    expect(item.isMoving, isTrue);

    node.skin = null;
    root.scenePrePass(0.0);
    expect(item.jointsTexture, isNull);
    expect(item.previousJointsTexture, isNull);
    expect(item.jointsTextureWidth, 0);
    expect(item.skin, isNull);
    expect(item.preSkinnedVertices, isNull);
    expect(item.preSkinnedSource, isNull);
    expect(item.isMoving, isTrue);

    // Once detached and stationary, the static fast path clears isMoving.
    root.scenePrePass(0.0);
    expect(item.isMoving, isFalse);
  }, skip: hasGpu ? false : 'no GPU context in this environment');
}
