import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/canvas/canvas_layer.dart';
import 'package:flutter_scene/src/canvas/node_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/node.dart';
import 'package:vector_math/vector_math.dart';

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
// TODO(canvas-incremental-order): keep the order between frames and
// insertion-sort what moved, since it barely changes frame to frame.
@internal
final class CanvasOrder {
  final List<CanvasOrderEntry> _pool = [];
  int _count = 0;
  int _counter = 0;

  /// The entries in draw order after [collect].
  final List<CanvasOrderEntry> sorted = [];

  // Child lists for y-sorting nodes, one per depth, reused across frames.
  final List<List<Node>> _childScratch = [];

  /// Walks [root]'s subtree into [sorted].
  void collect(Node root) {
    _count = 0;
    _counter = 0;
    _visit(root, 0, 1, 1, 1, 1, 0, isRoot: true);
    sorted.clear();
    for (var i = 0; i < _count; i++) {
      sorted.add(_pool[i]);
    }
    sorted.sort(_compare);
  }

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

  /// Whether there is any 2D content to draw.
  bool get isEmpty => drawables.isEmpty;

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
      return _viewPool[used++];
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
          ..camera = current,
      );
    }

    for (final layer in layers) {
      if (!implicitAdded && layer.layer >= 0) addImplicit();
      if (!layer.isMounted || !layer.node.visible) continue;
      _views.add(
        next()
          ..root = layer.node
          ..layer = layer
          ..records = layer.records
          ..order = layer.order
          ..followFactor = layer.followFactor
          ..camera = layer.camera ?? current,
      );
    }
    if (!implicitAdded) addImplicit();
    layers.clear();
    return _views;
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

  /// The layer's draw order.
  late CanvasOrder order;

  /// How far the layer follows [camera].
  double followFactor = 1;

  /// The camera the layer is viewed through, or null for the default view.
  Camera2D? camera;
}

/// Writes into [out] the map from [view]'s layer space to clip space in a
/// view [viewportSize] logical pixels large: the layer's own transform, the
/// camera's offset scaled by the follow factor, then pixels per unit and
/// zoom, y up.
@internal
void canvasViewTransform(
  Matrix4 out,
  CanvasLayerView view,
  ui.Size viewportSize,
) {
  final camera = view.camera;
  final ppu =
      (camera?.effectivePixelsPerUnit ?? Camera2D.defaultPixelsPerUnit) *
      (camera?.zoom ?? 1);
  final center = camera?.center;
  final cx = (center?.x ?? 0) * view.followFactor;
  final cy = (center?.y ?? 0) * view.followFactor;
  final sx = 2 * ppu / viewportSize.width;
  final sy = 2 * ppu / viewportSize.height;
  out
    ..setIdentity()
    ..setEntry(0, 0, sx)
    ..setEntry(1, 1, sy)
    ..setEntry(0, 3, -cx * sx)
    ..setEntry(1, 3, -cy * sy);
  final layerRoot = view.layerRoot;
  if (layerRoot != null) out.multiply(layerRoot.globalTransform);
}
