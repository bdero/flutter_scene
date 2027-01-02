import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_host.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_service.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// A backend that never finishes loading, so a [Scene] can be built and
/// ticked with no GPU and no shader assets. Nothing renders.
final class IdleGpuBackend extends gpu.GpuBackend {
  @override
  final gpu.GpuContext context = _IdleGpuContext();

  @override
  Future<void> initialize() => Completer<void>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _IdleGpuContext extends gpu.GpuContext {
  @override
  bool get doesSupportOffscreenMSAA => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Installs [IdleGpuBackend] for the test file.
void useIdleGpuBackend() =>
    setUpAll(() => gpu.installGpuBackend(IdleGpuBackend()));

/// The dev service under test.
SceneDevService get dev => SceneDevService.instance;

/// Matches a [SceneDevException] with [code].
Matcher throwsDev(String code) => throwsA(
  isA<SceneDevException>().having((error) => error.code, 'code', code),
);

/// A view of [scene] that draws nothing.
final class FakeDevView implements SceneDevView {
  FakeDevView(this.scene, {this.camera, this.captureBlocker});

  @override
  final Scene scene;

  @override
  Camera? camera;

  @override
  String? captureBlocker;

  @override
  double width = 200;

  @override
  double height = 100;

  @override
  double pixelRatio = 2;

  @override
  double originX = 10;

  @override
  double originY = 20;
}

/// A host that ticks its scenes in place of rendering them and records what
/// it is asked to do.
final class FakeDevHost implements SceneDevHost {
  @override
  final List<FakeDevView> views = [];

  /// What happened, in order.
  final List<String> log = [];

  /// The pixel frames [capture] hands out, in turn. The last one repeats.
  List<Uint8List> frames = [Uint8List(16)];
  int _frame = 0;

  /// Files written, by path.
  final Map<String, Uint8List> files = {};

  /// Whether a pumped frame ticks the scenes, as a rendered frame does.
  bool rendersFrames = true;

  static final Uint8List png = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);

  @override
  Future<bool> pumpFrame() async {
    log.add('frame');
    if (!rendersFrames) return true;
    for (final scene in {for (final view in views) view.scene}) {
      scene.debugTickFrame();
    }
    return true;
  }

  @override
  Future<SceneDevCapture> capture({
    SceneDevView? view,
    int? maxSize,
    bool png = true,
    bool rgba = false,
  }) async {
    log.add('capture${view == null ? ' app' : ''}${rgba ? ' rgba' : ''}');
    final pixels = frames[_frame < frames.length ? _frame : frames.length - 1];
    if (rgba) _frame++;
    return SceneDevCapture(
      width: 2,
      height: 2,
      pixelRatio: 2,
      png: png ? FakeDevHost.png : null,
      rgba: rgba ? pixels : null,
    );
  }

  @override
  Future<void> writeFile(String path, Uint8List bytes) async {
    files[path] = bytes;
  }

  final List<SceneDevPointer> pointers = [];
  final List<SceneDevKey> keys = [];

  @override
  Future<void> pointer(SceneDevPointer gesture) async {
    log.add('pointer');
    pointers.add(gesture);
  }

  @override
  Future<bool> key(SceneDevKey key) async {
    log.add('key');
    keys.add(key);
    return true;
  }
}

/// Records the delta of every tick of a scene.
final class DeltaRecorder extends SceneTickListener {
  final List<double> deltas = [];

  @override
  void beforeTick(double deltaSeconds) => deltas.add(deltaSeconds);
}
