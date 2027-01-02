import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/render/lod.dart';

/// A [MeshComponent] that draws one of several level-of-detail variants of an
/// object, chosen each frame from how large the object appears on screen.
///
/// Supply [LodLevel]s highest detail first, with strictly descending
/// [LodLevel.screenSize] thresholds (a fraction of the viewport height). The
/// engine picks the highest-detail level whose threshold the object's
/// projected size still meets, and draws nothing once the size falls below
/// the smallest threshold (the cull floor; set the last level's threshold to
/// `0` to never cull). Selection is per view, so the same object can pick
/// different levels in a split-screen frame.
///
/// [lodBias] scales the projected size before selection (above `1` keeps
/// detail at a greater distance), and [hysteresis] is a dead-band around each
/// threshold so an object hovering on a boundary does not flip-flop.
///
/// Because selection is screen-size based it is field-of-view aware and
/// resolution independent. The highest-detail level's bounds are used for
/// frustum culling, so culling stays conservative.
///
/// Current limitations:
/// - The depth prepass always draws the highest-detail level, and so does the
///   shadow unless [shadowFollowsLod] is set. Both ignore the LOD cull, so a
///   tiny object culled in the color pass can still cast a shadow or write
///   depth.
/// - Selection memory (for the [hysteresis] dead-band) is shared across
///   views, so a multi-view frame can see one view's last choice bias
///   another's.
/// - Hardware-instanced draws are not supported here; a [LodComponent]
///   draws a single mesh, so it picks one level for the whole node.
/// - Under an orthographic camera the metric is the sphere's fraction of the
///   view height, which does not change with distance.
///
/// ```dart
/// node.addComponent(LodComponent([
///   LodLevel(geometry: high, material: mat, screenSize: 0.4),
///   LodLevel(geometry: mid, material: mat, screenSize: 0.15),
///   LodLevel(geometry: low, material: mat, screenSize: 0.04),
/// ]));
/// ```
/// {@category Scene graph}
class LodComponent extends MeshComponent {
  /// Creates an LOD component over [levels] (highest detail first).
  ///
  /// [blendRange] above `0` cross-fades adjacent levels with a screen-space
  /// dither across a band that wide (as a fraction of each threshold) instead
  /// of hard-switching, removing the pop. Cross-fade is honored by the
  /// built-in lit and unlit materials; a translucent level fades its opacity
  /// instead of dithering.
  ///
  /// [shadowFollowsLod] draws the shadow from the level the camera sees.
  LodComponent(
    List<LodLevel> levels, {
    double lodBias = 1.0,
    double hysteresis = 0.1,
    double blendRange = 0.0,
    bool shadowFollowsLod = false,
  }) : _selection = LodSelection(
         levels,
         lodBias: lodBias,
         hysteresis: hysteresis,
         blendRange: blendRange,
         shadowFollowsLod: shadowFollowsLod,
       ),
       super(Mesh(levels.first.geometry, levels.first.material));

  final LodSelection _selection;

  /// The drawable variants, highest detail first (read-only).
  List<LodLevel> get levels => List.unmodifiable(_selection.levels);

  /// Fractional dead-band around each threshold, fixed at construction.
  double get hysteresis => _selection.hysteresis;

  /// Half-width of the cross-fade band as a fraction of each threshold. `0`
  /// hard-switches between levels; a positive value dither-blends adjacent
  /// levels. Settable to toggle or tune cross-fade at runtime.
  double get blendRange => _selection.blendRange;
  set blendRange(double value) => _selection.blendRange = value;

  /// Multiplies the projected size before selection. Above `1` keeps higher
  /// detail farther away; below `1` drops detail sooner. Settable at runtime.
  double get lodBias => _selection.lodBias;
  set lodBias(double value) => _selection.lodBias = value;

  /// Whether the shadow is drawn from the level the camera sees rather than
  /// always from the highest detail, which costs less in every shadow map and
  /// keeps a simplified level from being shaded by its detailed self.
  ///
  /// The last level should have a shape worth casting (not a camera-facing
  /// card), since an object below the cull floor casts from it. A node with
  /// `shadowStatic` set keeps casting from the highest detail, as its shadow
  /// is cached past the view that would pick the level. Settable at runtime.
  bool get shadowFollowsLod => _selection.shadowFollowsLod;
  set shadowFollowsLod(bool value) => _selection.shadowFollowsLod = value;

  /// Clones share the levels, and each selects its own.
  @override
  Component? cloneFor(Node cloneOwner) => LodComponent(
    _selection.levels,
    lodBias: lodBias,
    hysteresis: hysteresis,
    blendRange: blendRange,
    shadowFollowsLod: shadowFollowsLod,
  )..mesh = mesh.clone();

  @override
  void onRenderItemsRegistered() {
    // Tag the items the base class just registered so the encoder selects a
    // level per view instead of drawing the highest-detail fallback. Runs on
    // every re-registration, so the tags survive geometry changes.
    for (final item in renderItems) {
      item.lod = _selection;
    }
  }
}
