import 'dart:convert';
import 'dart:typed_data';

const int _lf = 0x0A;
const int _cr = 0x0D;
const int _space = 0x20;
const int _plus = 0x2B;
const int _minus = 0x2D;
const int _dot = 0x2E;
const int _zero = 0x30;
const int _backslash = 0x5C;
const int _lowerE = 0x65;

// Every entry is exactly representable, so one multiply or divide by them
// rounds correctly for mantissas below 2^53.
const List<double> _powersOfTen = [
  1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, //
  1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
];

/// A cursor over text held as bytes, parsing numbers without allocating
/// strings.
class AsciiScanner {
  AsciiScanner(
    this.bytes, {
    required this.format,
    int start = 0,
    this.line = 1,
    this.continuations = false,
  }) : pos = start,
       end = bytes.length;

  final Uint8List bytes;

  /// The format name error messages lead with.
  final String format;

  /// Whether a backslash before a line break joins the next line.
  final bool continuations;

  /// One past the last readable byte.
  final int end;

  /// The next byte to read.
  int pos;

  /// The one-based line [pos] is on.
  int line;

  bool get isAtEnd => pos >= end;

  /// Whether [pos] sits on a line feed or the end of the input.
  bool get isAtLineEnd => pos >= end || bytes[pos] == _lf;

  FormatException error(String message) =>
      FormatException('$format parse error on line $line, $message');

  /// Skips blanks within a line, and joined line breaks when
  /// [continuations] is set.
  void skipInlineSpace() {
    final bytes = this.bytes;
    final end = this.end;
    var p = pos;
    while (p < end) {
      final c = bytes[p];
      if (c <= _space && c != _lf) {
        p++;
        continue;
      }
      if (c != _backslash || !continuations) break;
      var q = p + 1;
      if (q < end && bytes[q] == _cr) q++;
      if (q >= end || bytes[q] != _lf) break;
      line++;
      p = q + 1;
    }
    pos = p;
  }

  /// Skips blanks and line breaks.
  void skipWhitespace() {
    final bytes = this.bytes;
    final end = this.end;
    var p = pos;
    while (p < end) {
      final c = bytes[p];
      if (c > _space) break;
      if (c == _lf) line++;
      p++;
    }
    pos = p;
  }

  /// Moves past the next line feed, following joined lines when
  /// [continuations] is set.
  void skipLine() {
    final bytes = this.bytes;
    final end = this.end;
    final from = pos;
    var p = from;
    while (p < end) {
      if (bytes[p++] != _lf) continue;
      line++;
      if (!continuations) break;
      var q = p - 2;
      if (q >= from && bytes[q] == _cr) q--;
      if (q < from || bytes[q] != _backslash) break;
    }
    pos = p;
  }

  /// The end of the run of non-blank bytes at [pos], without consuming it.
  int scanToken() {
    final bytes = this.bytes;
    final end = this.end;
    var p = pos;
    while (p < end && bytes[p] > _space) {
      p++;
    }
    return p;
  }

  /// Whether the bytes in `[start, tokenEnd)` spell [lowercase], ignoring
  /// case.
  bool tokenIs(int start, int tokenEnd, String lowercase) {
    if (tokenEnd - start != lowercase.length) return false;
    for (var i = 0; i < lowercase.length; i++) {
      if ((bytes[start + i] | 0x20) != lowercase.codeUnitAt(i)) return false;
    }
    return true;
  }

  /// The text in `[start, tokenEnd)`.
  String text(int start, int tokenEnd) => utf8.decode(
    Uint8List.sublistView(bytes, start, tokenEnd),
    allowMalformed: true,
  );

  /// The rest of the line with surrounding blanks trimmed. Leaves [pos] on
  /// the line feed.
  String restOfLine() {
    skipInlineSpace();
    final start = pos;
    var p = start;
    while (p < end && bytes[p] != _lf) {
      p++;
    }
    pos = p;
    while (p > start && bytes[p - 1] <= _space) {
      p--;
    }
    return text(start, p);
  }

  /// Reads a decimal integer with an optional sign.
  int readInt() {
    final bytes = this.bytes;
    final end = this.end;
    var p = pos;
    var negative = false;
    if (p < end) {
      final c = bytes[p];
      if (c == _minus) {
        negative = true;
        p++;
      } else if (c == _plus) {
        p++;
      }
    }
    final digitsStart = p;
    var value = 0;
    while (p < end) {
      final d = bytes[p] - _zero;
      if (d < 0 || d > 9) break;
      value = value * 10 + d;
      p++;
    }
    final digits = p - digitsStart;
    if (digits == 0) throw error('expected an integer');
    if (digits > 15) throw error('integer is out of range');
    pos = p;
    return negative ? -value : value;
  }

