import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene_core/src/gpu/impeller/impeller_backend.dart';

/// Makes Impeller, through Flutter GPU, the engine's GPU backend.
void installNativeGpuBackend() =>
    gpu.installGpuBackend(createImpellerBackend());
