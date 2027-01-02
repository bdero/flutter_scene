import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/canvas/canvas_layer.dart';
import 'package:scene_3d/src/canvas/debug_draw_2d.dart';
import 'package:scene_3d/src/canvas/node_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_3d/src/material/physically_based_material.dart'
    show AlphaMode;
import 'package:scene_3d/src/node.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

/// The range effective z is clamped to, 16 bits signed.
const int kCanvasMinZ = -32768;

/// See [kCanvasMinZ].
const int kCanvasMaxZ = 32767;

/// One drawable's place in its layer's draw order.
@internal
final class CanvasOrderEntry {
  late CanvasDrawable drawable;

  /// Effective z, the primary key.
  int z = 0;

  /// Tree order (with y-sorted children and sort groups applied), the tie
  /// break.
  int order = 0;

  /// The modulate the node and its ancestors multiply in.
  final Vector4 modulate = Vector4.zero();
}

/// A canvas layer's draw order, rebuilt by walking its subtree.
///
/// Content sorts by effective z across the whole layer, then by tree order.
/// A y-sorting node orders its child subtrees by world y, larger first. A
/// sort group's subtree sorts on its own and takes its place as one block.
/// Invisible subtrees and nested layers are skipped.
/// The sort starts from last frame's order and insertion-sorts what moved,
/// since the order barely changes frame to frame.
@internal
final class CanvasOrder {
  final List<CanvasOrderEntry> _pool = [];
  int _count = 0;
  int _counter = 0;

  /// The entries in draw order after [collect].
  final List<CanvasOrderEntry> sorted = [];

  // Child lists for y-sorting nodes, one per depth, reused across frames.
  final List<List<Node>> _childScratch = [];

  // Entries placed by last frame's rank, and the ones that had none.
  final List<CanvasOrderEntry?> _byRank = [];
  final List<CanvasOrderEntry> _unranked = [];

  /// Walks [root]'s subtree into [sorted].
  void collect(Node root) {
    _count = 0;
    _counter = 0;
    _visit(root, 0, 1, 1, 1, 1, 0, isRoot: true);
    // Start from last frame's order, newcomers last.
    final previous = sorted.length;
    _byRank
      ..clear()
      ..length = previous;
    _unranked.clear();
    for (var i = 0; i < _count; i++) {
      final entry = _pool[i];
      final rank = entry.drawable.canvasRank;
      if (rank >= 0 && rank < previous && _byRank[rank] == null) {
        _byRank[rank] = entry;
      } else {
        _unranked.add(entry);
      }
    }
    sorted.clear();
    for (final entry in _byRank) {
      if (entry != null) sorted.add(entry);
    }
    sorted.addAll(_unranked);
    _byRank.clear();
    _unranked.clear();
    _settle();
    for (var i = 0; i < sorted.length; i++) {
      sorted[i].drawable.canvasRank = i;
    }
  }

  // Insertion-sorts [sorted], falling back to a full sort when too much
  // moved for that to pay. No two entries share an order, so the full sort
  // need not be stable.
  void _settle() {
    final limit = 16 * sorted.length + 64;
    var shifts = 0;
    for (var i = 1; i < sorted.length; i++) {
      final entry = sorted[i];
      var j = i - 1;
      while (j >= 0 && _compare(sorted[j], entry) > 0) {
        sorted[j + 1] = sorted[j];
        j--;
        if (++shifts > limit) {
          sorted[j + 1] = entry;
          sorted.sort(_compare);
          return;
        }
      }
      sorted[j + 1] = entry;
    }
  }

  // What the layer's records were last built from: each drawable in order,
  // its node's transform version and its modulate.
  final List<CanvasDrawable> _builtDrawables = [];
  final List<int> _builtVersions = [];
  final List<double> _builtModulates = [];

