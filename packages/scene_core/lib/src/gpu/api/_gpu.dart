/// The GPU interface the engine draws through, and the entry points that
/// reach the active backend. On web the backend is WebGL2 by default, or
/// WebGPU with `--dart-define=flutter_scene.webgpu=true`. Elsewhere the host
/// installs one, which under Flutter is Impeller.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../shared/encoded_image_types.dart';
import '../shared/external_target.dart';
import '../shared/gpu_capabilities.dart';
import '../shared/gpu_compute_limits.dart';
import '../shared/gpu_texture_limits.dart';
import 'platform_backend_stub.dart'
    if (dart.library.js_interop) '../web/platform_backend.dart';

part 'backend.dart';
part 'formats.dart';
part 'host_buffer.dart';
part 'multi_draw.dart';
part 'surface_frame.dart';
part 'types.dart';
part 'vertex_layout.dart';
