import 'dart:io';
import 'dart:math' as math;

import 'package:scene3d/scene.dart';
import 'package:scene_input/scene_input.dart';
import 'package:scene_native/scene_native.dart';
import 'package:vector_math/vector_math.dart';

import 'window_probe_macos.dart';

/// Opens a window on a small scene and reports what the window does, one
/// line for each event and a summary of frame pacing when it closes.
///
/// `tool/window_probe.ps1` drives it on Windows. On macOS `--drive=<dir>`
/// has it drive itself from inside the process, with captures of the window
/// written to that directory, and `SCENE_NATIVE_WINDOW_BACKGROUND=1` keeps
/// it from taking focus. With `--seconds=<n>` it closes itself after that
/// long.
///
/// Build the engine's assets first, from this package's directory:
///
///     dart run scene3d:build --target macos --output build/scene_assets
///     dart run tool/window_probe.dart
Future<void> main(List<String> arguments) async {
  double? seconds;
  String? drive;
  for (final argument in arguments) {
    if (argument.startsWith('--seconds=')) {
      seconds = double.parse(argument.substring(10));
    }
    if (argument.startsWith('--drive=')) {
      drive = argument.substring(8);
    }
  }
  installNativeHost(assets: 'build/scene_assets');
  await Scene.preload(effects: false, shaderVariants: false);

  final scene = Scene()..environment = EnvironmentMap.studio();
  scene.add(
    Node()..addComponent(
      DirectionalLightComponent.aimed(
        DirectionalLight(castsShadow: true, shadowMaxDistance: 12.0),
        Vector3(-0.5, -1.0, -0.4),
      ),
    ),
  );
  scene.add(
    Node(
      mesh: Mesh(
        PlaneGeometry(width: 12.0, depth: 12.0),
        ShadowCatcherMaterial(shadowIntensity: 0.6),
      ),
    ),
  );
  scene.add(
    Node(
      mesh: Mesh(
        SphereGeometry(radius: 0.7),
        PhysicallyBasedMaterial()
          ..baseColorFactor = Vector4(0.1, 0.5, 0.9, 1.0)
          ..roughnessFactor = 0.35,
      ),
    )..localTransform = Matrix4.translation(Vector3(0, 0.9, 0)),
  );

  final window = await SceneWindow.open(
    title: 'Scene',
    width: 1280,
    height: 720,
  );
  stdout.writeln(
    'opened ${window.width} x ${window.height} at ratio ${window.pixelRatio}',
  );
  final camera = PerspectiveCamera(
    position: Vector3(2.6, 2.2, 4.0),
    target: Vector3(0, 0.9, 0),
  );
  var frames = 0;
  window.onEvent = (event) {
    final text = switch (event) {
      WindowResized(:final width, :final height, :final pixelRatio) =>
        'resized $width x $height at ratio $pixelRatio',
      WindowCloseRequested() => 'close requested',
      WindowFocusChanged(:final focused) => 'focus $focused',
      WindowKey(
        :final down,
        :final key,
        :final keyCode,
        :final scanCode,
        :final repeat,
      ) =>
        'key ${down ? 'down' : 'up'} ${key?.code} $keyCode scan $scanCode '
            'repeat $repeat',
      WindowText(:final text) => 'text "$text"',
      WindowPointerMoved(:final x, :final y) => 'pointer at $x, $y',
      WindowPointerButton(:final button, :final down, :final x, :final y) =>
        'button $button ${down ? 'down' : 'up'} at $x, $y',
      WindowScrolled(:final dx, :final dy, :final x, :final y) =>
        'scrolled $dx, $dy at $x, $y',
    };
    stdout.writeln('frame $frames $text');
  };

  // The loop a NativeSceneView runs, written out so the wait for the display
  // and the draw are timed apart. The first frames wait on shaders, so they
  // are left out.
  // The same events again, as the actions an app would read.
  scene.attachInput();
  final player = InputSystem.instance.defaultPlayer
    ..contexts.push(DefaultActions.orbitCamera)
    ..contexts.push(
      ActionSet('probe', {
        _probe: {'keyboard': const ButtonBinding(Keys.keyA)},
      }),
    );

  // What a driven run does, and when, in seconds after the window opened.
  final driver = drive == null ? null : MacWindowDriver();
  void capture(String name) {
    final size = driver!.capture('$drive/$name.png');
    stdout.writeln(
      size == null
          ? 'capture $name refused'
          : 'capture $name ${size.width} x ${size.height}',
    );
  }

  final steps = <(double, void Function())>[
    if (driver != null) ...[
      (1.0, () => capture('before')),
      (1.1, () => driver.movePointer(100, 100)),
      (1.2, () => driver.click(200, 150)),
      (1.3, () => driver.type('a', 0)),
      (1.4, () => driver.scroll(2)),
      // A drag takes several frames, as a hand's does.
      (1.6, () => driver.button(200, 150, down: true)),
      (1.7, () => driver.dragTo(230, 135)),
      (1.8, () => driver.dragTo(260, 120)),
      (1.9, () => driver.button(260, 120, down: false)),
      (2.0, () => driver.setFrame(60, 60, 900, 640)),
      (3.0, () => capture('after')),
      (3.5, driver.requestClose),
    ],
  ];

  final waits = <double>[];
  final intervals = <double>[];
  double? shown;
  final draws = <double>[];
  final clock = Stopwatch()..start();
  var angle = 0.0;
  var last = 0.0;
  for (;;) {
    final asked = clock.elapsedMicroseconds / 1000;
    if (!await window.nextFrame()) break;
    final woke = clock.elapsedMicroseconds / 1000;
    if (seconds != null && woke > seconds * 1000) {
      window.close();
      break;
    }
    while (steps.isNotEmpty && woke > steps.first.$1 * 1000) {
      steps.removeAt(0).$2();
    }
    angle += (woke - last) / 1000 * 0.6;
    last = woke;
    camera.position = Vector3(
      4.8 * math.sin(angle),
      2.2,
      4.8 * math.cos(angle),
    );
    final presents = window.presentCount;
    if (Scene.isReadyToRender && window.width > 0 && window.height > 0) {
      scene.presentViews(
        [RenderView(camera: camera, clearColor: Vector4(1, 1, 1, 1))],
        window.presenter,
        pixelRatio: window.pixelRatio,
      );
    }
    if (window.presentCount == presents) {
      await Future<void>.delayed(const Duration(milliseconds: 4));
      continue;
    }
    frames = window.framesShown;
    if (player.button(_probe).justPressed) {
      stdout.writeln('frame $frames action probe pressed');
    }
    final orbit = player.delta(DefaultActions.orbit);
    if (orbit.x != 0 || orbit.y != 0) {
      stdout.writeln('frame $frames action orbit ${orbit.x}, ${orbit.y}');
    }
    final zoom = player.delta(DefaultActions.zoom);
    if (zoom.y != 0) stdout.writeln('frame $frames action zoom ${zoom.y}');
    if (frames > 30) {
      if (shown != null) intervals.add(woke - shown);
      shown = woke;
      waits.add(woke - asked);
      draws.add(clock.elapsedMicroseconds / 1000 - woke);
    }
  }

  String summary(List<double> values) {
    if (values.isEmpty) return 'none';
    values.sort();
    final mean = values.reduce((a, b) => a + b) / values.length;
    return 'mean ${mean.toStringAsFixed(2)} median '
        '${values[values.length ~/ 2].toStringAsFixed(2)} longest '
        '${values.last.toStringAsFixed(2)}';
  }

  stdout.writeln(
    'showed ${window.framesShown} frames in ${window.presentCount} presents '
    'over ${(clock.elapsedMilliseconds / 1000).toStringAsFixed(2)} s',
  );
  // A frame that took two or more of the display's refreshes to arrive.
  intervals.sort();
  final usual = intervals.isEmpty ? 0.0 : intervals[intervals.length ~/ 2];
  final late = intervals.where((interval) => interval > usual * 1.5).length;
  stdout.writeln(
    'between frames, ms, ${summary(intervals)}, '
    '$late of ${intervals.length} late',
  );
  stdout.writeln('wait for the display, ms, ${summary(waits)}');
  stdout.writeln('draw and present, ms, ${summary(draws)}');
  await stdout.flush();
  exit(0);
}

const _probe = ButtonAction('probe');