  /// Whether the layer's records, last built from [sorted] as it was, would
  /// come out the same: the same drawables in the same order, none of them
  /// changed, moved or tinted since.
  bool get unchangedSinceBuild {
    final count = sorted.length;
    if (count != _builtDrawables.length) return false;
    for (var i = 0; i < count; i++) {
      final entry = sorted[i];
      final drawable = entry.drawable;
      if (!identical(drawable, _builtDrawables[i]) ||
          drawable.node.worldTransformVersion != _builtVersions[i] ||
          drawable.recordsChanged) {
        return false;
      }
      final m = entry.modulate;
      final o = i * 4;
      if (m.x != _builtModulates[o] ||
          m.y != _builtModulates[o + 1] ||
          m.z != _builtModulates[o + 2] ||
          m.w != _builtModulates[o + 3]) {
        return false;
      }
    }
    return true;
  }

  /// The positions in [sorted] whose drawable changed, moved or was tinted
  /// since the last build, when the drawables and their order are the same;
  /// null when they are not, or nothing was built.
  List<int>? changedSinceBuild() {
    final count = sorted.length;
    if (count == 0 || count != _builtDrawables.length) return null;
    final changed = <int>[];
    for (var i = 0; i < count; i++) {
      final entry = sorted[i];
      final drawable = entry.drawable;
      if (!identical(drawable, _builtDrawables[i])) return null;
      final m = entry.modulate;
      final o = i * 4;
      if (drawable.node.worldTransformVersion != _builtVersions[i] ||
          drawable.recordsChanged ||
          m.x != _builtModulates[o] ||
          m.y != _builtModulates[o + 1] ||
          m.z != _builtModulates[o + 2] ||
          m.w != _builtModulates[o + 3]) {
        changed.add(i);
      }
    }
    return changed;
  }

  /// Records [sorted] as what the layer's records were just built from.
  void markBuilt() {
    _builtDrawables.clear();
    _builtVersions.clear();
    _builtModulates.clear();
    for (final entry in sorted) {
      _builtDrawables.add(entry.drawable);
      _builtVersions.add(entry.drawable.node.worldTransformVersion);
      final m = entry.modulate;
      _builtModulates
        ..add(m.x)
        ..add(m.y)
        ..add(m.z)
        ..add(m.w);
    }
  }

  /// Records the entries at [positions] in [sorted] as rebuilt, the rest
  /// unchanged since the last build.
  void markRebuilt(List<int> positions) {
    for (final i in positions) {
      final entry = sorted[i];
      _builtVersions[i] = entry.drawable.node.worldTransformVersion;
      final m = entry.modulate;
      final o = i * 4;
      _builtModulates[o] = m.x;
      _builtModulates[o + 1] = m.y;
      _builtModulates[o + 2] = m.z;
      _builtModulates[o + 3] = m.w;
    }
  }

  /// Forgets the last build, so the next records rebuild.
  void invalidateBuild() => _builtDrawables.clear();

  static int _compare(CanvasOrderEntry a, CanvasOrderEntry b) =>
      a.z != b.z ? a.z.compareTo(b.z) : a.order.compareTo(b.order);

  void _visit(
    Node node,
    int parentZ,
    double r,
    double g,
    double b,
    double a,
    int depth, {
    bool isRoot = false,
  }) {
    if (!node.visible) return;
    if (!isRoot && node.canvasLayer != null) return;
    var z = parentZ;
    if (node is Node2D) {
      z = (node.zAsRelative ? parentZ + node.zIndex : node.zIndex).clamp(
        kCanvasMinZ,
        kCanvasMaxZ,
      );
      final m = node.modulate;
      r *= m.x;
      g *= m.y;
      b *= m.z;
      a *= m.w;
    }
    if (isRoot || node is! Node2D || !node.sortGroup) {
      _visitContents(node, z, r, g, b, a, depth);
      return;
    }
    // A sort group sorts its subtree on its own, then takes one place.
    final start = _count;
    _visitContents(node, z, r, g, b, a, depth);
    _sortRange(start, _count);
    for (var i = start; i < _count; i++) {
      _pool[i]
        ..z = z
        ..order = _counter++;
    }
  }

