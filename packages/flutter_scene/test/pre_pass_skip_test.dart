import 'dart:math' as math;

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/foundation.dart' show engineErrorReporter;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene3d/src/render/render_scene.dart'
    show RenderItem, RenderScene;
// ignore: implementation_imports
import 'package:scene3d/src/pre_pass_epoch.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

/// The scene pre-pass skips subtrees that settled on an earlier frame and
/// have not changed since (fake materials and geometry, no GPU).

class _FakeMaterial implements Material {
  bool hidden = false;

  @override
  bool get drawsNothing => hidden;

  @override
  Set<RenderInput> get sceneInputs => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A material whose draws-nothing flips without a setter (a resource
/// finishing loading).
class _VaryingMaterial extends _FakeMaterial implements VaryingDrawsNothing {}

class _FakeGeometry implements Geometry {
  int version = 0;

  @override
  bool prePassWatched = false;

  /// What [Geometry.setLocalBounds] does.
  void bump() {
    version++;
    if (prePassWatched) PrePassEpoch.bump();
  }

  @override
  int get localBoundsVersion => version;

  @override
  VertexSpace get vertexSpace => VertexSpace.model;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// The loaded shader a `.fmat` material is handed (no GPU).
final class _FakeShader extends gpu.Shader {
  @override
  gpu.UniformSlot getUniformSlot(String uniformName) => _FakeSlot();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeSlot extends gpu.UniformSlot {
  @override
  int? get sizeInBytes => 16;

  @override
  int? getMemberOffsetInBytes(String memberName) => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Holds nothing, so a background material load from it fails.
final class _NoAssets extends AssetSource {
  @override
  Future<ByteData> load(String key) async => throw AssetNotFoundException(key);
}

/// Moves its node a little every frame once loaded.
class _Drifter extends Component {
  double x = 0;

  @override
  void update(double deltaSeconds) {
    x += 1;
    node.localTransform = Matrix4.translationValues(x, 0, 0);
  }
}

/// Moves its node's parent every frame once loaded, from below it.
class _ParentDrifter extends Component {
  double y = 0;

  @override
  void update(double deltaSeconds) {
    final parent = node.parent;
    if (parent == null) return;
    y += 1;
    parent.localTransform = Matrix4.translationValues(0, y, 0);
  }
}

/// Stands for a component that rebuilds its geometry every frame.
class _Rebuilt extends MeshComponent {
  _Rebuilt(super.mesh);
}

/// Sets a primitive's `visible` from its tick once armed, the way a level of
/// detail component does it.
class _Toggler extends Component {
  _Toggler(this.primitive);

  final MeshPrimitive primitive;
  bool? pending;

  @override
  void update(double deltaSeconds) {
    final value = pending;
    if (value == null) return;
    pending = null;
    primitive.visible = value;
  }
}

const _frame = 1 / 60;

Node _meshNode(String name, Geometry geometry, Material material) =>
    Node(name: name, mesh: Mesh(geometry, material));

/// A root with [houses] children of [parts] mesh-bearing leaves each.
Node _village(int houses, int parts, Geometry geometry, Material material) {
  final root = Node(name: 'root');
  for (var h = 0; h < houses; h++) {
    final house = Node(name: 'house$h');
    for (var p = 0; p < parts; p++) {
      house.add(_meshNode('h${h}p$p', geometry, material));
    }
    root.add(house);
  }
  return root;
}

int _visitsOf(Node root) {
  final before = Node.debugPrePassVisits;
  root.scenePrePass(_frame);
  return Node.debugPrePassVisits - before;
}

void main() {
  setUp(() => Node.debugPrePassSkipping = true);
  tearDown(() => Node.debugPrePassSkipping = true);

  group('T-SF9-1 skipping', () {
    test('a settled static tree is not walked again', () {
      final root = _village(3, 4, _FakeGeometry(), _FakeMaterial());
      root.debugMountInto(RenderScene());
      expect(_visitsOf(root), 1 + 3 + 12, reason: 'first frame walks all');
      // The frame after the first one still resets the motion flags.
      _visitsOf(root);
      expect(_visitsOf(root), 0, reason: 'nothing changed: nothing walked');
    });

    test('a change walks only the changed branch', () {
      final root = _village(3, 4, _FakeGeometry(), _FakeMaterial());
      root.debugMountInto(RenderScene());
      _visitsOf(root);
      _visitsOf(root);
      final leaf = root.children[1].children[2];
      leaf.renderOrder = 5;
      expect(_visitsOf(root), 3, reason: 'root, house1, the leaf');
    });

    test('with skipping off every node is walked every frame', () {
      Node.debugPrePassSkipping = false;
      final root = _village(2, 2, _FakeGeometry(), _FakeMaterial());
      root.debugMountInto(RenderScene());
      _visitsOf(root);
      _visitsOf(root);
      expect(_visitsOf(root), 1 + 2 + 4);
    });
  });

  group('T-SF9-2 invalidation reaches skipped subtrees', () {
    late Node root;
    late RenderScene renderScene;
    late _FakeMaterial material;
    late _FakeGeometry geometry;

    RenderItem itemOf(Node node) =>
        renderScene.items.firstWhere((i) => identical(i.sourceNode, node));

    setUp(() {
      material = _FakeMaterial();
      geometry = _FakeGeometry();
      root = _village(2, 3, geometry, material);
      renderScene = RenderScene();
      root.debugMountInto(renderScene);
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
    });

    test('an ancestor move reaches its descendants', () {
      final house = root.children[0];
      final leaf = house.children[1];
      house.localTransform = Matrix4.translationValues(7, 0, 0);
      root.scenePrePass(_frame);
      expect(itemOf(leaf).worldTransform.getTranslation().x, 7);
      expect(itemOf(leaf).isMoving, isTrue);
      root.scenePrePass(_frame);
      expect(itemOf(leaf).isMoving, isFalse, reason: 'motion spent');
      expect(_visitsOf(root), 0);
    });

    test('hiding and showing an ancestor', () {
      final house = root.children[1];
      final leaf = house.children[0];
      house.visible = false;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).visible, isFalse);
      house.visible = true;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).visible, isTrue);
    });

    test('node properties set on a settled node', () {
      final leaf = root.children[0].children[2];
      final color = Vector4(1, 0, 0, 1);
      leaf
        ..layers = 4
        ..lightChannelMask = 2
        ..frustumCulled = false
        ..shadowStatic = true
        ..shadowCastingMode = ShadowCastingMode.off
        ..highlightColor = color;
      root.scenePrePass(_frame);
      final item = itemOf(leaf);
      expect(item.layers, 4);
      expect(item.lightChannelMask, 2);
      expect(item.frustumCulled, isFalse);
      expect(item.shadowStatic, isTrue);
      expect(item.shadowCastingMode, ShadowCastingMode.off);
      expect(item.highlightColor, color);
    });

    test('primitive assignments on a settled node', () {
      final leaf = root.children[1].children[1];
      final other = _FakeMaterial();
      leaf.mesh!.primitives.single
        ..material = other
        ..visible = false
        ..castsShadow = false;
      root.scenePrePass(_frame);
      final item = itemOf(leaf);
      expect(item.material, same(other));
      expect(item.primitiveVisible, isFalse);
      expect(item.primitiveCastsShadow, isFalse);
    });

    test('a material whose draws-nothing varies is re-read every frame', () {
      final varying = _VaryingMaterial();
      final leaf = root.children[0].children[0];
      leaf.mesh!.primitives.single.material = varying;
      root.scenePrePass(_frame);
      root.scenePrePass(_frame);
      varying.hidden = true;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).visible, isFalse);
    });

    test('a child added under a settled parent is walked in tree order', () {
      final house = root.children[0];
      final added = _meshNode('added', geometry, material);
      house.children.first.add(added);
      root.scenePrePass(_frame);
      final order = <Node>[];
      void collect(Node n) {
        order.add(n);
        n.children.forEach(collect);
      }

      collect(root);
      for (var i = 1; i < order.length; i++) {
        expect(order[i].treeIndex, order[i - 1].treeIndex + 1);
      }
      expect(itemOf(added).visible, isTrue);
    });

    test('a subtree moved under its preceding sibling keeps its index', () {
      // root: [q, s: [leaf]] in pre-order root, q, s, leaf. Moving s under q
      // keeps every tree index, but s and leaf now follow q's transform.
      final q = Node(name: 'q')
        ..localTransform = Matrix4.translationValues(0, 0, 9);
      final leaf = _meshNode('leaf', geometry, material);
      final s = Node(name: 's')..add(leaf);
      final local = Node(name: 'local')..addAll([q, s]);
      root.add(local);
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
      final index = leaf.treeIndex;
      s.detach();
      q.add(s);
      root.scenePrePass(_frame);
      expect(leaf.treeIndex, index);
      expect(itemOf(leaf).worldTransform.getTranslation().z, 9);
    });

    test('a bounds change of a settled geometry is noticed', () {
      final leaf = root.children[1].children[2];
      final own = UnskinnedGeometry();
      leaf.mesh = Mesh(own, material);
      root.scenePrePass(_frame);
      root.scenePrePass(_frame);
      expect(_visitsOf(root), 0);
      final version = own.localBoundsVersion;
      own.setLocalBounds(Aabb3.minMax(Vector3.zero(), Vector3.all(1)), null);
      expect(own.localBoundsVersion, version + 1);
      expect(_visitsOf(root), greaterThan(0));
      expect(itemOf(leaf).worldBounds, isNotNull);
    });

    test('a mesh component subclass does not watch its geometry', () {
      final own = UnskinnedGeometry();
      root.children[0].add(
        Node(name: 'trail')..addComponent(_Rebuilt(Mesh(own, material))),
      );
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
      expect(own.prePassWatched, isFalse);
      final visits = _visitsOf(root);
      expect(visits, 3, reason: 'root, house0, trail: walked every frame');
      own.setLocalBounds(Aabb3.minMax(Vector3.zero(), Vector3.all(1)), null);
      expect(_visitsOf(root), visits, reason: 'no full walk');
    });

    test('a bounds change of an unwatched geometry walks nothing', () {
      final own = UnskinnedGeometry();
      root.scenePrePass(_frame);
      own.setLocalBounds(Aabb3.minMax(Vector3.zero(), Vector3.all(1)), null);
      expect(_visitsOf(root), 0);
    });

    test('a ticking component keeps its node walked', () async {
      final leaf = root.children[1].children[0];
      final drifter = _Drifter();
      leaf.addComponent(drifter);
      root.scenePrePass(_frame);
      await Future<void>.delayed(Duration.zero); // onLoad completes
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
      expect(drifter.x, greaterThanOrEqualTo(3));
      root.scenePrePass(_frame);
      // The component ticks before the node's items refresh.
      expect(itemOf(leaf).worldTransform.getTranslation().x, drifter.x);
    });
  });

  // Random edits through the public API, the same on two copies of one
  // scene: one walked with skipping, one without. Every frame both must hold
  // the same render state.
  group('T-SF9-3 equivalence with the full walk', () {
    for (var seed = 1; seed <= 24; seed++) {
      test('seed $seed', () async {
        await _equivalence(seed, frames: 120);
      });
    }
  });

  // The lists behind mesh primitives and children are public and mutable:
  // an edit made through them, not through a setter, must still reach a
  // settled subtree. Each case edits two copies of one settled scene, one
  // walked with skipping and one without, and compares their render state.
  group('T-RB25L-1 state upstream added reaches settled subtrees', () {
    late Node root;
    late RenderScene renderScene;
    late _FakeMaterial material;

    RenderItem itemOf(Node node) =>
        renderScene.items.firstWhere((i) => identical(i.sourceNode, node));

    setUp(() {
      material = _FakeMaterial();
      root = _village(2, 3, _FakeGeometry(), material);
      renderScene = RenderScene();
      root.debugMountInto(renderScene);
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
    });

    test('receivesShadows set on a settled node', () {
      final leaf = root.children[1].children[0];
      expect(itemOf(leaf).receivesShadows, isTrue);
      leaf.receivesShadows = false;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).receivesShadows, isFalse);
      leaf.receivesShadows = true;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).receivesShadows, isTrue);
    });

    test('a .fmat material that loads after its node settled', () async {
      final previous = engineErrorReporter;
      // The load from [_NoAssets] fails once the test has handed the material
      // its shaders; that report is not what this test is about.
      engineErrorReporter = (error, stack, context) {};
      addTearDown(() => engineErrorReporter = previous);
      final loading = FmatMaterial(
        FmatDefinition.unrecorded(
          const FmatSource<FmatFeature>('shaders/pre_pass.fmat'),
          const {},
        ),
        bundle: _NoAssets(),
      );
      expect(loading.drawsNothing, isTrue);
      final leaf = root.children[1].children[2];
      leaf.mesh = Mesh(_FakeGeometry(), loading);
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
      expect(_visitsOf(root), 0, reason: 'settled while loading');
      expect(itemOf(leaf).visible, isFalse);
      // What the background load hands over when it lands.
      loading.adoptLoaded(
        fragmentShader: _FakeShader(),
        metadata: const {'shading_model': 'unlit', 'blending': 'opaque'},
      );
      expect(loading.drawsNothing, isFalse);
      root.scenePrePass(_frame);
      expect(itemOf(leaf).visible, isTrue);
      await loading.whenLoaded.then<void>((_) {}, onError: (Object _) {});
    });

    test('vertexSpace set on a settled geometry', () {
      final house = root.children[0];
      final leaf = house.children[1];
      final own = UnskinnedGeometry();
      leaf.mesh = Mesh(own, material);
      house.localTransform = Matrix4.translationValues(7, 0, 0);
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
      expect(_visitsOf(root), 0);
      expect(itemOf(leaf).worldTransform.getTranslation().x, 7);
      own.vertexSpace = VertexSpace.world;
      root.scenePrePass(_frame);
      expect(
        itemOf(leaf).worldTransform.getTranslation().x,
        0,
        reason: 'world-space vertices draw without the node transform',
      );
    });
  });

  group('T-FK1-1 list edits reach settled subtrees', () {
    final geometries = <Geometry>[for (var i = 0; i < 3; i++) _FakeGeometry()];
    final materials = [for (var i = 0; i < 3; i++) _FakeMaterial()];
    MeshPrimitive primitive(int k) =>
        MeshPrimitive(geometries[k % 3], materials[k % 3]);
    Node scene() {
      final root = Node(name: 'root');
      for (var h = 0; h < 2; h++) {
        final house = Node(name: 'house$h');
        for (var p = 0; p < 3; p++) {
          house.add(
            Node(
              name: 'h${h}p$p',
              mesh: Mesh.primitives(
                primitives: [primitive(p), primitive(p + 1)],
              ),
            ),
          );
        }
        root.add(house);
      }
      return root;
    }

    /// Settles both copies, applies [edit] to each, walks one frame and
    /// compares. Returns the skipping copy.
    _Copy compare(void Function(Node root) edit) {
      final copies = [_Copy(scene()), _Copy(scene())];
      for (var c = 0; c < 2; c++) {
        Node.debugPrePassSkipping = c == 0;
        for (var i = 0; i < 3; i++) {
          copies[c].root.scenePrePass(_frame);
        }
      }
      Node.debugPrePassSkipping = true;
      expect(_visitsOf(copies[0].root), 0, reason: 'settled before the edit');
      for (final copy in copies) {
        edit(copy.root);
      }
      for (var c = 0; c < 2; c++) {
        Node.debugPrePassSkipping = c == 0;
        copies[c].root.scenePrePass(_frame);
      }
      Node.debugPrePassSkipping = true;
      expect(_state(copies[0]), _state(copies[1]));
      return copies[0];
    }

    List<MeshPrimitive> primitivesOf(Node root) =>
        root.children[1].children[1].mesh!.primitives;

    final primitiveEdits = <String, void Function(List<MeshPrimitive>)>{
      'add': (l) => l.add(primitive(2)),
      'addAll': (l) => l.addAll([primitive(2), primitive(0)]),
      'insert': (l) => l.insert(0, primitive(2)),
      'insertAll': (l) => l.insertAll(1, [primitive(2)]),
      'index assignment': (l) => l[0] = primitive(2),
      'remove': (l) => l.remove(l.last),
      'removeAt': (l) => l.removeAt(0),
      'removeLast': (l) => l.removeLast(),
      'removeWhere': (l) => l.removeWhere((p) => p == l.first),
      'retainWhere': (l) => l.retainWhere((p) => p == l.first),
      'removeRange': (l) => l.removeRange(0, 1),
      'replaceRange': (l) => l.replaceRange(0, 2, [primitive(2)]),
      'setAll': (l) => l.setAll(0, [primitive(2)]),
      'setRange': (l) => l.setRange(0, 1, [primitive(2)]),
      'fillRange': (l) => l.fillRange(0, 2, primitive(2)),
      'clear': (l) => l.clear(),
      'length': (l) => l.length = 1,
      'sort': (l) => l.sort(
        (a, b) => geometries
            .indexOf(b.geometry)
            .compareTo(geometries.indexOf(a.geometry)),
      ),
      'shuffle': (l) => l.shuffle(math.Random(3)),
    };
    for (final entry in primitiveEdits.entries) {
      test('Mesh.primitives ${entry.key}', () {
        final copy = compare((root) => entry.value(primitivesOf(root)));
        final leaf = copy.root.children[1].children[1];
        final geometriesNow = [
          for (final p in leaf.mesh!.primitives) p.geometry,
        ];
        final drawn = [
          for (final item in copy.renderScene.items)
            if (identical(item.sourceNode, leaf)) item.geometry,
        ];
        expect(drawn, unorderedEquals(geometriesNow));
      });
    }

    test('a mesh shared by two nodes reaches both', () {
      compare((root) {
        final shared = Mesh.primitives(primitives: [primitive(0)]);
        root.children[0].children[0].mesh = shared;
        root.children[1].children[2].mesh = shared;
        // Settle the new assignment, then edit the shared list.
        for (var i = 0; i < 3; i++) {
          root.scenePrePass(_frame);
        }
        shared.primitives.add(primitive(1));
      });
    });

    test('a cloned mesh notices edits of its own list', () {
      final copy = compare((root) {
        final leaf = root.children[0].children[2];
        leaf.mesh = leaf.mesh!.clone();
        for (var i = 0; i < 3; i++) {
          root.scenePrePass(_frame);
        }
        leaf.mesh!.primitives.removeLast();
      });
      final leaf = copy.root.children[0].children[2];
      final drawn = copy.renderScene.items.where(
        (item) => identical(item.sourceNode, leaf),
      );
      expect(drawn, hasLength(1));
    });

    test('the list given to Mesh.primitives is not aliased', () {
      final given = [primitive(0)];
      final mesh = Mesh.primitives(primitives: given);
      // The mesh owns its list, so every edit goes through one that tells
      // the pre-pass; editing the given list afterwards changes nothing.
      given.add(primitive(1));
      expect(mesh.primitives, hasLength(1));
      mesh.primitives.add(primitive(2));
      expect(given, hasLength(2));
    });

    // Mutable state reached without a setter that needs no list wrapper:
    // pinned so a later change to the skipping keeps it covered.
    void settle(Node root) {
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
    }

    test('a highlight color edited in place', () {
      final copy = compare((root) {
        final leaf = root.children[0].children[1];
        leaf.highlightColor = Vector4(1, 0, 0, 1);
        settle(root);
        leaf.highlightColor!.y = 0.5;
      });
      final leaf = copy.root.children[0].children[1];
      final item = copy.renderScene.items.firstWhere(
        (i) => identical(i.sourceNode, leaf),
      );
      // The item holds the node's vector, so the edit needs no walk.
      expect(item.highlightColor!.y, 0.5);
    });

    test('a local transform edited in place, then marked dirty', () {
      final copy = compare((root) {
        root.children[1].localTransform.setTranslationRaw(0, 4, 0);
        root.children[1].markTransformDirty();
      });
      final leaf = copy.root.children[1].children[0];
      final item = copy.renderScene.items.firstWhere(
        (i) => identical(i.sourceNode, leaf),
      );
      expect(item.worldTransform.getTranslation().y, 4);
    });

    test('a draw selector set on a settled primitive', () {
      MeshDrawSelection selector(MeshDrawContext context) =>
          const MeshDrawSelection(indexCount: 3);
      final copy = compare(
        (root) => primitivesOf(root).first.drawSelector = selector,
      );
      final leaf = copy.root.children[1].children[1];
      final item = copy.renderScene.items.firstWhere(
        (i) => identical(i.sourceNode, leaf),
      );
      // Read from the primitive when the draw is recorded, not by the walk.
      expect(item.drawSource!.drawSelector, same(selector));
    });

    final childEdits = <String, void Function(List<Node>)>{
      'reorder by insert': (l) => l.insert(0, l.removeLast()),
      'swap by index': (l) {
        final first = l.first;
        l[0] = l.last;
        l[l.length - 1] = first;
      },
      'sort': (l) => l.sort((a, b) => b.name.compareTo(a.name)),
      'setAll': (l) => l.setAll(0, l.reversed.toList()),
    };
    for (final entry in childEdits.entries) {
      test('Node.children ${entry.key}', () {
        final copy = compare((root) => entry.value(root.children[0].children));
        final order = copy.nodes;
        for (var i = 1; i < order.length; i++) {
          expect(order[i].treeIndex, order[i - 1].treeIndex + 1);
        }
      });
    }
  });

  group('T-FK1-2 equivalence with list edits', () {
    for (var seed = 1; seed <= 12; seed++) {
      test('seed $seed', () async {
        await _equivalence(seed, frames: 120, listEdits: true);
      });
    }
  });

  group('T-OPT12 primitive visibility marks its reader', () {
    late Node root;
    late RenderScene renderScene;
    late _FakeMaterial material;
    late _FakeGeometry geometry;

    RenderItem itemOf(Node node) =>
        renderScene.items.firstWhere((i) => identical(i.sourceNode, node));

    void settle([int frames = 3]) {
      for (var i = 0; i < frames; i++) {
        root.scenePrePass(_frame);
      }
    }

    setUp(() {
      material = _FakeMaterial();
      geometry = _FakeGeometry();
      // 1 + 6 + 54 = 61 nodes.
      root = _village(6, 9, geometry, material);
      renderScene = RenderScene();
      root.debugMountInto(renderScene);
      settle();
    });

    test('T-OPT12-1 · one primitive flag walks only its own branch', () {
      expect(_visitsOf(root), 0, reason: 'settled before the change');
      final leaf = root.children[3].children[4];
      leaf.mesh!.primitives.single.visible = false;
      // Root, the leaf's house, the leaf. Not all 61 nodes.
      expect(_visitsOf(root), lessThanOrEqualTo(3));
      expect(itemOf(leaf).primitiveVisible, isFalse);
      leaf.mesh!.primitives.single.visible = true;
      expect(_visitsOf(root), lessThanOrEqualTo(3));
      expect(itemOf(leaf).primitiveVisible, isTrue);
      settle(2);
      expect(_visitsOf(root), 0, reason: 'settled again');
    });

    test('T-OPT12-2 · the new flag shows at once and shadows are kept', () {
      final leaf = root.children[1].children[2];
      final other = root.children[1].children[3];
      final primitive = leaf.mesh!.primitives.single;
      expect(primitive.castsShadow, isTrue);
      primitive.visible = false;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).primitiveVisible, isFalse);
      expect(itemOf(leaf).drawsColor, isFalse);
      expect(itemOf(leaf).castsShadows, isTrue, reason: 'still a caster');
      expect(itemOf(other).primitiveVisible, isTrue, reason: 'a sibling');
      primitive.visible = true;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).primitiveVisible, isTrue);
      expect(itemOf(leaf).drawsColor, isTrue);
    });

    test(
      'T-OPT12-3 · a shared mesh and a shared primitive reach every node',
      () {
        final shared = Mesh(geometry, material);
        final a = root.children[0].children[0];
        final b = root.children[4].children[7];
        a.mesh = shared;
        b.mesh = shared;
        settle();
        shared.primitives.single.visible = false;
        root.scenePrePass(_frame);
        expect(itemOf(a).primitiveVisible, isFalse);
        expect(itemOf(b).primitiveVisible, isFalse);
        shared.primitives.single.visible = true;
        root.scenePrePass(_frame);
        expect(itemOf(a).primitiveVisible, isTrue);
        expect(itemOf(b).primitiveVisible, isTrue);

        // The same primitive in two different meshes.
        final primitive = MeshPrimitive(geometry, material);
        final c = root.children[2].children[1];
        final d = root.children[5].children[2];
        c.mesh = Mesh.primitives(primitives: [primitive]);
        d.mesh = Mesh.primitives(primitives: [primitive]);
        settle();
        primitive.visible = false;
        root.scenePrePass(_frame);
        expect(itemOf(c).primitiveVisible, isFalse);
        expect(itemOf(d).primitiveVisible, isFalse);
        primitive.visible = true;
        root.scenePrePass(_frame);
        expect(itemOf(c).primitiveVisible, isTrue);
        expect(itemOf(d).primitiveVisible, isTrue);
      },
    );

    test(
      'T-OPT12-4 · a moved mesh and a moved node reach the current reader',
      () {
        final mesh = Mesh(geometry, material);
        final a = root.children[0].children[0];
        final b = root.children[1].children[1];
        a.mesh = mesh;
        settle();
        // The mesh moves to another node; the first one gets a new mesh.
        a.mesh = Mesh(geometry, material);
        b.mesh = mesh;
        settle();
        mesh.primitives.single.visible = false;
        root.scenePrePass(_frame);
        expect(itemOf(b).primitiveVisible, isFalse);
        expect(itemOf(a).primitiveVisible, isTrue);
        mesh.primitives.single.visible = true;
        root.scenePrePass(_frame);
        expect(itemOf(b).primitiveVisible, isTrue);

        // A node taken out and put under another parent.
        final leaf = root.children[2].children[2];
        leaf.detach();
        root.children[3].add(leaf);
        settle();
        expect(_visitsOf(root), 0);
        leaf.mesh!.primitives.single.visible = false;
        expect(_visitsOf(root), lessThanOrEqualTo(3));
        expect(itemOf(leaf).primitiveVisible, isFalse);
        leaf.mesh!.primitives.single.visible = true;
        root.scenePrePass(_frame);
        expect(itemOf(leaf).primitiveVisible, isTrue);
      },
    );

    test(
      'T-OPT12-4b · a mesh handed over by retention leaves no stale reader',
      () {
        // Same geometry, so the swap takes the retention path: the old
        // reader must be forgotten, or the next one makes the primitive shared.
        final a = root.children[0].children[0];
        final b = root.children[1].children[1];
        final mesh = Mesh(geometry, material);
        a.mesh = mesh;
        settle();
        a.mesh = Mesh(geometry, material);
        b.mesh = mesh;
        settle();
        expect(_visitsOf(root), 0);
        mesh.primitives.single.visible = false;
        expect(_visitsOf(root), lessThanOrEqualTo(3));
        expect(itemOf(b).primitiveVisible, isFalse);
      },
    );

    test(
      'T-OPT12-5 · a tick toggles a primitive of an earlier or later node',
      () async {
        final early = root.children[0].children[0];
        final late = root.children[5].children[8];
        final earlyToggler = _Toggler(late.mesh!.primitives.single);
        final lateToggler = _Toggler(early.mesh!.primitives.single);
        early.addComponent(earlyToggler);
        late.addComponent(lateToggler);
        root.scenePrePass(_frame);
        await Future<void>.delayed(Duration.zero); // onLoad completes
        settle();

        // The earlier node's tick reaches the later node in the same frame.
        earlyToggler.pending = false;
        root.scenePrePass(_frame);
        expect(itemOf(late).primitiveVisible, isFalse);
        earlyToggler.pending = true;
        root.scenePrePass(_frame);
        expect(itemOf(late).primitiveVisible, isTrue);

        // The later node's tick reaches the earlier one in the next frame.
        lateToggler.pending = false;
        root.scenePrePass(_frame);
        expect(
          itemOf(early).primitiveVisible,
          isTrue,
          reason: 'already walked',
        );
        root.scenePrePass(_frame);
        expect(itemOf(early).primitiveVisible, isFalse);
      },
    );

    test('T-OPT12-6 · a primitive nobody read and a removed reader', () {
      // Never mounted, never walked.
      final lonely = Node(name: 'lonely', mesh: Mesh(geometry, material));
      lonely.mesh!.primitives.single.visible = false;
      lonely.mesh!.primitives.single.visible = true;
      // Nobody reads it: the change is not pinned to a node, so the next
      // walk visits every node, as it did before readers were tracked.
      expect(_visitsOf(root), 61);

      // Its reader was removed from the scene.
      final leaf = root.children[2].children[5];
      final primitive = leaf.mesh!.primitives.single;
      leaf.detach();
      settle();
      primitive.visible = false;
      primitive.visible = true;
      primitive.visible = false;
      root.scenePrePass(_frame);
      root.children[2].add(leaf);
      root.scenePrePass(_frame);
      expect(itemOf(leaf).primitiveVisible, isFalse, reason: 'current state');
      primitive.visible = true;
      root.scenePrePass(_frame);
      expect(itemOf(leaf).primitiveVisible, isTrue);

      // A primitive taken from its mesh and hidden afterwards.
      final taken = root.children[0].children[1].mesh!.primitives.removeLast();
      settle();
      expect(() => taken.visible = false, returnsNormally);
      root.scenePrePass(_frame);
    });
    test('T-OPT12-17 · a hidden reader is marked, not the epoch', () {
      // Hidden since before it was ever walked visible (a far group).
      final far = Node(name: 'far', mesh: Mesh(geometry, material))
        ..visible = false;
      root.children[2].add(far);
      settle();
      expect(_visitsOf(root), 0, reason: 'settled before the change');
      final primitive = far.mesh!.primitives.single;
      primitive.visible = false;
      // Root, the house, the hidden leaf. Not all 62 nodes.
      expect(_visitsOf(root), lessThanOrEqualTo(3));
      primitive.visible = true;
      expect(_visitsOf(root), lessThanOrEqualTo(3));
      primitive.visible = false;
      settle();
      far.visible = true;
      root.scenePrePass(_frame);
      expect(itemOf(far).primitiveVisible, isFalse, reason: 'current state');
      expect(itemOf(far).drawsColor, isFalse);
      expect(itemOf(far).castsShadows, isTrue, reason: 'still a caster');

      // Hidden by an ancestor since before it was ever walked visible.
      final house = Node(name: 'hiddenHouse')..visible = false;
      final inner = Node(name: 'inner', mesh: Mesh(geometry, material));
      house.add(inner);
      root.add(house);
      settle();
      final innerPrimitive = inner.mesh!.primitives.single;
      innerPrimitive.visible = false;
      expect(_visitsOf(root), lessThanOrEqualTo(3));
      settle();
      house.visible = true;
      root.scenePrePass(_frame);
      expect(itemOf(inner).primitiveVisible, isFalse, reason: 'current state');

      // The same primitive under a hidden and a shown node is shared.
      final shared = Mesh(geometry, material);
      final shown = root.children[0].children[0];
      final hidden = root.children[5].children[1]..visible = false;
      shown.mesh = shared;
      hidden.mesh = shared;
      settle();
      shared.primitives.single.visible = false;
      root.scenePrePass(_frame);
      expect(itemOf(shown).primitiveVisible, isFalse);
      hidden.visible = true;
      root.scenePrePass(_frame);
      expect(itemOf(hidden).primitiveVisible, isFalse);
    });
  });

  // The same random edits as T-FK1-2, plus meshes and primitives shared
  // between nodes and primitive flags switched on any of them.
  group('T-OPT12-7 equivalence with shared primitives', () {
    for (var seed = 1; seed <= 24; seed++) {
      test('seed $seed', () async {
        await _equivalence(seed, frames: 120, listEdits: true, shared: true);
      });
    }
  });
}

