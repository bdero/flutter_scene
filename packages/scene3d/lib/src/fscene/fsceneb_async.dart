import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene/scene.dart';

/// Parses a `.fsceneb` container from [bytes] on a background isolate.
///
/// The asynchronous counterpart of [readFsceneb]. Payload chunks are gzipped,
/// so a texture-heavy container can take hundreds of milliseconds to inflate;
/// this keeps that off the calling isolate's frames. Only [bytes] is copied in,
/// and the parsed document is transferred back rather than copied.
///
/// The web has no isolate to move the work to. It parses inline, through
/// [readFscenebDeferred].
/// {@category Assets and loading}
Future<SceneDocument> readFscenebAsync(Uint8List bytes) => kIsWeb
    ? readFscenebDeferred(bytes)
    : compute(readFsceneb, bytes, debugLabel: 'readFsceneb');
