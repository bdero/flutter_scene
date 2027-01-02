import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/geometry/points_geometry.dart';
import 'package:scene_3d/src/material/points_material.dart';
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/points/point_cloud.dart';

/// An engine component that draws a [PointCloud], each point a sprite with a
/// real size on every backend.
///
/// Attach it to a node like any other component; the node's transform places
/// the cloud. Points are unlit and opaque by default, so they sort against
/// the rest of the scene through the depth buffer. For depth cues on an
/// unlit cloud, add an `EyeDomeLighting` effect to the scene.
///
/// ```dart
/// final cloud = await PointCloud.organize(positions: xyz, colors: rgb);
/// scene.add(Node()..addComponent(PointsComponent(cloud)..size = 3));
/// ```
/// {@category Point clouds}
class PointsComponent extends MeshComponent {
  /// Creates a component that draws [cloud] with [material], or a default
  /// [PointsMaterial].
  factory PointsComponent(PointCloud cloud, {PointsMaterial? material}) {
    final geometry = PointsGeometry(cloud);
    return PointsComponent._(cloud, geometry, material ?? PointsMaterial());
  }

  PointsComponent._(this.cloud, this._geometry, this.material)
    : super(Mesh(_geometry, material));

  /// The points this component draws.
  final PointCloud cloud;

  /// The material that shapes each sprite.
  final PointsMaterial material;

  final PointsGeometry _geometry;

  /// The size of each point, in [sizeUnit].
  double get size => _geometry.size;
  set size(double value) => _geometry.size = value;

  /// What [size] is measured in. Pixels hold a point's size at every
  /// distance; world units shrink it with distance.
  PointSizeUnit get sizeUnit => _geometry.sizeUnit;
  set sizeUnit(PointSizeUnit value) => _geometry.sizeUnit = value;

  /// The smallest a point sized in world units draws, in logical pixels.
  double get minPixelSize => _geometry.minPixelSize;
  set minPixelSize(double value) => _geometry.minPixelSize = value;

  /// The largest a point sized in world units draws, in logical pixels.
  double get maxPixelSize => _geometry.maxPixelSize;
  set maxPixelSize(double value) => _geometry.maxPixelSize = value;

  /// Linear RGBA multiplied into every point's color, and the whole color
  /// of a cloud without colors.
  vm.Vector4 get color => _geometry.color;
  set color(vm.Vector4 value) => _geometry.color = value;

  /// The most points one view draws, 0 for no limit. The visible chunks
  /// share it by the screen area they cover, each drawing an even sample of
  /// its points, enlarged to cover for the rest. Only an organized cloud
  /// (see [PointCloud.organize]) can be held to it.
  int get pointBudget => _geometry.pointBudget;
  set pointBudget(int value) => _geometry.pointBudget = value;

  /// Whether a part of the cloud draws no more points than cover the screen
  /// area it takes, so a distant cloud costs little.
  bool get adaptiveDensity => _geometry.adaptiveDensity;
  set adaptiveDensity(bool value) => _geometry.adaptiveDensity = value;

  /// How many layers of points [adaptiveDensity] keeps over a part's screen
  /// area.
  double get density => _geometry.density;
  set density(double value) => _geometry.density = value;

  /// The bytes of point data uploaded per frame while the cloud loads.
  int get uploadBytesPerFrame => _geometry.uploadBytesPerFrame;
  set uploadBytesPerFrame(int value) => _geometry.uploadBytesPerFrame = value;

  /// Whether every chunk of the cloud has reached the GPU.
  bool get isFullyUploaded => _geometry.isFullyUploaded;

  /// Uploads the rest of the cloud now, for a one-shot render or capture.
  void uploadAll() => _geometry.uploadAll();

  /// What the last frame drew of the cloud.
  PointDrawStats get stats => _geometry.stats;
}
