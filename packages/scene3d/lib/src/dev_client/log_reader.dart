/// Reads an instance's app log as it grows.
library;

import 'dart:convert';
import 'dart:io';

/// Reads complete lines from a log file, remembering where it stopped.
class LogReader {
  LogReader(this.file);

  final File file;
  int _offset = 0;
  final List<int> _partial = [];

  /// Skips everything written so far.
  void skipToEnd() {
    _partial.clear();
    try {
      _offset = file.lengthSync();
    } on FileSystemException {
      _offset = 0;
    }
  }

  /// Whether the log still exists. It is removed when its app exits.
  bool get exists => file.existsSync();

  /// The complete lines written since the last read. A line still being
  /// written is held back until its line ending arrives.
  List<String> readNew() {
    final List<int> bytes;
    try {
      final length = file.lengthSync();
      if (length <= _offset) return const [];
      final handle = file.openSync();
      try {
        handle.setPositionSync(_offset);
        bytes = handle.readSync(length - _offset);
      } finally {
        handle.closeSync();
      }
    } on FileSystemException {
      return const [];
    }
    _offset += bytes.length;
    final lines = <String>[];
    var start = 0;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != 0x0a) continue;
      _partial.addAll(bytes.sublist(start, i));
      if (_partial.isNotEmpty && _partial.last == 0x0d) _partial.removeLast();
      lines.add(utf8.decode(_partial, allowMalformed: true));
      _partial.clear();
      start = i + 1;
    }
    _partial.addAll(bytes.sublist(start));
    return lines;
  }
}
