// The internal GPU layer. The engine draws through the backend-neutral
// interface in `api/`, which Impeller implements on native (over
// `package:flutter_gpu`) and WebGL2 or WebGPU implement on web. flutter_scene
// imports this internally; the curated public surface lives in
// `package:flutter_scene/gpu.dart`.
export 'api/_gpu.dart';

// Platform-independent helpers.
export 'shared/context_loss.dart';
export 'shared/encoded_image_types.dart';
export 'shared/glsl_transpile.dart';
export 'shared/external_target.dart';
export 'shared/gpu_capabilities.dart';
export 'shared/gpu_compute_limits.dart';
export 'shared/gpu_texture_limits.dart';
