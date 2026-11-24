/// The progression of glyphs within a shaped run.
enum ShapingDirection {
  /// No direction has been selected.
  invalid,

  /// Horizontal text progressing rightward.
  ltr,

  /// Horizontal text progressing leftward.
  rtl,

  /// Vertical text progressing downward.
  ttb,

  /// Vertical text progressing upward.
  btt;

  /// Whether text is horizontal.
  bool get isHorizontal => this == ltr || this == rtl;

  /// Whether text is vertical.
  bool get isVertical => this == ttb || this == btt;

  /// Whether text progresses backward.
  bool get isBackward => this == rtl || this == btt;

  /// Whether text progresses forward.
  bool get isForward => this == ltr || this == ttb;

  /// The opposite progression.
  ShapingDirection get reverse => switch (this) {
    ltr => rtl,
    rtl => ltr,
    ttb => btt,
    btt => ttb,
    invalid => invalid,
  };
}

/// Parses a direction by its first letter, ignoring case.
ShapingDirection parseDirection(String value) => value.isEmpty
    ? ShapingDirection.invalid
    : switch (value[0].toLowerCase()) {
        'l' => ShapingDirection.ltr,
        'r' => ShapingDirection.rtl,
        't' => ShapingDirection.ttb,
        'b' => ShapingDirection.btt,
        _ => ShapingDirection.invalid,
      };

/// Normalizes an ISO 15924 script, including registered script variants.
String? parseScriptTag(String value) {
  if (value.isEmpty || value.codeUnitAt(0) == 0) return null;
  final units = value.padRight(4).substring(0, 4).codeUnits;
  final normalized = String.fromCharCodes([
    units[0] & 0xdf,
    for (var i = 1; i < 4; i++) (units[i] & 0xdf) | 0x20,
  ]);
  const aliases = {
    'Aran': 'Arab',
    'Cyrs': 'Cyrl',
    'Geok': 'Geor',
    'Hans': 'Hani',
    'Hant': 'Hani',
    'Jamo': 'Hang',
    'Latf': 'Latn',
    'Latg': 'Latn',
    'Syre': 'Syrc',
    'Syrj': 'Syrc',
    'Syrn': 'Syrc',
  };
  if (aliases.containsKey(normalized)) return aliases[normalized];
  final c = normalized.codeUnits;
  return (c[0] & 0xe0) == 0x40 && c.skip(1).every((v) => (v & 0xe0) == 0x60)
      ? normalized
      : 'Zzzz';
}

/// Normalizes language letters and underscores, stopping at invalid input.
String? parseLanguage(String value) {
  if (value.isEmpty) return null;
  final out = StringBuffer();
  for (var c in value.codeUnits) {
    if (c >= 65 && c <= 90) c += 32;
    if (c == 95) c = 45;
    if (c != 45 && !(c >= 97 && c <= 122) && !(c >= 48 && c <= 57)) break;
    out.writeCharCode(c);
  }
  return out.toString();
}

/// Returns the usual horizontal direction for [script].
ShapingDirection getHorizontalDirection(String? script) {
  const rtl = {
    'Arab',
    'Hebr',
    'Syrc',
    'Thaa',
    'Cprt',
    'Khar',
    'Phnx',
    'Nkoo',
    'Lydi',
    'Avst',
    'Armi',
    'Phli',
    'Prti',
    'Sarb',
    'Orkh',
    'Samr',
    'Mand',
    'Merc',
    'Mero',
    'Mani',
    'Mend',
    'Nbat',
    'Narb',
    'Palm',
    'Phlp',
    'Hatr',
    'Adlm',
    'Rohg',
    'Sogo',
    'Sogd',
    'Elym',
    'Chrs',
    'Yezi',
    'Gara',
  };
  if (rtl.contains(script)) return ShapingDirection.rtl;
  if (const {'Hung', 'Ital', 'Runr', 'Tfng'}.contains(script)) {
    return ShapingDirection.invalid;
  }
  return ShapingDirection.ltr;
}