  void _visitContents(
    Node node,
    int z,
    double r,
    double g,
    double b,
    double a,
    int depth,
  ) {
    final drawables = node.canvasDrawables;
    for (var i = 0; i < drawables.length; i++) {
      final drawable = drawables[i];
      if (!drawable.isMounted) continue;
      final entry = _next()
        ..drawable = drawable
        ..z = z
        ..order = _counter++;
      entry.modulate.setValues(r, g, b, a);
    }
    final children = node.children;
    if (children.isEmpty) return;
    if (node is Node2D && node.ySort) {
      while (_childScratch.length <= depth) {
        _childScratch.add(<Node>[]);
      }
      final ordered = _childScratch[depth]
        ..clear()
        ..addAll(children);
      _sortByY(ordered);
      for (var i = 0; i < ordered.length; i++) {
        _visit(ordered[i], z, r, g, b, a, depth + 1);
      }
      ordered.clear();
      return;
    }
    for (var i = 0; i < children.length; i++) {
      _visit(children[i], z, r, g, b, a, depth + 1);
    }
  }

  CanvasOrderEntry _next() {
    if (_count == _pool.length) _pool.add(CanvasOrderEntry());
    return _pool[_count++];
  }

  // Insertion sort, stable, over a sort group's entries.
  void _sortRange(int start, int end) {
    for (var i = start + 1; i < end; i++) {
      final entry = _pool[i];
      var j = i - 1;
      while (j >= start && _compare(_pool[j], entry) > 0) {
        _pool[j + 1] = _pool[j];
        j--;
      }
      _pool[j + 1] = entry;
    }
  }

  // Larger world y first (farther up the screen draws behind), tree order
  // among equals. Insertion sort keeps equal keys in tree order.
  static void _sortByY(List<Node> nodes) {
    for (var i = 1; i < nodes.length; i++) {
      final node = nodes[i];
      final y = _sortY(node);
      var j = i - 1;
      while (j >= 0 && _sortY(nodes[j]) < y) {
        nodes[j + 1] = nodes[j];
        j--;
      }
      nodes[j + 1] = node;
    }
  }

  static double _sortY(Node node) {
    final y = node.globalTransform.storage[13];
    return node is Node2D ? y + node.ySortOrigin.y : y;
  }
}

/// The 2D content of a render scene: its drawables, layers and 2D cameras,
/// registered as they mount.
@internal
final class CanvasRegistry {
  /// The mounted drawables.
  final Set<CanvasDrawable> drawables = {};

  /// The mounted layers, in mount order.
  final List<CanvasLayer> layers = [];

  /// The mounted 2D cameras, in mount order.
  final List<Camera2D> cameras = [];

  /// The implicit layer 0's records, for content under no [CanvasLayer].
  final QuadRecordList implicitRecords = QuadRecordList();

  /// The implicit layer's order.
  final CanvasOrder implicitOrder = CanvasOrder();

  /// Whether there is any 2D content to draw, debug drawing included.
  bool get isEmpty => drawables.isEmpty && DebugDraw2D.isEmpty;

  int _frame = 0;

  /// Whether layers keep where their records stood last frame, for motion
  /// vectors.
  bool trackMotion = false;

  /// Starts a frame: each layer builds its records the first time a pass
  /// asks for them and reuses them for every other pass and view. Outside
  /// frames records rebuild on every ask.
  void beginFrame() => _frame++;

  /// Whether some drawable draws in an overlay layer, or there is debug
  /// drawing.
  bool get hasOverlayContent =>
      !DebugDraw2D.isEmpty ||
      _hasContent(
        (layer) => layer == null || layer.space == CanvasSpace.overlay,
      );

  /// Whether some drawable draws in a cut out world layer that casts
  /// shadows.
  bool get hasShadowCasters => _hasContent(
    (layer) =>
        layer != null &&
        layer.space == CanvasSpace.world &&
        layer.alphaMode != AlphaMode.blend &&
        layer.castsShadow,
  );

  /// Whether some drawable draws in a world layer of the given color
  /// contract, and when [cutout] is given, one that is cut out (see
  /// [CanvasLayer.alphaMode]) or one that blends.
  bool hasWorldContent({required bool sceneReferred, bool? cutout}) =>
      _hasContent(
        (layer) =>
            layer != null &&
            layer.space == CanvasSpace.world &&
            layer.sceneReferred == sceneReferred &&
            (cutout == null || (layer.alphaMode != AlphaMode.blend) == cutout),
      );

