// The automatic batch of still meshes: which items join, what the merged
// geometry holds, and what takes a batch apart.

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' hide Material;
import 'package:flutter_scene/scene.dart' as scene show Material;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/geometry/geometry.dart' show StaticBatchSource;
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/scale_library.dart';
import 'package:scene_3d/src/render/scene_scale.dart';
import 'package:scene_3d/src/render/static_batch.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu show RenderPass, Shader;
import 'package:vector_math/vector_math.dart';

/// One triangle, readable and never drawn.
class _Triangle extends Geometry {
  _Triangle({this.bakes = true, this.vertices = 3}) {
    setLocalBounds(Aabb3.minMax(Vector3.zero(), Vector3(1, 1, 0)), null);
  }

  final bool bakes;
  final int vertices;

  @override
  bool get bakesIntoStaticBatch => bakes;

  @override
  StaticBatchSource? get staticBatchSource => (
    positions: Float32List.fromList([
      for (var i = 0; i < vertices ~/ 3; i++) ...[0, 0, 0, 1, 0, 0, 0, 1, 0],
    ]),
    normals: Float32List.fromList([
      for (var i = 0; i < vertices; i++) ...[0, 0, 1],
    ]),
    texCoords: null,
    texCoords1: null,
    colors: null,
    tangents: null,
    indices: null,
    wideIndices: false,
    vertexCount: vertices,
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

/// What a batch draws, holding the merged data for the test to read.
class _Merged extends Geometry {
  _Merged(this.data) {
    setLocalBounds(data.bounds, null);
  }

  final BakedMesh data;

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

class _Still extends scene.Material {
  _Still({this.bakes = true});

  final bool bakes;

  @override
  bool get bakesIntoStaticBatch => bakes;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {}
}

RenderItem _item(Geometry geometry, scene.Material material, Vector3 at) {
  final item = RenderItem(geometry: geometry, material: material)
    ..visible = true
    ..worldTransform.setTranslation(at);
  item.refreshWorldBounds();
  return item;
}

void main() {
  late RenderScene renderScene;
  late StaticBatcher batcher;
  final wait = SceneScale.settleFrames;

  setUp(() {
    // The library a large scene would fetch, put in place directly.
    installSceneScale();
    StaticBatcher.debugGeometryBuilder = _Merged.new;
    renderScene = RenderScene();
    batcher = sceneScaleStateOf(renderScene).batcher;
  });

  /// Adds [items], tells the batcher they settled, and runs it [frames].
  void settle(List<RenderItem> items, {int? frames}) {
    for (final item in items) {
      if (item.sceneSlot < 0) renderScene.add(item);
      renderScene.noteSettled(item);
    }
    for (var i = 0; i < (frames ?? wait + 2); i++) {
      batcher.update(paused: false);
    }
  }

  test('still meshes of one material become one item in world space', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 6; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    settle(items, frames: wait - 1);
    expect(batcher.batches, isEmpty);
    expect(renderScene.items, hasLength(6));

    settle(items, frames: 3);
    final batch = batcher.batches.single;
    expect(renderScene.items.single, same(batch.item));
    expect(batch.members, unorderedEquals(items));
    expect(batch.vertexCount, 18);
    expect(batch.firstIndex, [0, 3, 6, 9, 12, 15, 18]);
    for (final item in items) {
      expect(item.staticBatch, same(batch));
      expect(item.sceneSlot, -1);
    }
    final merged = (batch.item.geometry as _Merged).data;
    expect(merged.vertexCount, 18);
    expect(merged.indices, hasLength(18));
    expect(merged.texCoords, isNull);
    // Each member's first corner sits at its own place.
    final firsts = [
      for (var m = 0; m < 6; m++) merged.positions[merged.indices[m * 3] * 3],
    ];
    expect(firsts, unorderedEquals([0.0, 2.0, 4.0, 6.0, 8.0, 10.0]));
    expect(batch.item.worldBounds!.min.x, 0);
    expect(batch.item.worldBounds!.max.x, 11);
    expect(batch.item.material, same(material));
  });

  test('a mirrored member is turned over and keeps facing out', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 4; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    // Mirror the last across x, and scale it unevenly.
    items[3].worldTransform
      ..setIdentity()
      ..setTranslation(Vector3(20, 0, 0))
      ..scaleByVector3(Vector3(-2, 1, 1));
    items[3].refreshWorldBounds();
    settle(items);
    final batch = batcher.batches.single;
    final merged = (batch.item.geometry as _Merged).data;
    final slot = batch.members.indexOf(items[3]);
    final first = batch.firstIndex[slot];
    Vector3 corner(int c) {
      final v = merged.indices[first + c] * 3;
      return Vector3(
        merged.positions[v],
        merged.positions[v + 1],
        merged.positions[v + 2],
      );
    }

    // The triangle reaches toward -x now, and still winds to face +z.
    expect(corner(0).x, 20);
    final facing = (corner(1) - corner(0)).cross(corner(2) - corner(0));
    expect(facing.z, greaterThan(0));
    final v0 = merged.indices[first] * 3;
    expect(merged.normals[v0 + 2], closeTo(1, 1e-6));
  });

  test('a change to any member puts them all back', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 5; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    settle(items);
    expect(batcher.batches, hasLength(1));
    final mover = items[2];
    renderScene.noteChanged(mover);
    expect(batcher.batches, isEmpty);
    expect(renderScene.items, unorderedEquals(items));
    expect(mover.staticBatch, isNull);
    expect(mover.settledFrame, -1);
    expect(mover.settleWait, wait * 4);

    // The others settle again on their own and batch without the mover.
    for (var i = 0; i < wait + 2; i++) {
      batcher.update(paused: false);
    }
    final batch = batcher.batches.single;
    expect(batch.members, hasLength(4));
    expect(batch.members, isNot(contains(mover)));
    expect(renderScene.items, unorderedEquals([batch.item, mover]));
  });

