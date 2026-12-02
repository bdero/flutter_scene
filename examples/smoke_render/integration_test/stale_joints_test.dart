// Counts frames whose skinned pose is stale: drawn with an earlier frame's
// joint matrices instead of its own (flutter/flutter#193371 on Vulkan).
//
// Each frame moves a skinned quad to the grid cell its frame number names,
// renders into a small offscreen target while the GPU is kept busy, and reads
// the target back to find the cell actually drawn. A second quad, skinned to
// a joint in another palette partition, must stay on its marker cell. The
// skin has more joints than one palette holds, so the palette path draws in
// partitions.
//
// Not part of the smoke matrix. Software Vulkan serializes everything, so run
// it on a real GPU:
//
//   flutter drive --driver=test_driver/integration_test.dart \
//     --target=integration_test/stale_joints_test.dart \
//     -d <device> --enable-impeller --enable-flutter-gpu \
//     [--dart-define=STALE_FRAMES=2000] [--dart-define=STALE_LOAD=48] \
//     [--dart-define=STALE_PACE_MS=16]

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

const _frames = int.fromEnvironment('STALE_FRAMES', defaultValue: 2000);
// Full-target overdraw layers that keep the GPU behind the CPU.
const _loadLayers = int.fromEnvironment('STALE_LOAD', defaultValue: 48);
// Milliseconds to wait between frames, like an app rendering once per vsync.
// Zero renders back to back, which keeps the GPU furthest behind.
const _paceMs = int.fromEnvironment('STALE_PACE_MS');

const _columns = 16;
const _rows = 4;
const _cellPixels = 32;
const _width = _columns * _cellPixels;
const _height = _rows * _cellPixels;
// The moving quad walks the first three rows; the marker sits in the last.
const _positions = _columns * (_rows - 1);
const _markerColumn = _columns - 1;
const _markerRow = _rows - 1;

// Readbacks in flight before a target is reused.
const _targetPool = 24;

// The skin: the moving quad follows [_movingJoint], the marker follows
// [_markerJoint], and [_fillerJoints] offscreen triangles each weight a joint
// of their own, so the skin outgrows one palette and the two quads land in
// different partitions.
const _jointCount = 160;
const _movingJoint = 3;
const _markerJoint = 150;
const _fillerJoints = 110;

// A unit quad over cell (0, 0), plus offscreen filler triangles.
SkinnedGeometry _probeGeometry() {
  final vertices = <List<double>>[];
  final indices = <int>[];
  void quad(double x, double y, int joint, List<double> color) {
    final base = vertices.length;
    for (final (dx, dy) in [
      (0.15, 0.15),
      (0.85, 0.15),
      (0.85, 0.85),
      (0.15, 0.85),
    ]) {
      vertices.add([x + dx, y + dy, 0, ...color, joint.toDouble()]);
    }
    indices.addAll([base, base + 1, base + 2, base, base + 2, base + 3]);
  }

  // First fit in triangle order puts the moving quad and the first fillers
  // in one partition and the marker with the last fillers in another.
  quad(0, 0, _movingJoint, [1, 0, 0]);
  for (var i = 0; i < _fillerJoints; i++) {
    final base = vertices.length;
    final joint = 10 + i;
    for (final (dx, dy) in [(0.0, 0.0), (0.01, 0.0), (0.0, 0.01)]) {
      vertices.add([-100 + dx, -100 + dy, 0, 0, 0, 0, joint.toDouble()]);
    }
    indices.addAll([base, base + 1, base + 2]);
  }
  quad(_markerColumn.toDouble(), _markerRow.toDouble(), _markerJoint, [
    0,
    1,
    0,
  ]);

  final floats = Float32List(vertices.length * 26);
  for (var v = 0; v < vertices.length; v++) {
    final o = v * 26;
    final source = vertices[v];
    floats
      ..[o] = source[0]
      ..[o + 1] = source[1]
      ..[o + 2] = source[2]
      ..[o + 5] =
          1 // normal.z
      ..[o + 10] = source[3]
      ..[o + 11] = source[4]
      ..[o + 12] = source[5]
      ..[o + 13] =
          1 // color.a
      ..[o + 14] =
          1 // tangent.x
      ..[o + 17] =
          1 // tangent.w
      ..[o + 18] =
          source[6] // joints.x
      ..[o + 22] = 1; // weights.x
  }
  return SkinnedGeometry()
    ..uploadVertexData(floats, vertices.length, Uint16List.fromList(indices))
    ..setLocalBounds(
      vm.Aabb3.minMax(vm.Vector3(-101, -101, -1), vm.Vector3(17, 5, 1)),
      vm.Sphere.centerRadius(vm.Vector3(8, 2, 0), 200),
    );
}

// A full-target quad drawn [_loadLayers] times, blended so none is culled.
Node _loadNode() {
  final geometry = UnskinnedGeometry()
    ..uploadVertexData(
      Float32List.fromList([
        for (final (x, y) in [
          (0.0, 0.0),
          (16.0, 0.0),
          (16.0, 4.0),
          (0.0, 4.0),
        ]) ...[x, y, -0.5, 0, 0, 1, 0, 0, 0, 0, 1, 1, 1, 1, 1, 0, 0, 1],
      ]),
      4,
      Uint16List.fromList([0, 1, 2, 0, 2, 3]),
    );
  final material = UnlitMaterial()
    ..baseColorFactor = vm.Vector4(0, 0, 0.02, 0.02)
    ..alphaMode = AlphaMode.blend;
  final root = Node();
  for (var i = 0; i < _loadLayers; i++) {
    root.add(Node(mesh: Mesh(geometry, material)));
  }
  return root;
}