  // Whether some drawable's nearest layer (null for the implicit one)
  // passes [test], skipping layers that are unmounted or hidden.
  bool _hasContent(bool Function(CanvasLayer? layer) test) {
    for (final drawable in drawables) {
      Node? node = drawable.node;
      CanvasLayer? layer;
      while (node != null) {
        final found = node.canvasLayer;
        if (found != null) {
          layer = found;
          break;
        }
        node = node.parent;
      }
      if (layer != null &&
          (!layer.isMounted || !layer.node.internalEffectiveVisible)) {
        continue;
      }
      if (test(layer)) return true;
    }
    return false;
  }

  /// The camera layers without their own are viewed through.
  Camera2D? get currentCamera {
    for (final camera in cameras) {
      if (camera.current) return camera;
    }
    return null;
  }

  final List<CanvasLayerView> _views = [];
  final List<CanvasLayerView> _viewPool = [];
  final List<CanvasLayer> _sortedLayers = [];

  /// The layers to draw, lowest first: by [CanvasLayer.layer], the implicit
  /// layer first among layer 0s, then mount order. Hidden and unmounted
  /// layers are left out. The list and its entries are reused by the next
  /// call.
  List<CanvasLayerView> layersInDrawOrder() {
    _views.clear();
    var used = 0;
    CanvasLayerView next() {
      if (used == _viewPool.length) _viewPool.add(CanvasLayerView._());
      return _viewPool[used++]..debug = false;
    }

    final current = currentCamera;
    final layers = _sortedLayers
      ..clear()
      ..addAll(this.layers);
    // Stable by layer index, keeping mount order among equals.
    for (var i = 1; i < layers.length; i++) {
      final layer = layers[i];
      var j = i - 1;
      while (j >= 0 && layers[j].layer > layer.layer) {
        layers[j + 1] = layers[j];
        j--;
      }
      layers[j + 1] = layer;
    }
    final root = hasImplicitContent ? _sceneRoot() : null;
    var implicitAdded = root == null;
    void addImplicit() {
      implicitAdded = true;
      _views.add(
        next()
          ..root = root!
          ..layer = null
          ..records = implicitRecords
          ..order = implicitOrder
          ..followFactor = 1
          ..camera = current
          ..space = CanvasSpace.overlay
          ..sceneReferred = false
          ..depthTest = false
          ..alphaCutoff = null
          ..billboard = CanvasBillboard.none
          ..castsShadow = false
          ..trackMotion = trackMotion
          ..frame = _frame,
      );
    }

    for (final layer in layers) {
      if (!implicitAdded && layer.layer >= 0) addImplicit();
      if (!layer.isMounted || !layer.node.internalEffectiveVisible) continue;
      _views.add(
        next()
          ..root = layer.node
          ..layer = layer
          ..records = layer.records
          ..order = layer.order
          ..followFactor = layer.followFactor
          ..camera = layer.camera ?? current
          ..space = layer.space
          ..sceneReferred =
              layer.space == CanvasSpace.world && layer.sceneReferred
          ..depthTest = layer.space == CanvasSpace.world && layer.depthTest
          ..alphaCutoff = layer.space != CanvasSpace.world
              ? null
              : switch (layer.alphaMode) {
                  AlphaMode.blend => null,
                  // TODO(canvas-alpha-hash): hashed coverage for canvas
                  // layers. Until then it cuts out like a mask.
                  AlphaMode.mask || AlphaMode.hash => layer.alphaCutoff,
                  AlphaMode.opaque => 0.0,
                }
          ..billboard = layer.space == CanvasSpace.world
              ? layer.billboard
              : CanvasBillboard.none
          ..castsShadow =
              layer.space == CanvasSpace.world &&
              layer.alphaMode != AlphaMode.blend &&
              layer.castsShadow
          ..trackMotion = trackMotion
          ..frame = _frame,
      );
    }
    if (!implicitAdded) addImplicit();
    // Debug drawing over everything, in the implicit layer's space.
    if (!DebugDraw2D.isEmpty) {
      _views.add(
        next()
          ..layer = null
          ..debug = true
          ..records = DebugDraw2D.records
          ..followFactor = 1
          ..camera = current
          ..space = CanvasSpace.overlay
          ..sceneReferred = false
          ..depthTest = false
          ..alphaCutoff = null
          ..billboard = CanvasBillboard.none
          ..castsShadow = false
          ..trackMotion = false
          ..frame = _frame,
      );
    }
    layers.clear();
    return _views;
  }

