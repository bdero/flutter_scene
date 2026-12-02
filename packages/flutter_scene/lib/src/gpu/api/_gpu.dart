/// The GPU interface the engine draws through, and the entry points that
/// reach the active backend. Impeller implements it on native. On web it is
/// WebGL2 by default, or WebGPU with
/// `--dart-define=flutter_scene.webgpu=true`.
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:meta/meta.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../shared/encoded_image_types.dart';
import '../shared/external_target.dart';
import '../shared/gpu_capabilities.dart';
import '../shared/gpu_compute_limits.dart';
import 'platform_backend_stub.dart'
    if (dart.library.io) '../impeller/impeller_backend.dart'
    if (dart.library.js_interop) '../web/platform_backend.dart';

part 'backend.dart';
part 'formats.dart';
part 'host_buffer.dart';
part 'surface_frame.dart';
part 'types.dart';
part 'vertex_layout.dart';
