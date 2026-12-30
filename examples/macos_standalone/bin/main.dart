import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:scene3d/scene.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/column_field.dart' show fieldSide;
import 'package:stress_scenes/orrery.dart';
import 'package:stress_scenes/instanced_city.dart';

import 'field.dart';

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
    optimizations: MetalOptimization.values,
    root: isMetalWindowHost ? Directory.fromUri(resources) : Directory.current,
    engine: Directory.fromUri(engine),
  );
  print('Metal: ${backend.deviceName}');
  final city = args.contains('--city');
  final gpuDriven = city || args.contains('--gpu-driven');
  final instanced = city && args.contains('--instanced');
  final useGpu = !args.contains('--cpu');
  final name = instanced
      ? 'InstancedCity'
      : city
      ? 'City'
      : gpuDriven
      ? 'Field'
      : 'Orrery';
  final GpuField? field;
  final Orrery? model;
  final InstancedCity? towers;
  if (instanced) {
    await Scene.preload(compute: useGpu);
    final visibility = cityVisibility(args);
    towers = InstancedCity(gpuCulling: useGpu, visibility: visibility);
    if (visibility != null) print('City visibility: ${visibility.name}');
    print('${towers.count} lots, ${useGpu ? "GPU" : "CPU"} culling');
    field = null;
    model = null;
  } else if (gpuDriven) {
    towers = null;
    await gpu.initializeGpuBackend();
    field = await GpuField.create(
      backend,
      width,
      height,
      side: city || args.contains('--stress') ? fieldSide : 256,
      city: city,
    );
    field.fly = args.contains('--fly');
    model = null;
  } else {
    await Scene.preload();
    towers = null;
    model = Orrery();
    field = null;
  }
  var last = Duration.zero;
  Future<void> draw(gpu.Texture color, Duration elapsed) async {
    if (field != null) return field.draw(color, elapsed);
    final scene = towers?.scene ?? model!.scene;
    final dt = (elapsed - last).inMicroseconds / 1e6;
    last = elapsed;
    scene.update(dt.clamp(0, .1));
    (towers?.animate ?? model!.animate)(elapsed.inMicroseconds / 1e6);
    final group = RenderViewGroup([
      RenderView(
        camera: towers?.camera ?? model!.camera,
        externalTarget: ExternalRenderTarget.texture(color),
      ),
    ]);
    final frame = scene.renderViewsToTargets([group]);
    await frame.whenGpuDone;
    towers?.checkDraw();
    if (frame.skipped) throw StateError('Engine was not ready for the frame');
  }

  try {
    if (args.contains('--headless')) {
      final target = ExternalRenderTarget.allocate(
        width: width,
        height: height,
      );
      try {
        await backend.runFrame(() => draw(target.color, Duration.zero));
        if (field != null) {
          print('${await field.readCount()} / ${field.count} visible');
        }
        final bytes = await backend.readTextureAsync(target.color);
        final image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: bytes.buffer,
          numChannels: 4,
        );
        final file = File('.dart_tool/${name.toLowerCase()}.png');
        await file.writeAsBytes(img.encodePng(image));
        print('Rendered ${file.path}');
      } finally {
        backend.host.releaseTexture(target.color);
      }
    } else {
      final limit = args.where((a) => a.startsWith('--frames=')).firstOrNull;
      await runMetalWindow(
        backend: backend,
        title: '$name  ·  Scene on Metal',
        width: width,
        height: height,
        frameLimit: limit == null ? null : int.parse(limit.split('=').last),
        draw: draw,
      );
    }
  } finally {
    field?.dispose();
    model?.scene.dispose();
    towers?.scene.dispose();
  }
}