// The cell [rgba] shows the moving quad in, or -1 when none is red.
int _movingCell(Uint8List rgba) {
  var best = -1;
  var bestRed = 64;
  for (var cell = 0; cell < _positions; cell++) {
    final x = (cell % _columns) * _cellPixels + _cellPixels ~/ 2;
    final y = (cell ~/ _columns) * _cellPixels + _cellPixels ~/ 2;
    // Image rows run top down; cell rows run up from the bottom.
    final row = _height - 1 - y;
    final red = rgba[(row * _width + x) * 4];
    if (red > bestRed) {
      bestRed = red;
      best = cell;
    }
  }
  return best;
}

bool _markerDrawn(Uint8List rgba) {
  final x = _markerColumn * _cellPixels + _cellPixels ~/ 2;
  final row = _height - 1 - (_markerRow * _cellPixels + _cellPixels ~/ 2);
  return rgba[(row * _width + x) * 4 + 1] > 128;
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('skinned draws read their own frame\'s joints', (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    await Scene.preload();

    final joints = [for (var j = 0; j < _jointCount; j++) Node()];
    final scene = Scene()
      ..antiAliasingMode = AntiAliasingMode.none
      ..maxGpuFramesInFlight = 0
      ..environment = EnvironmentMap.empty();
    for (final joint in joints) {
      scene.add(joint);
    }
    joints[_markerJoint].localTransform = vm.Matrix4.identity();
    scene
      ..add(
        Node(
            mesh: Mesh(
              _probeGeometry(),
              UnlitMaterial()..vertexColorWeight = 1,
            ),
          )
          ..skin = (Skin()
            ..joints.addAll(joints)
            ..inverseBindMatrices.addAll([
              for (var j = 0; j < _jointCount; j++) vm.Matrix4.identity(),
            ])),
      )
      ..add(_loadNode());

    final camera = OrthographicCamera(
      projection: OrthographicProjection(
        size: const OrthographicSize.stretch(16, 4),
        near: 0.1,
        far: 10,
      ),
      position: vm.Vector3(8, 2, 5),
      target: vm.Vector3(8, 2, 0),
    );
    final targets = [
      for (var i = 0; i < _targetPool; i++)
        ExternalRenderTarget.allocate(
          width: _width,
          height: _height,
          backgroundColor: const Rgba.fromArgb32(0xFF000000),
        ),
    ];
    final pending = List<Future<void>?>.filled(_targetPool, null);

    var stale = 0;
    var missing = 0;
    var markerMisses = 0;
    final lags = <int, int>{};
    final stopwatch = Stopwatch()..start();

    await tester.runAsync(() async {
      for (var frame = 0; frame < _frames; frame++) {
        final slot = frame % _targetPool;
        await pending[slot];
        final cell = frame % _positions;
        joints[_movingJoint].localTransform = vm.Matrix4.translationValues(
          (cell % _columns).toDouble(),
          (cell ~/ _columns).toDouble(),
          0,
        );
        final target = targets[slot];
        scene.renderViewsToTargets([
          RenderViewGroup([RenderView(camera: camera, externalTarget: target)]),
        ]);
        final image = target.color.asImage();
        pending[slot] = image
            .toByteData(format: ui.ImageByteFormat.rawRgba)
            .then((bytes) {
              image.dispose();
              final rgba = bytes!.buffer.asUint8List();
              final drawn = _movingCell(rgba);
              if (!_markerDrawn(rgba)) markerMisses++;
              if (drawn == cell) return;
              if (drawn < 0) {
                missing++;
                return;
              }
              stale++;
              final lag = (cell - drawn + _positions) % _positions;
              lags[lag] = (lags[lag] ?? 0) + 1;
            });
        if (_paceMs > 0) {
          await Future<void>.delayed(const Duration(milliseconds: _paceMs));
        } else if (frame % 8 == 7) {
          // Yield now and then so readbacks and completions are delivered.
          await Future<void>.delayed(Duration.zero);
        }
      }
      await Future.wait(pending.whereType<Future<void>>());
    });

    final perThousand = stale * 1000 / _frames;
    final summary =
        'STALE_JOINTS frames=$_frames stale=$stale '
        '(${perThousand.toStringAsFixed(2)} per 1000) missing=$missing '
        'markerMisses=$markerMisses lags=$lags load=$_loadLayers pace=$_paceMs '
        'ms=${stopwatch.elapsedMilliseconds}';
    // ignore: avoid_print
    print(summary);
    binding.reportData = {
      'frames': _frames,
      'stale': stale,
      'missing': missing,
      'markerMisses': markerMisses,
      'lags': {for (final e in lags.entries) '${e.key}': e.value},
    };
    scene.dispose();

    expect(stale, 0, reason: summary);
    expect(missing, 0, reason: summary);
    expect(markerMisses, 0, reason: summary);
  });
}