  final List<CanvasLayerView> _world = [];
  final List<double> _worldDepths = [];

  /// The world layers of one color contract to draw for an eye at [eye]
  /// looking along [forward], cut out ones when [cutout] is set and blended
  /// ones otherwise, in draw order: by [CanvasLayer.layer], then farthest
  /// first by their node's depth along [forward], then mount order. The list
  /// is reused by the next call. Its views come [from] a list
  /// [layersInDrawOrder] returned, by default a new one, which reuses them.
  List<CanvasLayerView> worldLayersInDrawOrder({
    required bool sceneReferred,
    bool cutout = false,
    required Vector3 eye,
    required Vector3 forward,
    List<CanvasLayerView>? from,
  }) {
    final world = _world..clear();
    final depths = _worldDepths..clear();
    for (final view in from ?? layersInDrawOrder()) {
      if (view.space != CanvasSpace.world ||
          view.sceneReferred != sceneReferred ||
          (view.alphaCutoff != null) != cutout) {
        continue;
      }
      final m = view.root.globalTransform.storage;
      final depth =
          (m[12] - eye.x) * forward.x +
          (m[13] - eye.y) * forward.y +
          (m[14] - eye.z) * forward.z;
      // Already in layer order; insert after every view drawn before it.
      var i = world.length;
      while (i > 0 &&
          world[i - 1].layer!.layer == view.layer!.layer &&
          depths[i - 1] < depth) {
        i--;
      }
      world.insert(i, view);
      depths.insert(i, depth);
    }
    return world;
  }

  Node? _sceneRoot() {
    for (final drawable in drawables) {
      Node node = drawable.node;
      while (node.parent != null) {
        node = node.parent!;
      }
      return node;
    }
    return null;
  }

  /// Whether some drawable has no [CanvasLayer] above it.
  bool get hasImplicitContent {
    for (final drawable in drawables) {
      Node? node = drawable.node;
      var layered = false;
      while (node != null) {
        if (node.canvasLayer != null) {
          layered = true;
          break;
        }
        node = node.parent;
      }
      if (!layered) return true;
    }
    return false;
  }
}

/// One canvas layer as it draws: the subtree walked, the layer (null for the
/// implicit one), its records and order, and how it is viewed.
@internal
final class CanvasLayerView {
  CanvasLayerView._();

  /// The subtree whose 2D content draws in this layer.
  late Node root;

  /// The layer, or null for the implicit layer under no [CanvasLayer].
  CanvasLayer? layer;

  /// The node whose transform moves the whole layer, null for the implicit
  /// layer at the world's origin.
  Node? get layerRoot => layer?.node;

  /// The layer's records, rebuilt as it draws.
  late QuadRecordList records;

  /// Whether this is the debug drawing over every layer ([DebugDraw2D]),
  /// whose records are drawn directly rather than collected.
  bool debug = false;

  /// The layer's draw order.
  late CanvasOrder order;

  /// How far the layer follows [camera].
  double followFactor = 1;

  /// The camera the layer is viewed through, or null for the default view.
  Camera2D? camera;

  /// Where the layer draws.
  CanvasSpace space = CanvasSpace.overlay;

  /// Whether a world layer's colors are scene-referred.
  bool sceneReferred = false;

  /// Whether a world layer is depth tested against the 3D content.
  bool depthTest = false;

  /// The alpha below which a cut out world layer discards a sample, or null
  /// for a layer that blends.
  double? alphaCutoff;

  /// How a world layer turns toward the camera.
  CanvasBillboard billboard = CanvasBillboard.none;

  /// Whether a cut out world layer casts shadows.
  bool castsShadow = false;

  /// The canvas frame the view was made in, or 0 outside frames.
  int frame = 0;

