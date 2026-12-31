import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene3d/scene.dart';
// The benchmark overrides Geometry.draw, so account for the hardware draws
// exactly as render_pass_compat.dart does for ordinary Scene geometry.
// ignore: implementation_imports
import 'package:scene3d/src/render/render_stats.dart' show activeRenderCounters;
import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:vector_math/vector_math.dart';

typedef DrawTiles =
    void Function(
      gpu.RenderPass pass,
      List<gpu.BufferView> tiles,
      gpu.BufferView whole,
    );

/// An opt-in workload for compatible draws. Each tile has its own vertex
/// range, but the tiles are contiguous so a merged draw is also possible.
class TiledTerrain {
  TiledTerrain({DrawTiles? drawTiles, bool merged = false})
    : _geometry = _Tiles(drawTiles, merged) {
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(
            intensity: 3.2,
            castsShadow: true,
            shadowMapResolution: 1024,
            shadowMaxDistance: 300,
            shadowCascadeCount: 1,
          ),
          Vector3(.56, -1, .4),
        ),
      ),
    );
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.6, .8, .55, 1)
      ..vertexColorWeight = 0
      ..metallicFactor = 0
      ..roughnessFactor = .85;
    mount = Node(mesh: Mesh(_geometry, material));
    scene.add(mount);
  }

  final scene = Scene();
  final camera = PerspectiveCamera(
    position: Vector3(0, 86, 118),
    target: Vector3.zero(),
    fovFar: 350,
  );
  final _Tiles _geometry;
  late final Node mount;

  void animate(int frame) {
    mount.localTransform = Matrix4.rotationY(frame * .004);
  }

  void dispose() => gpu.gpuHost.releaseBuffer(_geometry.whole.buffer);
}

class _Tiles extends UnskinnedGeometry {
  static const side = 128, count = side * side, vertices = 6, stride = 18;

  _Tiles(this.encode, this.merged) {
    final data = Float32List(count * vertices * stride);
    var i = 0;
    void vertex(double x, double z) {
      final a = x * .17, b = z * .13;
      final height = 6 * math.sin(a) * math.cos(b);
      final normal = Vector3(
        -1.02 * math.cos(a) * math.cos(b),
        1,
        .78 * math.sin(a) * math.sin(b),
      )..normalize();
      data.setAll(i, [
        x,
        height,
        z,
        normal.x,
        normal.y,
        normal.z,
        x / side,
        z / side,
        0,
        0,
        1,
        1,
        1,
        1,
        1,
        0,
        0,
        1,
      ]);
      i += stride;
    }

    for (var n = 0; n < count; n++) {
      final x = n % side - side / 2, z = n ~/ side - side / 2;
      vertex(x, z);
      vertex(x, z + 1);
      vertex(x + 1, z);
      vertex(x + 1, z);
      vertex(x, z + 1);
      vertex(x + 1, z + 1);
    }
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(data),
    );
    whole = gpu.BufferView(
      buffer,
      offsetInBytes: 0,
      lengthInBytes: data.lengthInBytes,
    );
    setVertices(whole, count * vertices);
    const bytes = vertices * stride * 4;
    tiles = List.generate(
      count,
      (i) => gpu.BufferView(
        buffer,
        offsetInBytes: i * bytes,
        lengthInBytes: bytes,
      ),
    );
  }

  final DrawTiles? encode;
  final bool merged;
  late final gpu.BufferView whole;
  late final List<gpu.BufferView> tiles;

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    if (merged) return super.draw(pass, instanceCount: instanceCount);
    if (instanceCount != 1) throw StateError('Expected one terrain mesh');
    if (encode case final submit?) {
      submit(pass, tiles, whole);
    } else {
      for (final view in tiles) {
        pass.bindVertexBuffer(view);
        pass.draw(vertices);
      }
    }
    activeRenderCounters.draws += count;
    activeRenderCounters.instances += count;
    activeRenderCounters.vertices += count * vertices;
  }
}
