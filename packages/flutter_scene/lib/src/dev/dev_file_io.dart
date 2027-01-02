import 'dart:io';
import 'dart:typed_data';

import 'package:scene_3d/src/dev/dev_error.dart';

/// Whether this platform can write files.
const bool canWriteDevFiles = true;

/// Writes [bytes] to [path], creating its directory.
Future<void> writeDevFile(String path, Uint8List bytes) async {
  try {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  } on FileSystemException catch (error) {
    throw SceneDevException(
      SceneDevException.failed,
      'Could not write "$path". ${error.osError?.message ?? error.message}',
      hint:
          'The path is on the device the app runs on. Use an absolute path '
          'the app may write to, or call without "path".',
    );
  }
}