/// A requested OpenType feature and its half-open cluster range.
final class ShapingFeature {
  /// Creates a feature setting.
  const ShapingFeature(
    this.tag, {
    this.value = 1,
    this.start = 0,
    this.end = globalEnd,
  });

  /// The first cluster in a global feature.
  static const globalStart = 0;

  /// The exclusive end of a global feature.
  static const globalEnd = 0xffffffff;

  /// The four-character feature tag.
  final String tag;

  /// Zero disables the feature; positive values select an alternate.
  final int value;

  /// The inclusive first cluster.
  final int start;

  /// The exclusive last cluster.
  final int end;

  /// Whether the feature covers the entire run.
  bool get isGlobal => start == globalStart && end == globalEnd;

  /// Parses feature syntax, including quoted CSS settings and ranges.
  factory ShapingFeature.parse(String source) => _FeatureParser(source).parse();
}

final class _FeatureParser {
  _FeatureParser(this.source);
  final String source;
  int pos = 0;
  void skipSpaces() {
    while (pos < source.length && ' \f\n\r\t\u000b'.contains(source[pos])) {
      pos++;
    }
  }

  bool parseChar(String c) {
    skipSpaces();
    if (pos >= source.length || source[pos] != c) return false;
    pos++;
    return true;
  }

  int? parseUint32() {
    skipSpaces();
    final start = pos;
    while (pos < source.length && _isAlnum(source.codeUnitAt(pos))) {
      pos++;
    }
    final value = int.tryParse(source.substring(start, pos));
    if (value == null || value < 0 || value > 0xffffffff) {
      pos = start;
      return null;
    }
    return value;
  }

  Never fail() => throw FormatException('Invalid feature setting', source, pos);
  ShapingFeature parse() {
    var value = parseChar('-') ? 0 : 1;
    if (value != 0) parseChar('+');
    skipSpaces();
    var quote = '';
    if (pos < source.length && (source[pos] == "'" || source[pos] == '"')) {
      quote = source[pos++];
    }
    final tagStart = pos;
    while (pos < source.length &&
        !' \f\n\r\t\u000b=['.contains(source[pos]) &&
        source[pos] != quote) {
      pos++;
    }
    final length = pos - tagStart;
    if (length < 1 || length > 4) fail();
    final tag = source.substring(tagStart, pos).padRight(4);
    if (tag.codeUnits.any((v) => v > 0x7f)) fail();
    if (quote.isNotEmpty) {
      if (length != 4 || pos == source.length || source[pos] != quote) fail();
      pos++;
    }
    var start = 0, end = ShapingFeature.globalEnd;
    if (parseChar('[')) {
      final from = parseUint32();
      start = from ?? 0;
      if (parseChar(':') || parseChar(';')) {
        end = parseUint32() ?? end;
      } else if (from != null) {
        end = (start + 1) & 0xffffffff;
      }
      if (!parseChar(']')) fail();
    }
    final equals = parseChar('=');
    if (equals || pos < source.length) {
      final number = parseUint32();
      if (number != null) {
        value = number;
      } else {
        final start = pos;
        while (pos < source.length && _isAlpha(source.codeUnitAt(pos))) {
          pos++;
        }
        value = switch (source.substring(start, pos)) {
          'on' => 1,
          'off' => 0,
          _ => fail(),
        };
      }
    }
    skipSpaces();
    if (pos != source.length) fail();
    return ShapingFeature(tag, value: value, start: start, end: end);
  }
}

bool _isAlpha(int c) => (c >= 65 && c <= 90) || (c >= 97 && c <= 122);
bool _isAlnum(int c) => _isAlpha(c) || (c >= 48 && c <= 57);

/// A shaping request delegated to a later implementation stage.
final class ShapingNotSupported implements Exception {
  /// Records the supported deferral reason.
  const ShapingNotSupported(this.reason);

  /// The missing shaping component.
  final String reason;
  @override
  String toString() => reason;
}
