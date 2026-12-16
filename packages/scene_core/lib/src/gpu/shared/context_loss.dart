import '../../base/listenable.dart';

/// Set by the active backend once its graphics context or device is lost.
final SceneValueNotifier<bool> contextLossNotifier = SceneValueNotifier(false);

/// Whether the browser has taken away the graphics context the engine draws
/// with, after a GPU reset, under memory pressure, or because the page opened
/// too many contexts.
///
/// Scenes draw nothing from then on, and loading the page again is the only
/// way back, so listen here to offer that. Always false on native platforms.
// TODO(webgpu-device-loss): recreate the context and every resource in it, and
// turn this back to false.
/// {@category Rendering}
SceneValueListenable<bool> get graphicsContextLost => contextLossNotifier;
