import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import '../geometry/strand_geometry.dart';
import '../material/preprocessed_material.dart';
import '../node.dart';

/// Builds a layered optical-depth map for a directional light from posed
/// strand centerlines. Sample spreading and a bounded sparse curve set keep
/// the atlas independent of the full-resolution ribbon draw.
final class CoatOpacityMap {
  CoatOpacityMap({
    required Aabb3 bounds,
    this.resolution = 96,
    this.depthLayers = 16,
  }) : _min = bounds.min.clone(),
       _max = bounds.max.clone() {
    RangeError.checkValueInInterval(resolution, 16, 512, 'resolution');
    RangeError.checkValueInInterval(depthLayers, 4, 128, 'depthLayers');
    if (depthLayers % 4 != 0) {
      throw ArgumentError.value(
        depthLayers,
        'depthLayers',
        'must be divisible by 4',
      );
    }
    _validateBounds(bounds);
    _extinction = Float32List(resolution * resolution * depthLayers);
    _pixels = Uint8List(_extinction.length);
  }

  static const _maxDepth = 8.0;
  final int resolution, depthLayers;
  final Vector3 _min, _max;
  final _worldToAtlas = Matrix4.identity();
  final _textures = List<gpu.Texture?>.filled(3, null);
  late final Float32List _extinction;
  late final Uint8List _pixels;
  int _slot = 0;
  bool _ready = false;
  static final _sampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  static void _validateBounds(Aabb3 bounds) {
    if ((bounds.max - bounds.min).storage.any((v) => !v.isFinite || v <= 0)) {
      throw ArgumentError('The coat shadow bounds must enclose a volume.');
    }
  }

  /// Refits the next update without reallocating the atlas textures.
  void setBounds(Aabb3 bounds) {
    _validateBounds(bounds);
    _min.setFrom(bounds.min);
    _max.setFrom(bounds.max);
    _ready = false;
  }

  /// [lightTravel] points from the light toward the scene. The nodes must
  /// use strand geometry built with a positive opacity sample limit.
  /// [density] scales extinction to match the effective draw density.
  void update(
    Iterable<({Node node, double density})> sources,
    Vector3 lightTravel,
  ) => updateSamples([
    for (final source in sources)
      for (final primitive in source.node.mesh?.primitives ?? const [])
        if (primitive.geometry case StrandGeometry(:final opacitySamples?))
          (node: source.node, samples: opacitySamples, density: source.density),
  ], lightTravel);

