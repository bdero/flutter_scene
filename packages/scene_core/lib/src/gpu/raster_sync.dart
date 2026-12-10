import 'dart:async';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/host.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// Waits, without blocking Dart, until the raster thread has worked through
/// everything submitted so far.
///
/// On the OpenGL ES backend, Flutter GPU does not execute a command buffer
/// where it is submitted: `CommandBuffer.submit` posts the encode and the
/// reactor flush to the raster thread, and calls back on the UI thread once
/// that has run. An empty command buffer is therefore a cheap rendezvous, its
/// completion meaning the raster thread is past everything queued before it.
///
/// Two places need that:
///
///  * before the draws that compile pipelines.
///    `flutter::gpu::RenderPass::GetOrCreatePipeline`
///    (`flutter/lib/gpu/render_pass.cc`) posts pipeline creation to the raster
///    thread on GLES and **blocks the calling thread** on the result, warning
///    in its own comment that it "could hang the UI thread long enough to miss
///    a frame". Awaiting the raster thread first turns that block into an
///    await, so the round trip lands on an idle thread.
///
///  * between large batches of GPU passes, so one submission does not hand the
///    driver more work than the display pipeline can absorb before its next
///    present.
///
/// Other backends complete asynchronously after the GPU work retires. The
/// caller resumes without blocking the thread.
///
/// Completes immediately rather than throwing when there is no GPU context
/// yet, and gives up after [timeout] rather than hanging on a backend that
/// never reports completion.
///
/// The engine reports completion in real time, so [timeout]'s timer runs in
/// the root zone. A zone with its own clock, such as a widget test's fake
/// clock, neither owns that timer nor fires it early, so a test that ends
/// before the engine answers leaves no timer of its own pending.
Future<void> awaitRasterThread({
  Duration timeout = const Duration(seconds: 2),
}) {
  final completer = Completer<void>();
  Timer? giveUp;
  void done() {
    giveUp?.cancel();
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  try {
    gpu.gpuContext.createCommandBuffer().submit(
      completionCallback: (_) => done(),
    );
  } catch (_) {
    // No context, or a backend that cannot submit an empty command buffer.
    // Neither needs the rendezvous.
    done();
  }
  if (!completer.isCompleted) {
    giveUp = Zone.root.createTimer(timeout, done);
  }
  return completer.future;
}

/// Whether [awaitGpuReady] has completed on Android, so the raster thread has
/// held a GL context at least once.
bool _gpuSeenReady = false;

bool get _gatesGpuWork => !kIsWeb && hostPlatform == HostPlatform.android;

/// Waits until GPU work recorded outside a frame can run.
///
/// Before Flutter 3.53, a draw that builds a pipeline on Android's OpenGL ES
/// backend blocks the UI thread until the raster thread has built it, which
/// the raster thread cannot do while it has no GL context: before the app has
/// a surface, or while the screen is off. Nothing wakes either thread again
/// (flutter/flutter#193890). That backend holds an empty command buffer's
/// completion until the raster thread next issues GL calls, so on Android
/// this submits one, and again with backoff since nothing may make the raster
/// thread issue any before the first frame, and waits with no timeout however
/// long the app goes without a surface. Elsewhere it completes at once.
///
/// It cannot help a device whose engine drops the context after every frame,
/// where any new pipeline hangs.
// TODO(gles-surfaceless-draw): Remove once the minimum Flutter includes
// flutter/flutter#194882 (3.53), which records draws without blocking on the
// raster thread.
Future<void> awaitGpuReady() {
  if (!_gatesGpuWork) {
    return Future<void>.value();
  }
  return _pendingGpuReady ??= _waitForGpu().whenComplete(
    () => _pendingGpuReady = null,
  );
}

Future<void>? _pendingGpuReady;

Future<void> _waitForGpu() {
  final completer = Completer<void>();
  Timer? retry;
  void done() {
    retry?.cancel();
    _gpuSeenReady = true;
    if (!completer.isCompleted) {
      completer.complete();
    }
  }

  void submit() {
    try {
      gpu.gpuContext.createCommandBuffer().submit(
        completionCallback: (_) => done(),
      );
    } catch (_) {
      // No context to wait for.
      done();
    }
  }

  var delay = const Duration(milliseconds: 50);
  var waited = Duration.zero;
  var warned = false;
  void scheduleRetry() {
    retry = Zone.root.createTimer(delay, () {
      if (completer.isCompleted) return;
      waited += delay;
      if (!warned && waited >= const Duration(seconds: 5)) {
        warned = true;
        debugPrint(
          'flutter_scene: waiting for the GPU, which is unavailable until the '
          'app has a surface.',
        );
      }
      submit();
      if (completer.isCompleted) return;
      if (delay < const Duration(seconds: 1)) delay *= 2;
      scheduleRetry();
    });
  }

  submit();
  if (!completer.isCompleted) {
    scheduleRetry();
  }
  return completer.future;
}

/// Whether GPU work recorded outside a frame can run now without first
/// awaiting [awaitGpuReady]. Always true outside Android.
bool get gpuReadyForWorkOutsideFrame =>
    !_gatesGpuWork ||
    (_gpuSeenReady && isSceneHostInstalled && sceneHost.framesEnabled);

/// Paces a producer against presented frames.
///
/// One pacer per producer (one radiance fill), because the degradation below
/// is a statement about this fill's lifetime, not about the process.
class FramePacer {
  /// Set when a frame failed to arrive inside the timeout. Nothing is going to
  /// pace this fill, and making every later step wait out its own timeout
  /// would turn a paced fill into one long stall, so the rest of it runs on
  /// the raster rendezvous alone. Scoped to this pacer, so a later fill starts
  /// out willing to wait again.
  bool _framesStalled = false;

  /// Waits for one whole frame to go through the pipeline, so a batch of GPU
  /// passes submitted before it is paced by the display instead of piling up.
  ///
  /// [awaitRasterThread] only says that the raster thread has *encoded* and
  /// submitted the GL commands. On GLES `CommandBuffer.submit` posts the
  /// reactor flush and calls back as soon as it has run, long before the GPU
  /// has executed anything. There is no GPU-completion signal exposed to Dart,
  /// so the thing to wait on is a frame: a frame cannot be presented until the
  /// GPU has finished the work queued ahead of it, and the engine will not let
  /// the UI thread run more than a frame ahead of the raster thread.
  ///
  /// Skips the wait while the embedder has frames disabled (backgrounded, or
  /// the screen off), where waiting would only burn the timeout. That check is
  /// re-read every step, so a fill that spans a resume goes back to pacing on
  /// its own.
  Future<void> awaitFrame({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (_framesStalled || !isSceneHostInstalled || !sceneHost.framesEnabled) {
      await awaitGpuReady();
      return awaitRasterThread(timeout: timeout);
    }
    var timedOut = false;
    await sceneHost.nextFrame().timeout(
      timeout,
      onTimeout: () {
        timedOut = true;
      },
    );
    if (timedOut) {
      _framesStalled = true;
    }
    await awaitRasterThread(timeout: timeout);
  }
}