  /// Reads an integer, accepting a float spelling such as `3.0` by
  /// truncating it.
  int readIntLenient() {
    final bytes = this.bytes;
    final end = this.end;
    final start = pos;
    var p = start;
    var negative = false;
    if (p < end) {
      final c = bytes[p];
      if (c == _minus) {
        negative = true;
        p++;
      } else if (c == _plus) {
        p++;
      }
    }
    final digitsStart = p;
    var value = 0;
    while (p < end) {
      final d = bytes[p] - _zero;
      if (d < 0 || d > 9) break;
      value = value * 10 + d;
      p++;
    }
    final digits = p - digitsStart;
    if (digits > 0 && digits <= 15 && (p >= end || bytes[p] <= _space)) {
      pos = p;
      return negative ? -value : value;
    }
    final asDouble = readDouble();
    if (!asDouble.isFinite) throw error('expected an integer');
    return asDouble.truncate();
  }

  /// Reads a decimal float with an optional fraction and exponent.
  double readDouble() {
    final bytes = this.bytes;
    final end = this.end;
    final start = pos;
    var p = start;
    var negative = false;
    if (p < end) {
      final c = bytes[p];
      if (c == _minus) {
        negative = true;
        p++;
      } else if (c == _plus) {
        p++;
      }
    }

    // Up to 15 significant digits accumulate exactly in an integer on every
    // platform. Digits past that only shift the exponent.
    var mantissa = 0;
    var significant = 0;
    var exponent = 0;
    var anyDigits = false;
    var exact = true;
    while (p < end) {
      final d = bytes[p] - _zero;
      if (d < 0 || d > 9) break;
      anyDigits = true;
      if (significant < 15) {
        mantissa = mantissa * 10 + d;
        if (mantissa != 0) significant++;
      } else {
        exponent++;
        if (d != 0) exact = false;
      }
      p++;
    }
    if (p < end && bytes[p] == _dot) {
      p++;
      while (p < end) {
        final d = bytes[p] - _zero;
        if (d < 0 || d > 9) break;
        anyDigits = true;
        if (significant < 15) {
          mantissa = mantissa * 10 + d;
          exponent--;
          if (mantissa != 0) significant++;
        } else if (d != 0) {
          exact = false;
        }
        p++;
      }
    }
    if (!anyDigits) return _readSpecialDouble(start);

    if (p < end && (bytes[p] | 0x20) == _lowerE) {
      var q = p + 1;
      var exponentNegative = false;
      if (q < end) {
        final c = bytes[q];
        if (c == _minus) {
          exponentNegative = true;
          q++;
        } else if (c == _plus) {
          q++;
        }
      }
      final exponentStart = q;
      var e = 0;
      while (q < end) {
        final d = bytes[q] - _zero;
        if (d < 0 || d > 9) break;
        if (e < 100000) e = e * 10 + d;
        q++;
      }
      if (q > exponentStart) {
        exponent += exponentNegative ? -e : e;
        p = q;
      }
    }

    pos = p;
    if (!exact || exponent > 22 || exponent < -22) {
      final value = double.tryParse(String.fromCharCodes(bytes, start, p));
      if (value == null) throw error('expected a number');
      return value;
    }
    final double value;
    if (exponent == 0) {
      value = mantissa.toDouble();
    } else if (exponent < 0) {
      value = mantissa / _powersOfTen[-exponent];
    } else {
      value = mantissa * _powersOfTen[exponent];
    }
    return negative ? -value : value;
  }

  // Handles the nan and inf spellings, the only numbers with no digits.
  double _readSpecialDouble(int start) {
    final tokenEnd = scanToken();
    var p = start;
    var negative = false;
    if (p < tokenEnd && (bytes[p] == _minus || bytes[p] == _plus)) {
      negative = bytes[p] == _minus;
      p++;
    }
    if (tokenIs(p, tokenEnd, 'nan')) {
      pos = tokenEnd;
      return double.nan;
    }
    if (tokenIs(p, tokenEnd, 'inf') || tokenIs(p, tokenEnd, 'infinity')) {
      pos = tokenEnd;
      return negative ? double.negativeInfinity : double.infinity;
    }
    throw error('expected a number');
  }
}
