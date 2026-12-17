import '../../base/foundation.dart';
import '../../base/listenable.dart';

/// Set by the active backend while its graphics context or device is lost.
final SceneValueNotifier<bool> contextLossNotifier = SceneValueNotifier(false);

/// Whether the browser has taken away the graphics context the engine draws
/// with, after a GPU reset, under memory pressure, or because the page opened
/// too many contexts.
///
/// Scenes draw nothing while this is true. With [recoverLostGraphicsContext]
/// on, it turns false again once the engine has filled the context the browser
/// returned, or another in its place. That may never happen on a page out of
/// memory, so offer a reload after ten seconds or so. Always false on native
/// platforms.
// TODO(webgpu-device-loss): recover on WebGPU too, where this stays true.
/// {@category Rendering}
SceneValueListenable<bool> get graphicsContextLost => contextLossNotifier;

/// Whether the WebGL2 backend recovers from a lost graphics context.
///
/// On by default. The engine then keeps what it takes to upload meshes and
/// textures again, mostly in browser storage outside the app's heap. Set it
/// false before loading anything to save that storage, and a lost context
/// stays lost until the page reloads.
///
/// Contents the engine never had are not recovered. An app draws its own render
/// targets again when [graphicsContextLost] turns false, and a `LiveTexture`
/// is blank until its next frame.
/// {@category Rendering}
bool recoverLostGraphicsContext = true;

/// What the engine runs on a restored context, after uploads are back and
/// before [graphicsContextLost] turns false.
final List<void Function()> contextRestoredHooks = [];

/// Runs [contextRestoredHooks] and announces that drawing can resume.
void announceContextRestored() {
  for (final hook in contextRestoredHooks) {
    try {
      hook();
    } catch (error, stack) {
      reportEngineError(
        error,
        stack,
        context: 'while recovering the graphics context',
      );
    }
  }
  contextLossNotifier.value = false;
}
