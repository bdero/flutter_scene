/// What the engine needs from the program it runs inside.
library;

import 'dart:async';
import 'dart:typed_data';

import 'assets.dart';

/// The services a host provides to the engine.
///
/// Flutter is one host. A browser page and a headless process are others.
/// Exactly one is installed per isolate, before the engine loads an asset or
/// presents a frame.
abstract class SceneHost {
  const SceneHost();

  /// The host's own assets.
  AssetSource get assets;

  /// Decodes an encoded image (PNG, JPEG and whatever else the host reads)
  /// into one of the host's own images, the kind its GPU backend uploads
  /// and reads back.
  ///
  /// With [maxWidth], an image wider than that is decoded scaled down to it,
  /// keeping its aspect ratio. With [maxSize], a larger image is scaled down
  /// so its longest side fits. A smaller image is never scaled up. Throws
  /// when the bytes are not an image the host can decode.
  Future<Object> decodeImage(Uint8List encoded, {int? maxWidth, int? maxSize});

  /// Physical pixels per logical pixel on the display. A render call that
  /// names no pixel ratio uses this.
  double get devicePixelRatio => 1.0;

  /// The time stamp of the display frame being painted right now, or null
  /// outside of one. Scenes painted in the same display frame pace together
  /// by it.
  Duration? get paintingFrameTimeStamp => null;

  /// Whether the host is producing frames. False while it is in the
  /// background or has no display, where [nextFrame] would not complete.
  bool get framesEnabled => false;

  /// Asks for a frame and completes once it has gone through the host's
  /// pipeline. Work submitted before it is then paced by the display.
  Future<void> nextFrame() => Future<void>.value();

  /// Calls [callback] once the display frame being produced now has been
  /// built, or the next one when none is. A host with no frame pipeline
  /// calls it from the event loop.
  void afterFrame(void Function() callback) => Timer.run(callback);

  /// Calls [listener] whenever the platform reports it is short of memory.
  /// A host with no such signal never calls it.
  ///
  /// Returns false when the host cannot register yet, such as before its
  /// platform binding exists, and the engine asks again later.
  bool addMemoryPressureListener(void Function() listener) => true;
}

SceneHost? _host;

/// Whether a host is installed.
bool get isSceneHostInstalled => _host != null;

const sceneNotInitializedMessage =
    'Flutter Scene was not initialized. Flutter normally initializes it '
    'before main(). In a custom embedder, test harness, or background '
    'isolate, call FlutterScene.ensureInitialized() first.';

/// The installed host. Throws when there is none.
SceneHost get sceneHost =>
    _host ?? (throw StateError(sceneNotInitializedMessage));

/// Installs [host]. A second install replaces the first, which a test uses
/// to substitute a fake.
void installSceneHost(SceneHost host) => _host = host;
