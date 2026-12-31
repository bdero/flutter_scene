import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/foundation.dart';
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
  bool get drawsNothingCanChange => false;

  @override
  Set<RenderInput> get sceneInputs => const {};

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A material whose draws-nothing flips without a setter (an intensity
/// reaching zero).
class _VaryingMaterial extends _FakeMaterial {
  @override
  bool get drawsNothingCanChange => true;
}

/// A material that draws nothing until its load lands, once.
class _LoadingMaterial extends _FakeMaterial {
  _LoadingMaterial() {
    hidden = true;
  }

  @override
  bool get drawsNothingCanChange => hidden;
}

final class _FakeSlot extends gpu.UniformSlot {
  @override
  int? get sizeInBytes => 96;

  @override
  int? getMemberOffsetInBytes(String memberName) =>
      const {'decal_inverse': 0, 'decal_fade': 64}[memberName];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeShader extends gpu.Shader {
  @override
  gpu.UniformSlot getUniformSlot(String uniformName) => _FakeSlot();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Holds nothing, so a load from it never lands on its own.
final class _NoAssets extends AssetSource {
  @override
  Future<ByteData> load(String key) async => throw AssetNotFoundException(key);
}

const Map<String, Object?> _decalMetadata = {
  'shading_model': 'lit',
  'blending': 'opaque',
  'parameters': [
    {'name': 'decal_inverse', 'type': 'mat4'},
    {'name': 'decal_fade', 'type': 'float', 'default': 1.0},
  ],
};

/// A material made from a definition, still loading.
FmatMaterial _pendingFmat() => FmatMaterial(
  FmatDefinition.unrecorded(
    const FmatSource<FmatFeature>('shaders/probe.fmat'),
    const {},
  ),
  bundle: _NoAssets(),
);

/// A subclass with work of its own in every pre-pass.
base class _PerFrameNode extends Node {
  _PerFrameNode({super.name, super.mesh});

  int frames = 0;

  @override
  void scenePrePass(double deltaSeconds, [bool ancestorsVisible = true]) {
    super.scenePrePass(deltaSeconds, ancestorsVisible);
    frames++;
  }
}

/// Pre-passes another tree from its tick.
class _NestedWalk extends Component {
  _NestedWalk(this.other);

  final Node other;
  void Function()? before;

  @override
  void update(double deltaSeconds) {
    before?.call();
    before = null;
    other.scenePrePass(deltaSeconds);
  }
}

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

    test('a .fmat material that loads after its node sat still', () async {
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
      expect(
        _visitsOf(root),
        greaterThan(0),
        reason: 'a node whose material is still loading is walked',
      );
      expect(itemOf(leaf).visible, isFalse);
      // What the background load hands over when it lands.
      loading.adoptLoaded(
        fragmentShader: _FakeShader(),
        metadata: const {'shading_model': 'unlit', 'blending': 'opaque'},
      );
      expect(loading.drawsNothing, isFalse);
      root.scenePrePass(_frame);
      expect(itemOf(leaf).visible, isTrue);
      for (var i = 0; i < 3; i++) {
        root.scenePrePass(_frame);
      }
      expect(_visitsOf(root), 0, reason: 'settled once loaded');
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

  group('state the walk reads that no setter reports', () {
    late EngineErrorReporter previousReporter;
    final pending = <FmatMaterial>[];

    FmatMaterial pendingFmat() {
      final material = _pendingFmat();
      pending.add(material);
      return material;
    }

    setUp(() {
      // The pending materials below fail their load, which is reported.
      previousReporter = engineErrorReporter;
      engineErrorReporter = (error, stack, context) {};
    });
    tearDown(() async {
      for (final material in pending) {
        await material.whenLoaded.then<void>((_) {}, onError: (_) {});
      }
      pending.clear();
      engineErrorReporter = previousReporter;
    });

    test('a material made from a definition draws once its load lands', () {
      bool script() {
        final material = pendingFmat();
        final node = _meshNode('fmat', _FakeGeometry(), material);
        final root = Node(name: 'root')..add(node);
        final scene = RenderScene();
        root.debugMountInto(scene);
        // Frames tick while the load is in flight.
        _walk(root, 3);
        expect(_itemOf(scene, node).visible, isFalse);
        material.adoptLoaded(
          fragmentShader: _FakeShader(),
          metadata: _decalMetadata,
        );
        expect(material.drawsNothing, isFalse);
        _walk(root, 3);
        expect(_visitsOf(root), Node.debugPrePassSkipping ? 0 : 2);
        return _itemOf(scene, node).visible;
      }

      Node.debugPrePassSkipping = false;
      expect(script(), isTrue, reason: 'the full walk shows it');
      Node.debugPrePassSkipping = true;
      expect(script(), isTrue, reason: 'the skipping walk shows it too');
    });

    test('a decal with a loading material is projected once it loads', () {
      bool script() {
        final material = pendingFmat();
        final DecalNode decal;
        try {
          decal = DecalNode(material: material, name: 'decal');
        } catch (error) {
          markTestSkipped('the decal box needs a GPU');
          return true;
        }
        decal.project(
          point: Vector3(1, 2, 3),
          normal: Vector3(0, 1, 0),
          size: 2,
        );
        final root = Node(name: 'root')..add(decal);
        root.debugMountInto(RenderScene());
        _walk(root, 3);
        material.adoptLoaded(
          fragmentShader: _FakeShader(),
          metadata: _decalMetadata,
        );
        _walk(root, 3);
        return material.parameters.isParameterAssigned('decal_inverse');
      }

      Node.debugPrePassSkipping = false;
      expect(script(), isTrue, reason: 'the full walk writes the inverse');
      Node.debugPrePassSkipping = true;
      expect(script(), isTrue, reason: 'the skipping walk writes it too');
    });

    test('a scene skips settled nodes and shows a material once loaded', () {
      final Scene scene;
      try {
        scene = Scene();
      } catch (error) {
        markTestSkipped('a Scene needs a GPU');
        return;
      }
      final material = pendingFmat();
      final loading = _meshNode('loading', _FakeGeometry(), material);
      final still = _meshNode('still', _FakeGeometry(), _FakeMaterial());
      scene.root
        ..add(loading)
        ..add(Node(name: 'group')..add(still));
      int tick() {
        final before = Node.debugPrePassVisits;
        scene.update(_frame);
        return Node.debugPrePassVisits - before;
      }

      tick();
      tick();
      expect(tick(), 2, reason: 'the root and the loading node');
      expect(_itemOf(scene.renderScene, loading).visible, isFalse);
      material.adoptLoaded(
        fragmentShader: _FakeShader(),
        metadata: _decalMetadata,
      );
      tick();
      expect(_itemOf(scene.renderScene, loading).visible, isTrue);
      tick();
      expect(tick(), 0, reason: 'everything settled');
      still.renderOrder = 3;
      expect(tick(), 3, reason: 'the root, the group and the node');
      expect(_itemOf(scene.renderScene, still).renderOrder, 3);
      scene.dispose();
    });

    test('a node subclass has its pre-pass run every frame', () {
      final custom = _PerFrameNode(name: 'custom');
      final still = _meshNode('still', _FakeGeometry(), _FakeMaterial());
      final root = Node(name: 'root')
        ..add(Node(name: 'group')..add(custom))
        ..add(Node(name: 'other')..add(still));
      root.debugMountInto(RenderScene());
      _walk(root, 10);
      expect(custom.frames, 10);
      // Its plain neighbors still settle.
      expect(_visitsOf(root), 3, reason: 'root, group, custom');
    });

    test('a ticking component keeps its node and ancestors walked', () async {
      final custom = _PerFrameNode(name: 'withComponent')
        ..addComponent(_NestedWalk(Node(name: 'nothing')));
      final root = Node(name: 'root')..add(Node(name: 'group')..add(custom));
      root.debugMountInto(RenderScene());
      _walk(root);
      await Future<void>.delayed(Duration.zero); // onLoad completes
      _walk(root, 9);
      expect(custom.frames, 10);
    });

    test('a tree pre-passed from a tick leaves the tree order alone', () async {
      final geometry = _FakeGeometry();
      final material = _FakeMaterial();
      final detached = Node(name: 'detached')
        ..add(_meshNode('d0', geometry, material));
      final a = _meshNode('a', geometry, material);
      final b = Node(name: 'b')..addComponent(_NestedWalk(detached));
      final c = _meshNode('c', geometry, material);
      final root = Node(name: 'root')..addAll([a, b, c]);
      root.debugMountInto(RenderScene());
      for (final skipping in [false, true]) {
        Node.debugPrePassSkipping = skipping;
        _walk(root);
        await Future<void>.delayed(Duration.zero); // onLoad completes
        _walk(root, 2);
        expect(
          [root.treeIndex, a.treeIndex, b.treeIndex, c.treeIndex],
          [0, 1, 2, 3],
          reason: 'skipping $skipping',
        );
        expect(
          [detached.treeIndex, detached.children.single.treeIndex],
          [0, 1],
        );
      }
    });

    test('an equal highlight color replaces the vector held', () {
      final node = _meshNode('n', _FakeGeometry(), _FakeMaterial());
      final root = Node(name: 'root')..add(node);
      final scene = RenderScene();
      root.debugMountInto(scene);
      node.highlightColor = Vector4(1, 0, 0, 1);
      _walk(root, 3);
      final next = Vector4(1, 0, 0, 1);
      node.highlightColor = next;
      next.setValues(0, 1, 0, 1);
      _walk(root, 2);
      expect(node.highlightColor, same(next));
      expect(_itemOf(scene, node).highlightColor, Vector4(0, 1, 0, 1));
    });

    test('an equal highlight color edited in place after it settled', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final node = _meshNode('n', _FakeGeometry(), materials[0]);
        final root = Node(name: 'root')..add(node);
        final scene = RenderScene();
        root.debugMountInto(scene);
        node.highlightColor = Vector4(1, 0, 0, 1);
        _walk(root, 3);
        final next = Vector4(1, 0, 0, 1);
        node.highlightColor = next;
        _walk(root, 3);
        next.setValues(0, 1, 0, 1);
        _walk(root);
        expect(_itemOf(scene, node).highlightColor, Vector4(0, 1, 0, 1));
        return _snapshot(scene, materials);
      });
    });

    test('a subtree hidden for a capture shows again', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final geometry = _FakeGeometry();
        final leaf = _meshNode('leaf', geometry, materials[0]);
        final group = Node(name: 'group')..add(leaf);
        final root = Node(name: 'root')
          ..addAll([group, _meshNode('other', geometry, materials[0])]);
        final scene = RenderScene();
        root.debugMountInto(scene);
        _walk(root, 3);
        // Hidden only while the capture syncs, with no walk in between.
        group.visible = false;
        root.syncRenderItems();
        expect(_itemOf(scene, leaf).visible, isFalse);
        group.visible = true;
        _walk(root);
        expect(_itemOf(scene, leaf).visible, isTrue);
        return _snapshot(scene, materials);
      });
    });

    test('a tree pre-passed before it mounts refreshes its new items', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final leaf = _meshNode('leaf', _FakeGeometry(), materials[0])
          ..localTransform = Matrix4.translationValues(6, 0, 0);
        final root = Node(name: 'root')..add(leaf);
        // Walked while unmounted: no items yet, so everything settles.
        _walk(root, 3);
        final scene = RenderScene();
        root.debugMountInto(scene);
        _walk(root);
        expect(_itemOf(scene, leaf).worldTransform.getTranslation().x, 6);
        return _snapshot(scene, materials);
      });
    });
  });

  // Scripts run with skipping on and off, which must end in the same state.
  group('equivalence of scripted edits', () {
    test('a highlight color edited in place', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final node = _meshNode('n', _FakeGeometry(), materials[0]);
        final root = Node(name: 'root')..add(node);
        final scene = RenderScene();
        root.debugMountInto(scene);
        node.highlightColor = Vector4(1, 0, 0, 1);
        _walk(root, 3);
        node.highlightColor!.setValues(0, 1, 0, 1);
        _walk(root);
        return _snapshot(scene, materials);
      });
    });

    test('a shared mesh edited before and after it is watched', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial(), _FakeMaterial()];
        final geometry = _FakeGeometry();
        final mesh = Mesh(geometry, materials[0]);
        final a = Node(name: 'a', mesh: mesh);
        final b = Node(name: 'b', mesh: mesh);
        final root = Node(name: 'root')..addAll([a, b]);
        final scene = RenderScene();
        root.debugMountInto(scene);
        final out = <String>[];
        _walk(root);
        mesh.primitives.add(MeshPrimitive(geometry, materials[1]));
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        _walk(root, 3);
        mesh.primitives.removeAt(0);
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        _walk(root, 3);
        mesh.primitives[0] = MeshPrimitive(geometry, materials[0]);
        _walk(root);
        return out..addAll(_snapshot(scene, materials));
      });
    });

    test('a hidden node keeps up with its unwatched mesh', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial(), _FakeMaterial()];
        final geometry = _FakeGeometry();
        final node = _meshNode('n', geometry, materials[0])..visible = false;
        final group = Node(name: 'group')..add(node);
        final root = Node(name: 'root')..add(group);
        final scene = RenderScene();
        root.debugMountInto(scene);
        _walk(root, 3);
        node.mesh!.primitives.add(MeshPrimitive(geometry, materials[1]));
        node.mesh!.primitives.first.material = materials[1];
        _walk(root, 2);
        final out = _snapshot(scene, materials);
        node.visible = true;
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        group.visible = false;
        _walk(root, 2);
        // A mesh swap that keeps the items shows them at once; the next
        // walk must hide them again under the hidden ancestor.
        node.mesh = Mesh.primitives(
          primitives: [
            MeshPrimitive(geometry, materials[0]),
            MeshPrimitive(geometry, materials[0]),
          ],
        );
        _walk(root);
        return out..addAll(_snapshot(scene, materials));
      });
    });

    test('a subtree moved between two roots and back', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial(), _FakeMaterial()];
        final geometry = _FakeGeometry();
        final leaf = _meshNode('leaf', geometry, materials[0]);
        final sub = Node(name: 'sub')
          ..localTransform = Matrix4.translationValues(1, 0, 0)
          ..add(leaf);
        final rootA = Node(name: 'rootA')
          ..addAll([_meshNode('a0', geometry, materials[0]), sub]);
        final rootB = Node(name: 'rootB')
          ..localTransform = Matrix4.translationValues(0, 5, 0)
          ..add(_meshNode('b0', geometry, materials[0]));
        final sceneA = RenderScene();
        final sceneB = RenderScene();
        rootA.debugMountInto(sceneA);
        rootB.debugMountInto(sceneB);
        final out = <String>[];
        void frame() {
          rootA.scenePrePass(_frame);
          rootB.scenePrePass(_frame);
          out
            ..addAll(_snapshot(sceneA, materials))
            ..addAll(_snapshot(sceneB, materials));
        }

        for (var i = 0; i < 3; i++) {
          frame();
        }
        // A shared-object change the first scene never walks for.
        leaf.mesh!.primitives.single.material = materials[1];
        sub.detach();
        rootB.add(sub);
        frame();
        frame();
        sub.detach();
        rootA.children.insert(0, Node(name: 'pad'));
        rootA.add(sub);
        frame();
        frame();
        return out;
      });
    });

    test('children reordered in place', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final geometry = _FakeGeometry();
        final root = Node(name: 'root');
        for (var i = 0; i < 4; i++) {
          final group = Node(name: 'g$i');
          for (var j = 0; j <= i; j++) {
            group.add(_meshNode('g${i}n$j', geometry, materials[0]));
          }
          root.add(group);
        }
        final scene = RenderScene();
        root.debugMountInto(scene);
        _walk(root, 3);
        final out = <String>[];
        // Swap two subtrees of different sizes, then two of the same size
        // inside one group.
        final first = root.children[0];
        root.children[0] = root.children[3];
        root.children[3] = first;
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        _walk(root, 2);
        final group = root.children[0];
        final child = group.children[1];
        group.children[1] = group.children[2];
        group.children[2] = child;
        _walk(root);
        return out..addAll(_snapshot(scene, materials));
      });
    });

    test('a primitive whose reader left, then read by another node', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final geometry = _FakeGeometry();
        final primitive = MeshPrimitive(geometry, materials[0]);
        Node reader(String name) => Node(
          name: name,
          mesh: Mesh.primitives(primitives: [primitive]),
        );
        final a = reader('a');
        final b = reader('b');
        final c = reader('c');
        final root = Node(name: 'root')..add(a);
        final scene = RenderScene();
        root.debugMountInto(scene);
        final out = <String>[];
        _walk(root, 3);
        root.remove(a);
        root.add(b);
        _walk(root, 3);
        primitive.visible = false;
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        // The list edit leaves b as the stale reader of the old primitive.
        b.mesh!.primitives[0] = MeshPrimitive(geometry, materials[0]);
        root.add(c);
        _walk(root);
        primitive.visible = true;
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        // Clones own their primitives.
        final clone = c.clone()..name = 'clone';
        root.add(clone);
        _walk(root, 3);
        clone.mesh!.primitives.single.visible = false;
        _walk(root);
        return out..addAll(_snapshot(scene, materials));
      });
    });

    test('another root pre-passed from inside a tick', () async {
      Future<List<String>> script() async {
        final materials = [_FakeMaterial(), _FakeMaterial()];
        final geometry = _FakeGeometry();
        final other = Node(name: 'other');
        for (var i = 0; i < 3; i++) {
          other.add(_meshNode('o$i', geometry, materials[0]));
        }
        final nested = _NestedWalk(other);
        final late1 = _meshNode('late1', geometry, materials[0]);
        final root = Node(name: 'root')
          ..addAll([
            _meshNode('early', geometry, materials[0]),
            Node(name: 'ticker')..addComponent(nested),
            Node(name: 'lateGroup')
              ..addAll([late1, _meshNode('late2', geometry, materials[0])]),
          ]);
        final scene = RenderScene();
        final otherScene = RenderScene();
        root.debugMountInto(scene);
        other.debugMountInto(otherScene);
        _walk(root);
        await Future<void>.delayed(Duration.zero); // onLoad completes
        _walk(root, 4);
        final out = <String>[];
        // A shared-object change and a move, made from the tick just before
        // the nested walk, which both trees must see this frame.
        nested.before = () {
          late1.mesh!.primitives.single.material = materials[1];
          other.children[1].localTransform = Matrix4.translationValues(3, 0, 0);
          late1.parent!.localTransform = Matrix4.translationValues(0, 4, 0);
        };
        for (var i = 0; i < 3; i++) {
          _walk(root);
          out
            ..addAll(_snapshot(scene, materials))
            ..addAll(_snapshot(otherScene, materials));
        }
        return out;
      }

      Node.debugPrePassSkipping = false;
      final full = await script();
      Node.debugPrePassSkipping = true;
      expect(await script(), full);
    });

    test('syncRenderItems between skipped walks', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial(), _FakeMaterial()];
        final geometry = _FakeGeometry();
        final a = _meshNode('a', geometry, materials[0]);
        final b = _meshNode('b', geometry, materials[0]);
        final group = Node(name: 'group')..addAll([a, b]);
        final root = Node(name: 'root')..add(group);
        final scene = RenderScene();
        root.debugMountInto(scene);
        _walk(root, 3);
        final out = <String>[];
        a.localTransform = Matrix4.translationValues(2, 0, 0);
        b.mesh!.primitives.single.material = materials[1];
        group.visible = false;
        root.syncRenderItems();
        out.addAll(_snapshot(scene, materials));
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        group.visible = true;
        root.syncRenderItems();
        _walk(root);
        out.addAll(_snapshot(scene, materials));
        _walk(root);
        return out..addAll(_snapshot(scene, materials));
      });
    });

    test('a tree settled before it joins a mounted one', () {
      _expectEquivalent(() {
        final materials = [_FakeMaterial()];
        final leaf = _meshNode('leaf', _FakeGeometry(), materials[0])
          ..localTransform = Matrix4.translationValues(6, 0, 0);
        final sub = Node(name: 'sub')..add(leaf);
        // Walked while detached: no items yet, so everything settles.
        _walk(sub, 3);
        final root = Node(name: 'root');
        final scene = RenderScene();
        root.debugMountInto(scene);
        _walk(root, 3);
        root.add(sub);
        _walk(root);
        return _snapshot(scene, materials);
      });
    });
  });

  group('debug builds re-read what the walk skips', () {
    test('an in-place transform edit of a settled node still throws', () {
      for (final skipping in [false, true]) {
        Node.debugPrePassSkipping = skipping;
        final leaf = _meshNode('leaf', _FakeGeometry(), _FakeMaterial());
        final root = Node(name: 'root')..add(leaf);
        root.debugMountInto(RenderScene());
        _walk(root, 3);
        leaf.localTransform.setTranslationRaw(1, 0, 0);
        expect(() => _walk(root), throwsStateError, reason: '$skipping');
      }
    });

    test('a draws-nothing change its material did not declare throws', () {
      final material = _FakeMaterial();
      final leaf = _meshNode('leaf', _FakeGeometry(), material);
      final root = Node(name: 'root')..add(Node(name: 'group')..add(leaf));
      root.debugMountInto(RenderScene());
      _walk(root, 3);
      expect(_visitsOf(root), 0);
      material.hidden = true;
      expect(() => _walk(root), throwsStateError);
    });
  });

  // The random edits of the groups above, plus state they leave out.
  group('equivalence with every input', () {
    for (var seed = 1; seed <= 24; seed++) {
      test('seed $seed', () async {
        await _equivalence(
          seed,
          frames: 120,
          listEdits: true,
          shared: true,
          extras: true,
        );
      });
    }
  });
}