  /// Whether collecting records also keeps where they stood last frame.
  bool trackMotion = false;

  static final Matrix4 _toLayer = Matrix4.zero();
  static final Matrix4 _layerInverse = Matrix4.zero();

  /// Walks the layer's order and rebuilds [records] from its drawables,
  /// relative to the layer's node, unless they were built this frame or
  /// nothing in them changed since.
  void collectRecords() {
    if (debug) return;
    if (frame != 0 && this.records.builtFrame == frame) return;
    final sorted = (order..collect(root)).sorted;
    if (order.unchangedSinceBuild && !this.records.isEmpty) {
      this.records
        ..builtFrame = frame
        ..motionStationary = true
        ..refreshGradients();
      return;
    }
    if (!this.records.isEmpty && _rewriteChanged(sorted)) return;
    final records = this.records..reset();
    records.builtFrame = frame;
    _entryStarts.clear();
    if (sorted.isEmpty) {
      order.markBuilt();
      return;
    }
    // Records are relative to the layer's node, so its transform applies
    // once in the view.
    final layerRoot = this.layerRoot;
    if (layerRoot == null) {
      _layerInverse.setIdentity();
    } else {
      _layerInverse.copyInverse(layerRoot.globalTransform);
    }
    for (final entry in sorted) {
      _toLayer
        ..setFrom(_layerInverse)
        ..multiply(entry.drawable.node.globalTransform);
      final start = records.slotCount;
      _entryStarts.add(start);
      entry.drawable
        ..writeRecords(records, _toLayer, entry.modulate)
        ..recordsWritten();
      if (trackMotion) _keepMotion(entry.drawable, start, records.slotCount);
    }
    records
      ..motionStationary = !trackMotion
      ..refreshGradients();
    order.markBuilt();
  }

  // Where each drawable's records started at the last full build.
  final List<int> _entryStarts = [];
  // Lists the changed drawables write into before they replace theirs.
  static final List<QuadRecordList> _scratch = [];

  // Rewrites in place the records of the drawables that changed since the
  // last build, when they are few and each writes the same slots in runs of
  // the same state; otherwise leaves the records for a full rebuild.
  bool _rewriteChanged(List<CanvasOrderEntry> sorted) {
    final changed = order.changedSinceBuild();
    if (changed == null ||
        changed.isEmpty ||
        changed.length * 4 > sorted.length ||
        _entryStarts.length != sorted.length) {
      return false;
    }
    final records = this.records;
    final layerRoot = this.layerRoot;
    if (layerRoot == null) {
      _layerInverse.setIdentity();
    } else {
      _layerInverse.copyInverse(layerRoot.globalTransform);
    }
    final n = sorted.length;
    while (_scratch.length < changed.length) {
      _scratch.add(QuadRecordList());
    }
    // Each changed drawable writes once, into a list of its own.
    for (var k = 0; k < changed.length; k++) {
      final i = changed[k];
      final entry = sorted[i];
      final start = _entryStarts[i];
      final end = i + 1 < n ? _entryStarts[i + 1] : records.slotCount;
      _toLayer
        ..setFrom(_layerInverse)
        ..multiply(entry.drawable.node.globalTransform);
      final scratch = _scratch[k]..reset();
      entry.drawable
        ..writeRecords(scratch, _toLayer, entry.modulate)
        ..recordsWritten();
      if (scratch.slotCount != end - start ||
          !records.canOverwrite(start, scratch)) {
        return false;
      }
    }
    // Every change fits; write them.
    for (var k = 0; k < changed.length; k++) {
      records.overwrite(_entryStarts[changed[k]], _scratch[k]);
    }
    order.markRebuilt(changed);
    records.builtFrame = frame;
    if (trackMotion) {
      // Unchanged drawables stand still this frame; changed ones move.
      for (var i = 0; i < n; i++) {
        _toLayer
          ..setFrom(_layerInverse)
          ..multiply(sorted[i].drawable.node.globalTransform);
        _keepMotion(
          sorted[i].drawable,
          _entryStarts[i],
          i + 1 < n ? _entryStarts[i + 1] : records.slotCount,
        );
      }
    }
    records
      ..motionStationary = !trackMotion
      ..refreshGradients();
    return true;
  }

