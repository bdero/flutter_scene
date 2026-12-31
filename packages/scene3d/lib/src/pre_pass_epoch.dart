import 'dart:collection';
import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';

/// Changes the scene pre-pass cannot pin to one node.
///
/// The pre-pass skips a subtree that settled on an earlier frame and that no
/// node setter has touched since (see `Node.scenePrePass`). A few inputs of a
/// render item live on objects shared between nodes, a `MeshPrimitive`'s
/// geometry, material and flags, or a watched geometry's bounds, so they
/// cannot mark one node. Changing one of them bumps [value] instead, and the
/// next walk (and the rest of the current one) visits every node. The
/// `visible` flag of a primitive that exactly one settled node reads is the
/// exception: it marks that node, like a node setter.
@internal
abstract final class PrePassEpoch {
  /// Incremented by every change that must reach all settled subtrees.
  static int value = 0;

  /// Whether the walk in progress may skip settled subtrees. Set by the walk
  /// root, cleared by [bump] so a change made during the walk reaches the
  /// nodes after it in the same frame, the way the full walk does.
  static bool skipping = false;

  /// Records a change that settled subtrees must see.
  static void bump() {
    value++;
    skipping = false;
  }
}

/// Marks a material whose `drawsNothing` can change while it stays assigned,
/// without any setter on its mesh or node (a resource finishing loading, an
/// intensity reaching zero). The pre-pass re-reads its items every frame
/// instead of skipping their node. Every non-constant override of
/// `drawsNothing` must implement this.
@internal
abstract interface class VaryingDrawsNothing {}

/// A public list the scene pre-pass reads, which reports every edit.
///
/// The pre-pass skips settled subtrees, so an edit made straight through a
/// list it reads (a mesh's primitives, a node's children) must reach it the
/// way a setter would: every mutating member calls [changed] after the
/// edit. Reads go straight to the backing list.
@internal
base class PrePassList<E> extends ListBase<E> {
  /// Wraps [items], which this list owns from now on; [onChange] runs after
  /// every edit.
  PrePassList(this.items, [void Function()? onChange]) : _onChange = onChange;

  /// The backing list, for the engine's own loops and edits that already
  /// tell the pre-pass themselves.
  final List<E> items;

  final void Function()? _onChange;

  /// Called after every edit; calls the callback given to the constructor.
  void changed() => _onChange?.call();

  @override
  int get length => items.length;

  @override
  set length(int newLength) {
    items.length = newLength;
    changed();
  }

  @override
  E operator [](int index) => items[index];

  @override
  void operator []=(int index, E value) {
    items[index] = value;
    changed();
  }

  @override
  Iterator<E> get iterator => items.iterator;

  @override
  void add(E element) {
    items.add(element);
    changed();
  }

  @override
  void addAll(Iterable<E> iterable) {
    items.addAll(iterable);
    changed();
  }

  @override
  void insert(int index, E element) {
    items.insert(index, element);
    changed();
  }

  @override
  void insertAll(int index, Iterable<E> iterable) {
    items.insertAll(index, iterable);
    changed();
  }

  @override
  bool remove(Object? element) {
    final removed = items.remove(element);
    if (removed) changed();
    return removed;
  }

  @override
  E removeAt(int index) {
    final removed = items.removeAt(index);
    changed();
    return removed;
  }

  @override
  E removeLast() {
    final removed = items.removeLast();
    changed();
    return removed;
  }

  @override
  void removeWhere(bool Function(E element) test) {
    items.removeWhere(test);
    changed();
  }

  @override
  void retainWhere(bool Function(E element) test) {
    items.retainWhere(test);
    changed();
  }

  @override
  void removeRange(int start, int end) {
    items.removeRange(start, end);
    changed();
  }

  @override
  void replaceRange(int start, int end, Iterable<E> newContents) {
    items.replaceRange(start, end, newContents);
    changed();
  }

  @override
  void setAll(int index, Iterable<E> iterable) {
    items.setAll(index, iterable);
    changed();
  }

  @override
  void setRange(int start, int end, Iterable<E> iterable, [int skipCount = 0]) {
    items.setRange(start, end, iterable, skipCount);
    changed();
  }

  @override
  void fillRange(int start, int end, [E? fill]) {
    items.fillRange(start, end, fill);
    changed();
  }

  @override
  void clear() {
    items.clear();
    changed();
  }

  @override
  void sort([int Function(E a, E b)? compare]) {
    items.sort(compare);
    changed();
  }

  @override
  void shuffle([math.Random? random]) {
    items.shuffle(random);
    changed();
  }
}