  /// Updates the atlas from centerline samples without requiring a mesh draw.
  void updateSamples(
    Iterable<({Node node, StrandOpacitySamples samples, double density})>
    sources,
    Vector3 lightTravel,
  ) {
    if (!lightTravel.length2.isFinite || lightTravel.length2 < 1e-12) {
      throw ArgumentError.value(lightTravel, 'lightTravel');
    }
    final zAxis = lightTravel.normalized();
    final guide = zAxis.y.abs() < .9 ? Vector3(0, 1, 0) : Vector3(1, 0, 0);
    final xAxis = guide.cross(zAxis).normalized();
    final yAxis = zAxis.cross(xAxis);
    final axes = [xAxis, yAxis, zAxis];
    final spans = <double>[];
    for (final (row, axis) in axes.indexed) {
      final lo =
          _min.dot(axis) +
          math.min(0.0, axis.x * (_max.x - _min.x)) +
          math.min(0.0, axis.y * (_max.y - _min.y)) +
          math.min(0.0, axis.z * (_max.z - _min.z));
      final span =
          axis.x.abs() * (_max.x - _min.x) +
          axis.y.abs() * (_max.y - _min.y) +
          axis.z.abs() * (_max.z - _min.z);
      spans.add(span);
      _worldToAtlas.setRow(
        row,
        Vector4(axis.x / span, axis.y / span, axis.z / span, -lo / span),
      );
    }
    _extinction.fillRange(0, _extinction.length, 0);
    for (final source in sources) {
      final density = source.density.clamp(0.0, 1.0);
      if (density == 0 || !density.isFinite) continue;
      _rasterize(source.node, source.samples, density, spans[0], spans[1]);
    }

    final plane = resolution * resolution;
    for (var pixel = 0; pixel < plane; pixel++) {
      var depth = 0.0;
      for (var layer = 0; layer < depthLayers; layer++) {
        final area = _extinction[layer * plane + pixel];
        final packed = (layer ~/ 4 * plane + pixel) * 4 + layer % 4;
        _pixels[packed] = ((depth + area * .5) * (255 / _maxDepth))
            .clamp(0, 255)
            .round();
        depth += area;
      }
    }
    _slot = (_slot + 1) % _textures.length;
    final texture = _textures[_slot] ??= gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      resolution,
      resolution * (depthLayers ~/ 4),
      format: gpu.PixelFormat.r8g8b8a8UNormInt,
    );
    texture.overwrite(ByteData.sublistView(_pixels));
    _ready = true;
  }

  /// Updates conventional .fmat texture and transform parameters. Pass
  /// [layered] for materials that sample all [depthLayers]; the legacy
  /// `SampleCoatOpticalDepth` convention expects exactly 16 layers.
  void bindTo(PreprocessedMaterial material, {bool layered = false}) {
    if (!layered && depthLayers != 16) {
      throw StateError('The conventional coat material expects 16 layers.');
    }
    final (texture, transform) = sampling;
    material.parameters
      ..setTexture('coat_opacity_map', texture, sampler: _sampler)
      ..setMat4('coat_world_to_atlas', transform);
  }

  /// The current texture and world-to-atlas transform, for render passes.
  (gpu.Texture, Matrix4) get sampling {
    if (!_ready) {
      throw StateError('Update the coat opacity map before sampling.');
    }
    return (_textures[_slot]!, Matrix4.copy(_worldToAtlas));
  }

  void _rasterize(
    Node node,
    StrandOpacitySamples samples,
    double density,
    double worldWidth,
    double worldHeight,
  ) {
    final model = node.globalTransform;
    final skin = node.skin;
    final joints = skin == null || samples.joints == null
        ? const <Matrix4>[]
        : [
            for (var i = 0; i < skin.joints.length; i++)
              if (skin.joints[i] case final joint?)
                joint.globalTransform * skin.inverseBindMatrices[i]
              else
                Matrix4.identity(),
          ];
    final scale = samples.radiusSpace == StrandRadiusSpace.world
        ? 1.0
        : model.getMaxScaleOnAxis();
    final areaScale =
        scale *
        samples.populationScale *
        density *
        resolution *
        resolution /
        (worldWidth * worldHeight);
    final previous = Vector3.zero();
    final current = Vector3.zero();
    final bindPoint = Vector3.zero();
    final transformed = Vector3.zero();
    void project(int i) {
      bindPoint.setValues(
        samples.positions[3 * i],
        samples.positions[3 * i + 1],
        samples.positions[3 * i + 2],
      );
      if (joints.isEmpty) {
        current.setFrom(bindPoint);
        model.transform3(current);
      } else {
        current.setZero();
        var sum = 0.0;
        for (var j = 0; j < 4; j++) {
          final weight = samples.weights![i * 4 + j];
          if (weight <= 0) continue;
          final joint = samples.joints![i * 4 + j];
          transformed.setFrom(bindPoint);
          if (joint < joints.length) joints[joint].transform3(transformed);
          current.addScaled(transformed, weight);
          sum += weight;
        }
        if (sum > 0) {
          current.scale(1 / sum);
        } else {
          current.setFrom(bindPoint);
          final joint = samples.joints![i * 4];
          if (joint < joints.length) joints[joint].transform3(current);
        }
      }
      _worldToAtlas.transform3(current);
    }

    for (var curve = 0; curve < samples.offsets.length - 1; curve++) {
      final start = samples.offsets[curve];
      project(start);
      previous.setFrom(current);
      for (var i = start + 1; i < samples.offsets[curve + 1]; i++) {
        project(i);
        final dx = current.x - previous.x, dy = current.y - previous.y;
        final dz = current.z - previous.z;
        final span = math.sqrt(
          dx * dx * worldWidth * worldWidth +
              dy * dy * worldHeight * worldHeight,
        );
        final width = (samples.radii[i - 1] + samples.radii[i]) * areaScale;
        final steps = math
            .max(
              1,
              math
                  .max(
                    math.max(dx.abs(), dy.abs()) * resolution,
                    dz.abs() * depthLayers,
                  )
                  .ceil(),
            )
            .clamp(1, 16);
        final deposit = span * width / steps;
        for (var step = 0; step < steps; step++) {
          final t = (step + .5) / steps;
          _deposit(
            (previous.x + dx * t) * resolution - .5,
            (previous.y + dy * t) * resolution - .5,
            previous.z + dz * t,
            deposit,
          );
        }
        previous.setFrom(current);
      }
    }
  }

  void _deposit(double x, double y, double z, double extinction) {
    final layer = (z * depthLayers).floor();
    if (layer < 0 || layer >= depthLayers) return;
    final x0 = x.floor(), y0 = y.floor();
    final fx = x - x0, fy = y - y0;
    for (var dy = 0; dy < 2; dy++) {
      final cy = y0 + dy;
      if (cy < 0 || cy >= resolution) continue;
      final row = (layer * resolution + cy) * resolution;
      final fraction = extinction * (dy == 0 ? 1 - fy : fy);
      if (x0 >= 0 && x0 < resolution) {
        _extinction[row + x0] += fraction * (1 - fx);
      }
      if (x0 + 1 >= 0 && x0 + 1 < resolution) {
        _extinction[row + x0 + 1] += fraction * fx;
      }
    }
  }
}