  // Fills [records]' motion for the slots [drawable] just wrote from
  // [start]: each record moved back by how its node moved within the layer
  // since last frame.
  void _keepMotion(CanvasDrawable drawable, int start, int end) {
    final records = this.records..reserveMotion();
    final m = _toLayer.storage;
    final a = m[0], b = m[1], c = m[4], d = m[5], tx = m[12], ty = m[13];
    var previous = drawable.previousToLayer;
    // The map from where things are now to where they were: last frame's
    // placement after the inverse of this one's.
    var da = 1.0, db = 0.0, dc = 0.0, dd = 1.0, dtx = 0.0, dty = 0.0;
    final det = a * d - b * c;
    if (previous != null && det != 0) {
      final ia = d / det, ib = -b / det, ic = -c / det, id = a / det;
      final itx = -(ia * tx + ic * ty), ity = -(ib * tx + id * ty);
      final pa = previous[0], pb = previous[1], pc = previous[2];
      final pd = previous[3], ptx = previous[4], pty = previous[5];
      da = pa * ia + pc * ib;
      db = pb * ia + pd * ib;
      dc = pa * ic + pc * id;
      dd = pb * ic + pd * id;
      dtx = pa * itx + pc * ity + ptx;
      dty = pb * itx + pd * ity + pty;
    }
    (drawable.previousToLayer ??= Float64List(6))
      ..[0] = a
      ..[1] = b
      ..[2] = c
      ..[3] = d
      ..[4] = tx
      ..[5] = ty;
    final data = records.data;
    final motion = records.motion;
    for (var slot = start; slot < end; slot++) {
      final o = slot * kQuadRecordFloats;
      final w = slot * QuadRecordList.motionFloats;
      final triangle = (data[o + 6].toInt() & kQuadFlagTriangle) != 0;
      final shift = triangle ? 1.0 : 0.0;
      for (var i = 0; i < 4; i += 2) {
        final x = data[o + i], y = data[o + i + 1];
        motion[w + i] = da * x + dc * y + dtx * shift;
        motion[w + i + 1] = db * x + dd * y + dty * shift;
      }
      final ox = data[o + 4], oy = data[o + 5];
      motion[w + 4] = da * ox + dc * oy + dtx;
      motion[w + 5] = db * ox + dd * oy + dty;
    }
  }
}

/// Writes into [out] the map from overlay [view]'s layer space to clip space
/// in a view [viewportSize] logical pixels large: the layer's own transform,
/// the camera's offset scaled by the follow factor, then pixels per unit and
/// zoom, y up. Given the [targetSize] in pixels the view draws into, a
/// pixel-snapping camera's center snaps (see [Camera2D.viewCenter]).
@internal
void canvasViewTransform(
  Matrix4 out,
  CanvasLayerView view,
  Size2D viewportSize, {
  Size2D? targetSize,
}) {
  final camera = view.camera;
  final ppu =
      (camera?.effectivePixelsPerUnit ?? Camera2D.defaultPixelsPerUnit) *
      (camera?.zoom ?? 1);
  final center = camera == null || !camera.isAttached
      ? null
      : camera.viewCenter(viewportSize, targetSize);
  final cx = (center?.x ?? 0) * view.followFactor;
  final cy = (center?.y ?? 0) * view.followFactor;
  final sx = 2 * ppu / viewportSize.width;
  final sy = 2 * ppu / viewportSize.height;
  // A turned camera turns every layer that follows it at all.
  final angle = view.followFactor == 0 ? 0.0 : camera?.viewRotation ?? 0.0;
  if (angle == 0) {
    out
      ..setIdentity()
      ..setEntry(0, 0, sx)
      ..setEntry(1, 1, sy)
      ..setEntry(0, 3, -cx * sx)
      ..setEntry(1, 3, -cy * sy);
  } else {
    // Scale after turning the other way about the center.
    final cos = math.cos(angle), sin = math.sin(angle);
    out
      ..setIdentity()
      ..setEntry(0, 0, sx * cos)
      ..setEntry(0, 1, sx * sin)
      ..setEntry(1, 0, -sy * sin)
      ..setEntry(1, 1, sy * cos)
      ..setEntry(0, 3, -sx * (cos * cx + sin * cy))
      ..setEntry(1, 3, -sy * (-sin * cx + cos * cy));
  }
  final layerRoot = view.layerRoot;
  if (layerRoot != null) out.multiply(layerRoot.globalTransform);
}

