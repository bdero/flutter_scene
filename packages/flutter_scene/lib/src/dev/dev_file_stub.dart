import 'dart:typed_data';

import 'package:scene_3d/src/dev/dev_error.dart';

/// Whether this platform can write files.
const bool canWriteDevFiles = false;

/// Fails, since this platform has no file system.
Future<void> writeDevFile(String path, Uint8List bytes) =>
    throw const SceneDevException(
      SceneDevException.unsupported,
      'This platform cannot write files.',
      hint: 'Call without "path" to get the bytes in the result.',
    );