class _Copy {
  _Copy(this.root) : renderScene = RenderScene() {
    root.debugMountInto(renderScene);
  }

  final Node root;
  final RenderScene renderScene;
  final debugged = <Node>[];

  void clearDebugViews() {
    for (final node in debugged) {
      node.debugView = null;
    }
    debugged.clear();
  }

  List<Node> get nodes {
    final out = <Node>[];
    void collect(Node n) {
      out.add(n);
      n.children.forEach(collect);
    }

    collect(root);
    return out;
  }
}

Future<void> _equivalence(
  int seed, {
  required int frames,
  bool listEdits = false,
  bool shared = false,
}) async {
  final geometries = [for (var i = 0; i < 3; i++) _FakeGeometry()];
  final materials = [
    for (var i = 0; i < 3; i++) _FakeMaterial(),
    _VaryingMaterial(),
  ];
  Node build() => _village(4, 3, geometries[0], materials[0]);
  final copies = [_Copy(build()), _Copy(build())];
  final rng = math.Random(seed);
  var nextName = 0;
  final visits = [0, 0];

  void edit() {
    var kind = rng.nextInt(shared ? 27 : (listEdits ? 24 : 19));
    // Edits that walk every node (shared primitive state, debug views) are
    // rarer, so most frames can skip.
    if (const {9, 11, 15}.contains(kind) && rng.nextInt(3) > 0) kind = 0;
    // A primitive flag marks one node unless its primitive is shared.
    if (!shared && kind == 10 && rng.nextInt(3) > 0) kind = 0;
    if (const {24, 25}.contains(kind) && rng.nextInt(4) > 0) kind = 26;
    final index = rng.nextInt(copies[0].nodes.length);
    final pick = rng.nextInt(1 << 20);
    for (final copy in copies) {
      final nodes = copy.nodes;
      final node = nodes[index];
      final primitive = node.mesh?.primitives.first;
      switch (kind) {
        case 0:
          node.localTransform = Matrix4.translationValues(pick % 7 - 3.0, 0, 0);
        case 1:
          node.visible = pick.isEven;
        case 2:
          node.renderOrder = (pick % 3).toDouble();
        case 3:
          node.layers = 1 << (pick % 3);
        case 4:
          node.lightChannelMask = pick % 4;
        case 5:
          node.frustumCulled = pick.isEven;
        case 6:
          node.shadowStatic = pick.isEven;
        case 7:
          node.shadowCastingMode =
              ShadowCastingMode.values[pick % ShadowCastingMode.values.length];
        case 8:
          node.highlightColor = pick % 3 == 0
              ? null
              : Vector4(pick % 2 * 1.0, 0, 0, 1);
        case 9:
          primitive?.material = materials[pick % materials.length];
        case 10:
          primitive?.visible = pick.isEven;
        case 11:
          primitive?.castsShadow = pick.isEven;
        case 12:
          node.add(
            _meshNode(
              'n$nextName',
              geometries[pick % geometries.length],
              materials[pick % materials.length],
            ),
          );
        case 13:
          if (node.parent != null && pick.isEven) node.detach();
        case 14:
          if (node.mesh != null) {
            node.mesh = Mesh(
              geometries[pick % geometries.length],
              materials[pick % materials.length],
            );
          }
        case 15:
          // Cleared again below: the override count is global.
          node.debugView = DebugView.none;
          copy.debugged.add(node);
        case 16:
          final target = nodes[pick % nodes.length];
          var cycle = false;
          for (Node? p = target; p != null; p = p.parent) {
            if (identical(p, node)) cycle = true;
          }
          if (node.parent != null && !cycle) {
            node.detach();
            target.add(node);
          }
        case 17:
          if (pick % 5 == 0) node.addComponent(_Drifter());
        case 18:
          if (pick % 20 == 0) node.addComponent(_ParentDrifter());
        // List edits (T-FK1-2): no setter is involved.
        case 19:
          node.mesh?.primitives.add(
            MeshPrimitive(
              geometries[pick % geometries.length],
              materials[pick % materials.length],
            ),
          );
        case 20:
          final list = node.mesh?.primitives;
          if (list != null && list.length > 1) list.removeLast();
        case 21:
          node.mesh?.primitives[0] = MeshPrimitive(
            geometries[pick % geometries.length],
            materials[pick % materials.length],
          );
        case 22:
          final list = node.mesh?.primitives;
          if (list != null && list.length > 1) {
            list.insert(0, list.removeLast());
          }
        case 23:
          final children = node.children;
          if (children.length > 1) {
            children.setAll(0, children.reversed.toList());
          }
        // Shared primitives (T-OPT12-7).
        case 24:
          final source = nodes[pick % nodes.length].mesh;
          if (source != null) node.mesh = source;
        case 25:
          final source = nodes[pick % nodes.length].mesh;
          if (source != null && node.mesh != null) {
            node.mesh!.primitives.add(source.primitives.first);
          }
        case 26:
          final list = node.mesh?.primitives;
          if (list != null) list[pick % list.length].visible = pick.isEven;
      }
    }
    if (kind == 12) nextName++;
  }

  for (var f = 0; f < frames; f++) {
    final edits = rng.nextInt(5) ~/ 2;
    for (var e = 0; e < edits; e++) {
      edit();
    }
    if (rng.nextInt(9) == 0) {
      geometries[rng.nextInt(geometries.length)].bump();
    }
    if (rng.nextInt(3) == 0) {
      for (final copy in copies) {
        copy.clearDebugViews();
      }
    }
    if (rng.nextInt(7) == 0) {
      final m = materials.last;
      m.hidden = !m.hidden;
    }
    for (var c = 0; c < 2; c++) {
      Node.debugPrePassSkipping = c == 0;
      final before = Node.debugPrePassVisits;
      copies[c].root.scenePrePass(_frame);
      visits[c] += Node.debugPrePassVisits - before;
    }
    Node.debugPrePassSkipping = true;
    expect(_state(copies[0]), _state(copies[1]), reason: 'seed $seed frame $f');
    // Lets newly added drifters finish loading, the same for both copies.
    await Future<void>.delayed(Duration.zero);
  }
  for (final copy in copies) {
    copy.clearDebugViews();
  }
  // The comparison means something only if the first copy really skipped.
  expect(visits[0], lessThan(visits[1] * 0.9), reason: 'visits $visits');
}

List<String> _state(_Copy copy) {
  final nodes = copy.nodes;
  final index = {for (var i = 0; i < nodes.length; i++) nodes[i]: i};
  final out = <String>[for (final n in nodes) '${n.name} tree=${n.treeIndex}'];
  final items = copy.renderScene.items.toList()
    ..sort((x, y) => x.sequence.compareTo(y.sequence));
  for (final item in items) {
    final owner = index[item.sourceNode];
    if (owner == null) continue; // a detached subtree's items left the scene
    out.add(
      [
        'n$owner',
        item.visible,
        item.primitiveVisible,
        item.frustumCulled,
        item.layers,
        item.renderOrder,
        item.lightChannelMask,
        item.shadowStatic,
        item.shadowCastingMode,
        item.primitiveCastsShadow,
        item.highlightColor,
        item.isMoving,
        item.debugView,
        identityHashCode(item.material),
        identityHashCode(item.geometry),
        item.worldTransform.storage.join(','),
        item.previousWorldTransform.storage.join(','),
      ].join(' '),
    );
  }
  return out;
}