  test('removing a member takes its batch apart first', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 4; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    settle(items);
    expect(batcher.batches, hasLength(1));
    renderScene.remove(items.first);
    expect(batcher.batches, isEmpty);
    expect(renderScene.items, unorderedEquals(items.skip(1)));
    // Three are too few to batch again.
    for (var i = 0; i < wait + 2; i++) {
      batcher.update(paused: false);
    }
    expect(batcher.batches, isEmpty);
  });

  test('a new material on a member takes its batch apart', () {
    final geometry = _Triangle();
    final items = [
      for (var i = 0; i < 4; i++)
        _item(geometry, _shared, Vector3(i * 2.0, 0, 0)),
    ];
    settle(items);
    expect(batcher.batches, hasLength(1));
    items[1].material = _Still();
    expect(batcher.batches, isEmpty);
  });

  test('what differs stays apart', () {
    final geometry = _Triangle();
    final a = _Still(), b = _Still();
    final items = [
      for (var i = 0; i < 4; i++) _item(geometry, a, Vector3(i * 2.0, 0, 0)),
      for (var i = 0; i < 4; i++) _item(geometry, b, Vector3(i * 2.0, 5, 0)),
      // Same material on another layer.
      for (var i = 0; i < 4; i++)
        _item(geometry, a, Vector3(i * 2.0, 9, 0))..layers = 2,
    ];
    settle(items, frames: wait + 6);
    expect(batcher.batches, hasLength(3));
    for (final batch in batcher.batches) {
      expect(batch.members.map((m) => m.material).toSet(), hasLength(1));
      expect(batch.members.map((m) => m.layers).toSet(), hasLength(1));
      expect(batch.item.layers, batch.members.first.layers);
    }
  });

  test('items that cannot bake draw on their own', () {
    final material = _Still();
    final items = [
      for (var i = 0; i < 4; i++)
        _item(_Triangle(bakes: false), material, Vector3(i * 2.0, 0, 0)),
      for (var i = 0; i < 4; i++)
        _item(_Triangle(), _Still(bakes: false), Vector3(i * 2.0, 3, 0)),
      for (var i = 0; i < 4; i++)
        _item(_Triangle(), material, Vector3(i * 2.0, 6, 0))..visible = false,
      for (var i = 0; i < 4; i++)
        _item(_Triangle(), material, Vector3(i * 2.0, 9, 0))
          ..highlightColor = Vector4(1, 0, 0, 1),
      // Too large a mesh to be worth a copy.
      for (var i = 0; i < 4; i++)
        _item(_Triangle(vertices: 3000), material, Vector3(i * 2.0, 12, 0)),
      // Too few to batch.
      for (var i = 0; i < 3; i++)
        _item(_Triangle(), _Still(), Vector3(i * 2.0, 15, 0)),
    ];
    settle(items, frames: wait + 10);
    expect(batcher.batches, isEmpty);
    expect(renderScene.items, hasLength(items.length));
  });

  test('a large group is split into batches built a frame apart', () {
    final geometry = _Triangle(vertices: 1500);
    final material = _Still();
    final items = [
      for (var i = 0; i < 40; i++)
        _item(geometry, material, Vector3((i % 8) * 2.0, 0, (i ~/ 8) * 2.0)),
    ];
    settle(items, frames: wait);
    expect(batcher.batches, hasLength(1));
    batcher.update(paused: false);
    expect(batcher.batches, hasLength(2));
    for (var i = 0; i < 4; i++) {
      batcher.update(paused: false);
    }
    // Sixteen meshes of 1,500 vertices fit a batch.
    expect(batcher.batches.map((b) => b.members.length), [16, 16, 8]);
    expect(batcher.bakedVertices, 40 * 1500);
    expect(renderScene.items, hasLength(3));
  });

  test('a scene settled before the library arrives is adopted', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 5; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    final hooks = (
      SceneScale.updateBatches,
      SceneScale.dissolveBatch,
      SceneScale.beginOcclusion,
    );
    SceneScale.updateBatches = null;
    final late = RenderScene();
    for (final item in items) {
      late.add(item);
      late.noteSettled(item);
    }
    // Nothing is queued while there is no one to read it.
    expect(late.settling, isEmpty);
    SceneScale.updateBatches = hooks.$1;
    final adopted = sceneScaleStateOf(late).batcher;
    for (var i = 0; i < wait + 2; i++) {
      adopted.update(paused: false);
    }
    expect(adopted.batches.single.members, unorderedEquals(items));
    expect(late.batchCount, 1);
  });

  test('pausing takes every batch apart', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 4; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    settle(items);
    expect(batcher.batches, hasLength(1));
    batcher.update(paused: true);
    expect(batcher.batches, isEmpty);
    expect(renderScene.items, unorderedEquals(items));
    expect(batcher.bakedVertices, 0);
  });

  test('a pass that asks for source items gets the members', () {
    final geometry = _Triangle();
    final material = _Still();
    final items = [
      for (var i = 0; i < 4; i++)
        _item(geometry, material, Vector3(i * 2.0, 0, 0)),
    ];
    final loner = _item(_Triangle(bakes: false), material, Vector3(0, 4, 0));
    settle([...items, loner]);
    renderScene.rebuildIfDirty();
    final frustum = Frustum.matrix(
      makeOrthographicMatrix(-50, 50, -50, 50, -50, 50),
    );
    final drawn = <RenderItem>[];
    renderScene.cull(frustum, drawn.add);
    expect(drawn, unorderedEquals([batcher.batches.single.item, loner]));
    final sources = <RenderItem>[];
    renderScene.cull(frustum, sources.add, sourceItems: true);
    expect(sources, unorderedEquals([...items, loner]));
    expect(renderScene.sourceItems, unorderedEquals([...items, loner]));
  });
}

final _shared = _Still();
