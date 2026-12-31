/// The WebGL2 implementation of the web GPU shim.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:web/web.dart' as web;
import '../host_images.dart';

import '../../../generated_assets/generated_asset_fetch_web.dart';
import 'package:scene_core/src/gpu/shared/half_float.dart';
import '../../shared/context_loss.dart';
import '../../shared/encoded_image_types.dart';
import '../../shared/glsl_transpile.dart';
import '../../shared/external_target.dart';
import '../../shared/gpu_capabilities.dart';
import '../../shared/gpu_validation.dart';
import '../../shared/gpu_validation_targets.dart';
import '../../shared/live_objects.dart';
import '../../shared/shader_library_sources.dart';
import '../../api/_gpu.dart';
import '../bitmap_presentation.dart';
import '../retained_contents.dart';
import '../shader_bundle.dart' as fb;

part 'backend.dart';
part 'buffer.dart';
part 'command_buffer.dart';
part 'encoded_image.dart';
part 'gpu_context.dart';
part 'host.dart';
part 'mip_generator.dart';
part 'render_pass.dart';
part 'render_pipeline.dart';
part 'shader.dart';
part 'shader_library.dart';
part 'surface.dart';
part 'texture.dart';