RenderItem _itemOf(RenderScene scene, Node node) =>
    scene.items.firstWhere((i) => identical(i.sourceNode, node));

void _walk(Node root, [int times = 1]) {
  for (var i = 0; i < times; i++) {
    root.scenePrePass(_frame);
  }
}

/// Every item's pre-pass state, by owning node name.
List<String> _snapshot(RenderScene scene, List<Material> materials) {
  final lines = <String>[];
  for (final item in scene.items) {
    final node = item.sourceNode as Node;
    lines.add(
      '${node.name} #${node.treeIndex} vis=${item.visible} '
      'pvis=${item.primitiveVisible} layers=${item.layers} '
      'order=${item.renderOrder} moving=${item.isMoving} '
      'cast=${item.primitiveCastsShadow} '
      'mat=${materials.indexOf(item.material)} '
      'hl=${item.highlightColor} '
      't=${item.worldTransform.getTranslation()}',
    );
  }
  return lines..sort();
}

/// Runs [script] with skipping off and on and expects the same result.
void _expectEquivalent<T>(T Function() script) {
  Node.debugPrePassSkipping = false;
  final full = script();
  Node.debugPrePassSkipping = true;
  expect(script(), full, reason: 'skipping must match the full walk');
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
  bool extras = false,
}) async {
  final geometries = [for (var i = 0; i < 3; i++) _FakeGeometry()];
  final loading = [
    if (extras) _LoadingMaterial(),
    if (extras) _LoadingMaterial(),
  ];
  final materials = [
    for (var i = 0; i < 3; i++) _FakeMaterial(),
    _VaryingMaterial(),
    ...loading,
  ];
  Node build() => _village(4, 3, geometries[0], materials[0]);
  final copies = [_Copy(build()), _Copy(build())];
  final rng = math.Random(seed);
  var nextName = 0;
  final visits = [0, 0];

  void edit() {
    var kind = rng.nextInt(extras ? 38 : (shared ? 27 : (listEdits ? 24 : 19)));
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
        // State and paths the edits above leave out.
        case 27:
          node.receivesShadows = pick.isEven;
        case 28:
          node.position = Vector3(0, pick % 5 - 2.0, 0);
        case 29:
          // An equal vector replaces the one held, and is edited later.
          node.highlightColor = node.highlightColor?.clone();
        case 30:
          node.highlightColor?.x = pick % 2 * 1.0;
        case 31:
          node.mutateLocalTransform(
            (m) => m.setTranslationRaw(0, 0, pick % 3 * 1.0),
          );
        case 32:
          final parent = node.parent;
          if (parent != null) {
            node.globalTransform = Matrix4.translationValues(
              pick % 4 * 1.0,
              1,
              0,
            );
          }
        case 33:
          // Hidden for a capture and shown again, with no walk in between.
          final was = node.visible;
          node.visible = !was;
          copy.root.syncRenderItems();
          node.visible = was;
        case 34:
          if (pick % 6 == 0) {
            node.add(
              _PerFrameNode(
                name: 'custom$nextName',
                mesh: Mesh(geometries[pick % geometries.length], materials[0]),
              ),
            );
          }
        case 35:
          final drifter = node.getComponent<_Drifter>();
          if (drifter != null) node.removeComponent(drifter);
        case 36:
          if (node.mesh == null) {
            node.mesh = Mesh(
              geometries[pick % geometries.length],
              materials[pick % materials.length],
            );
          } else if (pick % 4 == 0) {
            node.mesh = null;
          }
        case 37:
          if (pick % 4 == 0) {
            node.addComponent(
              MeshComponent(
                Mesh(
                  geometries[pick % geometries.length],
                  materials[pick % materials.length],
                ),
              ),
            );
          }
      }
    }
    if (kind == 12 || kind == 34) nextName++;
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
      final m = materials[3];
      m.hidden = !m.hidden;
    }
    // A load lands once, for good.
    for (final material in loading) {
      if (rng.nextInt(40) == 0) material.hidden = false;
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
  final out = <String>[
    for (final n in nodes)
      '${n.name} tree=${n.treeIndex}'
          '${n is _PerFrameNode ? ' frames=${n.frames}' : ''}',
  ];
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
        item.receivesShadows,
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
