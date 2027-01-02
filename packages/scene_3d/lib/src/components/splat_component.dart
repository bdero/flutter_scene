import 'dart:async';

import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/geometry/splat_geometry.dart';
import 'package:scene_3d/src/material/splat_material.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/splats/gaussian_splats.dart';

/// An engine component that draws a [GaussianSplats] set.
///
/// Attach it to a node like any other component; the node's transform
/// places and orients the set (uniform scale only, since a non-uniform
/// scale distorts the splat covariances). The inherited mesh-component
/// machinery registers, culls, and bounds the draw; the splats render in
/// the translucent phase, depth-tested against opaque scene geometry.
///
/// ```dart
/// final splats = await GaussianSplats.fromAsset('assets/garden.ply');
/// scene.add(Node()..addComponent(SplatComponent(splats)));
/// ```
/// {@category Gaussian splatting}
class SplatComponent extends MeshComponent {
  /// Creates a component that draws [splats].
  factory SplatComponent(GaussianSplats splats) {
    final geometry = SplatGeometry(splats);
    final material = SplatMaterial();
    return SplatComponent._(splats, geometry, material);
  }

  SplatComponent._(this._splats, this._geometry, this._material)
    : super(Mesh(_geometry, _material));

  /// A component that draws each set of [passes] as it arrives, the coarse
  /// pass of a progressive load and then the whole set
  /// (`GaussianSplats.passesFromAsset`). Completes once the first set is
  /// ready to draw. The settings made on the component carry over when a
  /// later set replaces an earlier one.
  ///
  /// ```dart
  /// final component = await SplatComponent.fromPasses(
  ///   GaussianSplats.passesFromAsset('assets/garden.ply'),
  /// );
  /// scene.add(Node()..addComponent(component));
  /// ```
  static Future<SplatComponent> fromPasses(Stream<GaussianSplats> passes) {
    final first = Completer<SplatComponent>();
    SplatComponent? component;
    passes.listen(
      (splats) {
        final existing = component;
        if (existing == null) {
          first.complete(component = SplatComponent(splats));
        } else {
          existing.splats = splats;
        }
      },
      onError: (Object error, StackTrace stack) {
        // A failure after the first pass leaves the coarse set drawing.
        if (!first.isCompleted) first.completeError(error, stack);
      },
      onDone: () {
        if (!first.isCompleted) {
          first.completeError(StateError('The splat load produced no set.'));
        }
      },
    );
    return first.future;
  }

  GaussianSplats _splats;
  SplatGeometry _geometry;
  final SplatMaterial _material;

  /// The splat set this component draws. Assigning another replaces it and
  /// keeps the component's settings.
  GaussianSplats get splats => _splats;
  set splats(GaussianSplats value) {
    if (identical(value, _splats)) return;
    final old = _geometry;
    final next = SplatGeometry(value)
      ..opacity = old.opacity
      ..splatScale = old.splatScale
      ..tint = old.tint
      ..shDegree = old.requestedShDegree
      ..antialiased = old.antialiased
      ..maxSplats = old.maxSplats
      ..lodPixelSize = old.lodPixelSize
      ..minLodFraction = old.minLodFraction
      ..setCropBox(old.cropBox, mode: old.cropMode);
    old.disposeSorter();
    _splats = value;
    _geometry = next;
    mesh = Mesh(next, _material);
  }

  @override
  void onUnmount() {
    super.onUnmount();
    // Stop the background sorter; a remount lazily respawns it.
    _geometry.disposeSorter();
  }

  /// Global opacity multiplier in [0, 1].
  double get opacity => _geometry.opacity;
  set opacity(double value) => _geometry.opacity = value;

  /// Multiplier on every splat's footprint; 1 is the captured size.
  double get splatScale => _geometry.splatScale;
  set splatScale(double value) => _geometry.splatScale = value;

  /// Linear RGBA tint multiplied into every splat.
  vm.Vector4 get tint => _geometry.tint;
  set tint(vm.Vector4 value) => _geometry.tint = value;

  /// The spherical-harmonic degree evaluated per splat, clamped to what the
  /// set carries.
  int get shDegree => _geometry.shDegree;
  set shDegree(int value) => _geometry.shDegree = value;

  /// The most splats drawn, the largest and most opaque first, or 0 for no
  /// limit. A loaded set is ordered for this; one built with
  /// `GaussianSplats.fromData` is when asked to be.
  int get maxSplats => _geometry.maxSplats;
  set maxSplats(int value) => _geometry.maxSplats = value;

  /// The size on screen, in pixels, at which the set draws every splat.
  /// Smaller than that it draws fewer, in proportion to the area it covers,
  /// so a distant capture costs little. 0, the default, always draws them
  /// all.
  double get lodPixelSize => _geometry.lodPixelSize;
  set lodPixelSize(double value) => _geometry.lodPixelSize = value;

  /// The least share of the set [lodPixelSize] thins it to.
  double get minLodFraction => _geometry.minLodFraction;
  set minLodFraction(double value) => _geometry.minLodFraction = value;

  /// How many splats the last frame drew.
  int get drawnSplats => _geometry.drawnSplats;

  /// Whether small-footprint opacity compensation (anti-aliased
  /// rasterization) is enabled.
  bool get antialiased => _geometry.antialiased;
  set antialiased(bool value) => _geometry.antialiased = value;

  /// The active crop box (a unit cube placed in the set's local space), or
  /// null when no crop is set. See [setCropBox].
  vm.Matrix4? get cropBox => _geometry.cropBox;

  /// How the crop box filters splats.
  SplatCropMode get cropMode => _geometry.cropMode;

  /// Sets or clears the crop box. [box] places a unit cube (corners at
  /// +/-1) in the set's local space, and [mode] keeps only the splats
  /// inside it or drops them. Cropping runs per frame on the GPU, so the box
  /// can animate freely.
  void setCropBox(
    vm.Matrix4? box, {
    SplatCropMode mode = SplatCropMode.include,
  }) => _geometry.setCropBox(box, mode: mode);
}
