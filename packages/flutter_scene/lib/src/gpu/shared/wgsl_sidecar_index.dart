import 'dart:convert';
import 'dart:typed_data';

/// Byte-range index over a format-2 `.wgsl.json` sidecar.
///
/// Scanning UTF-8 bytes up front records only each shader's `[start, end)`
/// byte span under `"shaders"`, avoiding full-document `jsonDecode` and
/// UTF-16 string retention for shaders the app never compiles.
final class WgslSidecarIndex {
  WgslSidecarIndex._(this._bytes, this._ranges);

  /// Indexes UTF-8 [bytes] of a format-2 sidecar from [source].
  factory WgslSidecarIndex.fromUtf8(Uint8List bytes, {required String source}) {
    final scanner = _SidecarScanner(bytes, source);
    return scanner.parse();
  }

  /// Indexes a JSON string sidecar (used by tests).
  factory WgslSidecarIndex.fromJsonString(
    String sidecarJson, {
    required String source,
  }) => WgslSidecarIndex.fromUtf8(
    Uint8List.fromList(utf8.encode(sidecarJson)),
    source: source,
  );

  Uint8List? _bytes;
  final Map<String, (int, int)> _ranges;

  /// Number of shader entries still indexed.
  int get length => _ranges.length;

  /// Whether the raw UTF-8 buffer is still retained.
  bool get hasBytes => _bytes != null;

  /// Replaces this index's backing bytes and ranges in place (for hot reload).
  void replaceWith(WgslSidecarIndex next) {
    _bytes = next._bytes;
    _ranges
      ..clear()
      ..addAll(next._ranges);
  }

  /// Decodes the shader entry named [name], or returns null if absent.
  ///
  /// When [evict] is true, removes [name] from the index and drops the raw
  /// byte buffer once no entries remain.
  Map<String, Object?>? decodeEntry(String name, {bool evict = false}) {
    final range = evict ? _ranges.remove(name) : _ranges[name];
    final bytes = _bytes;
    if (range == null || bytes == null) return null;
    final slice = Uint8List.sublistView(bytes, range.$1, range.$2);
    if (evict && _ranges.isEmpty) {
      _bytes = null;
    }
    return (jsonDecode(utf8.decode(slice)) as Map).cast<String, Object?>();
  }
}

final class _SidecarScanner {
  _SidecarScanner(this._bytes, this._source);

  final Uint8List _bytes;
  final String _source;
  int _pos = 0;

  static const int _quote = 0x22;
  static const int _backslash = 0x5C;
  static const int _lbrace = 0x7B;
  static const int _rbrace = 0x7D;
  static const int _lbracket = 0x5B;
  static const int _rbracket = 0x5D;
  static const int _colon = 0x3A;
  static const int _comma = 0x2C;

  WgslSidecarIndex parse() {
    _skipWs();
    _expect(_lbrace);
    Object? format;
    Map<String, (int, int)>? ranges;

    _skipWs();
    if (_pos < _bytes.length && _bytes[_pos] != _rbrace) {
      while (true) {
        _skipWs();
        final key = _readString();
        _skipWs();
        _expect(_colon);
        _skipWs();
        if (key == 'format') {
          final (start, end) = _skipValue();
          format = jsonDecode(
            utf8.decode(Uint8List.sublistView(_bytes, start, end)),
          );
        } else if (key == 'shaders') {
          ranges = _scanShadersObject();
        } else {
          _skipValue();
        }
        _skipWs();
        if (_pos < _bytes.length && _bytes[_pos] == _comma) {
          _pos++;
          continue;
        }
        break;
      }
    }
    _expect(_rbrace);

    if (format != 2) {
      throw StateError(
        'The WGSL sidecar for "$_source" has format $format; this build reads '
        'format 2. Rebuild so the hook rewrites it.',
      );
    }
    if (ranges == null) {
      throw FormatException(
        'The WGSL sidecar for "$_source" is missing its "shaders" map.',
      );
    }
    return WgslSidecarIndex._(_bytes, ranges);
  }

  Map<String, (int, int)> _scanShadersObject() {
    _expect(_lbrace);
    final ranges = <String, (int, int)>{};
    _skipWs();
    if (_pos < _bytes.length && _bytes[_pos] != _rbrace) {
      while (true) {
        _skipWs();
        final name = _readString();
        _skipWs();
        _expect(_colon);
        _skipWs();
        ranges[name] = _skipValue();
        _skipWs();
        if (_pos < _bytes.length && _bytes[_pos] == _comma) {
          _pos++;
          continue;
        }
        break;
      }
    }
    _expect(_rbrace);
    return ranges;
  }

  void _skipWs() {
    final bytes = _bytes;
    final len = bytes.length;
    while (_pos < len) {
      final b = bytes[_pos];
      if (b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09) {
        _pos++;
      } else {
        break;
      }
    }
  }

  void _expect(int byte) {
    if (_pos >= _bytes.length || _bytes[_pos] != byte) {
      throw FormatException(
        'Unexpected token in WGSL sidecar "$_source" at byte $_pos.',
      );
    }
    _pos++;
  }

  String _readString() {
    final (start, end) = _scanString();
    // Fast path for ASCII keys without escapes.
    var escaped = false;
    for (var i = start + 1; i < end - 1; i++) {
      final b = _bytes[i];
      if (b == _backslash || b >= 0x80) {
        escaped = true;
        break;
      }
    }
    if (!escaped) {
      return String.fromCharCodes(_bytes, start + 1, end - 1);
    }
    return jsonDecode(utf8.decode(Uint8List.sublistView(_bytes, start, end)))
        as String;
  }

  (int, int) _scanString() {
    final start = _pos;
    _expect(_quote);
    final bytes = _bytes;
    final len = bytes.length;
    while (_pos < len) {
      final b = bytes[_pos++];
      if (b == _backslash) {
        if (_pos >= len) break;
        _pos++;
      } else if (b == _quote) {
        return (start, _pos);
      }
    }
    throw FormatException(
      'Unterminated string in WGSL sidecar "$_source" at byte $start.',
    );
  }

  (int, int) _skipValue() {
    final start = _pos;
    if (_pos >= _bytes.length) {
      throw FormatException(
        'Unexpected end of WGSL sidecar "$_source" at byte $_pos.',
      );
    }
    final b = _bytes[_pos];
    if (b == _quote) return _scanString();
    if (b == _lbrace || b == _lbracket) {
      var depth = 0;
      final bytes = _bytes;
      final len = bytes.length;
      while (_pos < len) {
        final c = bytes[_pos];
        if (c == _quote) {
          _scanString();
          continue;
        }
        _pos++;
        if (c == _lbrace || c == _lbracket) {
          depth++;
        } else if (c == _rbrace || c == _rbracket) {
          depth--;
          if (depth == 0) return (start, _pos);
        }
      }
      throw FormatException(
        'Unterminated container in WGSL sidecar "$_source" at byte $start.',
      );
    }
    final bytes = _bytes;
    final len = bytes.length;
    while (_pos < len) {
      final c = bytes[_pos];
      if (c == _comma ||
          c == _rbrace ||
          c == _rbracket ||
          c == 0x20 ||
          c == 0x0A ||
          c == 0x0D ||
          c == 0x09) {
        break;
      }
      _pos++;
    }
    return (start, _pos);
  }
}