/// Writes into [out] the map from world [view]'s layer space to clip space
/// through [viewProjection]: [canvasLayerToWorld], then [viewProjection].
/// A billboard layer turns toward [camera].
@internal
void canvasWorldTransform(
  Matrix4 out,
  CanvasLayerView view,
  Matrix4 viewProjection, {
  required Size2D viewportSize,
  Size2D? targetSize,
  Camera? camera,
}) => _placeWorldLayer(
  out..setFrom(viewProjection),
  view,
  viewportSize,
  targetSize,
  camera,
);

/// Writes into [out] the map from world [view]'s layer space to world space:
/// the layer's own transform (turned toward [camera] for a billboard), then
/// the part of its 2D camera's offset it does not follow. The camera's
/// center is the one it shows in a view [viewportSize] logical pixels large
/// drawn into a [targetSize] pixel target (see [Camera2D.viewCenter]).
@internal
void canvasLayerToWorld(
  Matrix4 out,
  CanvasLayerView view, {
  required Size2D viewportSize,
  Size2D? targetSize,
  Camera? camera,
}) => _placeWorldLayer(
  out..setIdentity(),
  view,
  viewportSize,
  targetSize,
  camera,
);

final Matrix4 _billboarded = Matrix4.zero();

// Multiplies [view]'s layer-to-world map into [out].
void _placeWorldLayer(
  Matrix4 out,
  CanvasLayerView view,
  Size2D viewportSize,
  Size2D? targetSize,
  Camera? camera,
) {
  final camera2D = view.camera;
  final unfollowed = 1 - view.followFactor;
  if (camera2D != null && camera2D.isAttached && unfollowed != 0) {
    final center = camera2D.viewCenter(viewportSize, targetSize);
    out.translateByDouble(
      center.x * unfollowed,
      center.y * unfollowed,
      0.0,
      1.0,
    );
  }
  final global = view.root.globalTransform;
  if (view.billboard == CanvasBillboard.none || camera == null) {
    out.multiply(global);
    return;
  }
  out.multiply(
    canvasBillboardTransform(
      _billboarded,
      global,
      view.billboard,
      eye: camera.position,
      forward: camera.forward,
      up: camera.up,
    ),
  );
}

/// Writes into [out] [global] with its rotation replaced by one facing the
/// camera at [eye] looking along [forward] with [up], as [billboard] asks,
/// keeping its translation and the lengths of its axes.
@internal
Matrix4 canvasBillboardTransform(
  Matrix4 out,
  Matrix4 global,
  CanvasBillboard billboard, {
  required Vector3 eye,
  required Vector3 forward,
  required Vector3 up,
}) {
  final g = global.storage;
  final sx = Vector3(g[0], g[1], g[2]).length;
  final sy = Vector3(g[4], g[5], g[6]).length;
  final sz = Vector3(g[8], g[9], g[10]).length;
  final position = Vector3(g[12], g[13], g[14]);
  Vector3 x, y, z;
  final back = -forward.normalized();
  if (billboard == CanvasBillboard.upright) {
    y = Vector3(0, 1, 0);
    z = eye - position
      ..y = 0;
    if (z.length2 < 1e-12) z = back..y = 0;
    if (z.length2 < 1e-12) z = Vector3(0, 0, 1);
    z.normalize();
    x = y.cross(z)..normalize();
  } else {
    z = back;
    x = up.cross(z)..normalize();
    y = z.cross(x)..normalize();
  }
  return out..setValues(
    x.x * sx,
    x.y * sx,
    x.z * sx,
    0, //
    y.x * sy,
    y.y * sy,
    y.z * sy,
    0, //
    z.x * sz,
    z.y * sz,
    z.z * sz,
    0, //
    position.x,
    position.y,
    position.z,
    1,
  );
}
