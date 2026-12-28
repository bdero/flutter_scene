import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:scene3d/scene.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/orrery.dart';

const width = 1152, height = 768;

// Replace the CLI process with the build tool and then the macOS app.
// The ordinary Dart VM remains the host for headless rendering.
Never _launch(List<String> args) {
  final root = Platform.script.resolve('../');
  final script = root
      .resolve('../../packages/scene_metal/tool/package_macos.py')
      .toFilePath();
  // Prefer this invocation's native assets over the shared .dart_tool copy.
  const tempFlag = '--delete_temp_dir_on_shutdown=';
  final assets = Platform.executableArguments
      .where((arg) => arg.startsWith(tempFlag))
      .map((arg) => arg.substring(tempFlag.length))
      .firstOrNull;
  final exec = DynamicLibrary.process()
      .lookupFunction<
        Int Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>),
        int Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>)
      >('execv');
  using((arena) {
    final values = [
      '/usr/bin/env',
      'python3',
      script,
      root.toFilePath(),
      'Orrery',
      assets ?? '',
      ...args,
    ];
    final argv = arena<Pointer<Utf8>>(values.length + 1);
    for (final (i, value) in values.indexed) {
      argv[i] = value.toNativeUtf8(allocator: arena);
    }
    argv[values.length] = nullptr;
    exec(argv[0], argv);
  });
  throw StateError('Could not launch $script');
}

Future<void> main(List<String> args) async {
  if (isMetalWindowHost) {
    await runMetalApplication(() => _render(args));
  } else if (args.contains('--headless')) {
    await _render(args);
  } else {
    _launch(args);
  }
}

Future<void> _render(List<String> args) async {
  final resources = File(
    Platform.resolvedExecutable,
  ).uri.resolve('../Resources/');
  final engine = isMetalWindowHost
      ? resources.resolve('scene3d/')
      : (await Isolate.resolvePackageUri(
          Uri.parse('package:scene3d/scene.dart'),
        ))!.resolve('../');
  final backend = installMetal(
    root: isMetalWindowHost ? Directory.fromUri(resources) : Directory.current,
    engine: Directory.fromUri(engine),
  );
  print('Metal: ${backend.deviceName}');
  await Scene.preload();
  final model = Orrery();
  final scene = model.scene;
  var last = Duration.zero;
  Future<void> draw(ExternalRenderTarget target, Duration elapsed) async {
    final dt = (elapsed - last).inMicroseconds / 1e6;
    last = elapsed;
    scene.update(dt.clamp(0, .1));
    model.animate(elapsed.inMicroseconds / 1e6);
    final group = RenderViewGroup([
      RenderView(camera: model.camera, externalTarget: target),
    ]);
    final frame = scene.renderViewsToTargets([group]);
    await frame.whenGpuDone;
    if (frame.skipped) throw StateError('Engine was not ready for the frame');
  }

  try {
    if (args.contains('--headless')) {
      final target = ExternalRenderTarget.allocate(
        width: width,
        height: height,
      );
      try {
        await draw(target, Duration.zero);
        final bytes = await backend.readTextureAsync(target.color);
        final image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: bytes.buffer,
          numChannels: 4,
        );
        final file = File('.dart_tool/orrery.png');
        await file.writeAsBytes(img.encodePng(image));
        print('Rendered ${file.path}');
      } finally {
        backend.host.releaseTexture(target.color);
      }
    } else {
      final limit = args.where((a) => a.startsWith('--frames=')).firstOrNull;
      await runMetalWindow(
        backend: backend,
        title: 'Orrery  ·  Scene on Metal',
        width: width,
        height: height,
        frameLimit: limit == null ? null : int.parse(limit.split('=').last),
        draw: (color, elapsed) =>
            draw(ExternalRenderTarget.texture(color), elapsed),
      );
    }
  } finally {
    scene.dispose();
  }
}
