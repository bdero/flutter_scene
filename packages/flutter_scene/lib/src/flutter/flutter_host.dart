import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart'
    show WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_scene/src/base/assets.dart';
import 'package:flutter_scene/src/base/foundation.dart' as base;
import 'package:flutter_scene/src/base/host.dart';
import 'package:flutter_scene/src/flutter/asset_bundle_source.dart';
import 'package:flutter_scene/src/flutter/native_backend_stub.dart'
    if (dart.library.io) 'package:flutter_scene/src/flutter/native_backend_io.dart';
import 'package:flutter_scene/src/flutter/web_interop_stub.dart'
    if (dart.library.js_interop) 'package:flutter_scene/src/flutter/web_interop_web.dart';
import 'package:flutter_scene/src/fscene/realize/builtin_codecs.dart';
import 'package:flutter_scene/src/fscene/realize/ui_codecs.dart';
import 'package:flutter_scene/src/gpu/shared/encoded_image_types.dart'
    show fitWithin;

/// Flutter as the engine's host.
final class FlutterSceneHost extends SceneHost {
  const FlutterSceneHost();

  @override
  AssetSource get assets => AssetBundleSource.of(rootBundle);

  @override
  Future<ui.Image> decodeImage(
    Uint8List encoded, {
    int? maxWidth,
    int? maxSize,
  }) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(encoded);
    // Not ImageDescriptor, which the web engine does not implement.
    final codec = await ui.instantiateImageCodecWithSize(
      buffer,
      getTargetSize: (width, height) {
        if (maxSize != null) {
          final (fitWidth, fitHeight) = fitWithin(width, height, maxSize);
          return ui.TargetImageSize(width: fitWidth, height: fitHeight);
        }
        if (maxWidth != null && width > maxWidth) {
          return ui.TargetImageSize(width: maxWidth);
        }
        return ui.TargetImageSize(width: width, height: height);
      },
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  @override
  double get devicePixelRatio =>
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1.0;

  @override
  bool get framesEnabled => SchedulerBinding.instance.framesEnabled;

  @override
  Future<void> nextFrame() {
    final binding = SchedulerBinding.instance;
    binding.scheduleFrame();
    return binding.endOfFrame;
  }

  // Asset loading already went through the root bundle by the time the
  // engine asks, so a widgets binding exists.
  @override
  void addMemoryPressureListener(VoidCallback listener) =>
      WidgetsBinding.instance.addObserver(_MemoryPressureObserver(listener));

  @override
  Duration? get paintingFrameTimeStamp {
    final scheduler = SchedulerBinding.instance;
    return scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks
        ? scheduler.currentSystemFrameTimeStamp
        : null;
  }
}

class _MemoryPressureObserver with WidgetsBindingObserver {
  _MemoryPressureObserver(this.listener);

  final VoidCallback listener;

  @override
  void didHaveMemoryPressure() => listener();
}

/// Connects the engine to Flutter.
/// {@category Widgets}
abstract final class FlutterScene {
  /// Installs Flutter as the engine's host, once.
  ///
  /// Flutter runs this before `main` in an app's root isolate, so most code
  /// never calls it. Call it first in a background isolate, or anywhere else
  /// the engine reports that no host is installed.
  static void ensureInitialized() {
    if (isSceneHostInstalled) return;
    installSceneHost(const FlutterSceneHost());
    installFlutterWebInterop();
    installNativeGpuBackend();
    hostComponentCodecRegistrars.add(
      (registry) => registry
        ..register(WidgetCodec())
        ..register(SemanticsCodec()),
    );
    base.debugPrintSink = (message) => debugPrint(message);
    base.engineErrorReporter = (error, stack, context) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'flutter_scene',
          context: context == null ? null : ErrorDescription(context),
        ),
      );
    };
    base.hostPlatformResolver = () => switch (defaultTargetPlatform) {
      TargetPlatform.android => base.HostPlatform.android,
      TargetPlatform.fuchsia => base.HostPlatform.fuchsia,
      TargetPlatform.iOS => base.HostPlatform.iOS,
      TargetPlatform.linux => base.HostPlatform.linux,
      TargetPlatform.macOS => base.HostPlatform.macOS,
      TargetPlatform.windows => base.HostPlatform.windows,
    };
  }

  /// Flutter's plugin registrant calls this at startup.
  static void registerWith() => ensureInitialized();
}
