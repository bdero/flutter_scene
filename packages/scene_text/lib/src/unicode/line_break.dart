import 'unicode_properties.dart';
import 'word_dictionary.dart';

/// An allowed line break before [index], measured in UTF-16 code units.
final class LineBreakOpportunity {
  /// Creates a line break at [index].
  const LineBreakOpportunity(this.index, {required this.mandatory});

  /// The UTF-16 index before which the next line may start.
  final int index;

  /// Whether a hard line separator or the end of text requires this break.
  final bool mandatory;
}

/// Unicode 18.0 default line breaks in the independent range [start], [end].
///
/// The final break is mandatory, including for an empty range. A surrogate
/// cut by a range endpoint is treated as an isolated code unit. Invalid
/// ranges throw [RangeError].
///
/// The default rules never break inside a run of a script written without
/// spaces, such as Thai. [dictionaries] add a break at each word boundary
/// they find in such a run and change nothing else.
List<LineBreakOpportunity> lineBreaks(
  String text, [
  int start = 0,
  int? end,
  List<WordDictionary> dictionaries = const [],
]) {
  final limit = RangeError.checkValidRange(start, end, text.length);
  final units = _lineUnits(text, start, limit);
  final breaks = <LineBreakOpportunity>[];
  var nonSpace = -1;
  var numericSuffix = false;
  var regionalCount = 0;

  // LB2. The first position has no break opportunity.
  for (var i = 1; i < units.length; i++) {
    final left = units[i - 1].type;
    final right = units[i].type;
    if (left != _Lb.space) nonSpace = i - 1;
    final numericBeforeLeft = numericSuffix;
    numericSuffix =
        left == _Lb.numeric ||
        (numericSuffix &&
            (left == _Lb.infixNumeric || left == _Lb.breakSymbols));
    regionalCount = left == _Lb.regionalIndicator ? regionalCount + 1 : 0;

    // LB4, LB5. CRLF is one hard separator.
    if (left == _Lb.carriageReturn && right == _Lb.lineFeed) continue;
    if (_hardBreak(left)) {
      breaks.add(LineBreakOpportunity(units[i].index, mandatory: true));
    } else if (_allowsLineBreak(
      units,
      i,
      nonSpace,
      numericSuffix,
      numericBeforeLeft,
      regionalCount,
    )) {
      breaks.add(LineBreakOpportunity(units[i].index, mandatory: false));
    }
  }
  // LB3. The end always terminates the last line.
  breaks.add(LineBreakOpportunity(limit, mandatory: true));
  if (dictionaries.isEmpty) return breaks;
  final words = dictionaryBreaks(text, start, limit, dictionaries);
  if (words.isEmpty) return breaks;
  final merged = <LineBreakOpportunity>[];
  var next = 0;
  for (final opportunity in breaks) {
    for (; next < words.length && words[next] <= opportunity.index; next++) {
      if (words[next] == opportunity.index) continue;
      merged.add(LineBreakOpportunity(words[next], mandatory: false));
    }
    merged.add(opportunity);
  }
  return merged;
}

typedef _Lb = LineBreakClass;

final class _LineUnit {
  _LineUnit(this.index, this.codePoint, this.type, this.endsWithZwj);

  final int index;
  final int codePoint;
  final _Lb type;
  bool endsWithZwj;

  GeneralCategory get category => UnicodeProperties.generalCategory(codePoint);

  bool get eastAsian => switch (UnicodeProperties.eastAsianWidth(codePoint)) {
    EastAsianWidth.fullwidth ||
    EastAsianWidth.wide ||
    EastAsianWidth.halfwidth => true,
    _ => false,
  };

  bool get aksara =>
      type == _Lb.aksara || type == _Lb.aksaraStart || codePoint == 0x25cc;
}

List<_LineUnit> _lineUnits(String text, int start, int end) {
  final units = <_LineUnit>[];
  for (var i = start; i < end;) {
    final index = i;
    var cp = text.codeUnitAt(i++);
    if (cp >= 0xd800 && cp <= 0xdbff && i < end) {
      final low = text.codeUnitAt(i);
      if (low >= 0xdc00 && low <= 0xdfff) {
        cp = 0x10000 + (cp - 0xd800) * 0x400 + low - 0xdc00;
        i++;
      }
    }

    // LB1. Resolve the default classes before applying boundary rules.
    var type = UnicodeProperties.lineBreak(cp);
    switch (type) {
      case _Lb.ambiguous || _Lb.surrogate || _Lb.unknown:
        type = _Lb.alphabetic;
      case _Lb.conditionalJapaneseStarter:
        type = _Lb.nonstarter;
      case _Lb.complexContext:
        // Word boundaries inside a run of these come from [dictionaryBreaks].
        final category = UnicodeProperties.generalCategory(cp);
        type =
            category == GeneralCategory.nonspacingMark ||
                category == GeneralCategory.spacingMark
            ? _Lb.combiningMark
            : _Lb.alphabetic;
      default:
        break;
    }
    final zwj = type == _Lb.zwj;
    if (type == _Lb.combiningMark || zwj) {
      // LB9. Ignored marks retain their base's properties and context.
      if (units.isNotEmpty &&
          !_hardBreak(units.last.type) &&
          units.last.type != _Lb.space &&
          units.last.type != _Lb.zwSpace) {
        units.last.endsWithZwj = zwj;
        continue;
      }
      // LB10. Unattached marks have all the properties of U+0041.
      cp = 0x41;
      type = _Lb.alphabetic;
    }
    units.add(_LineUnit(index, cp, type, zwj));
  }
  return units;
}

bool _hardBreak(_Lb type) =>
    type == _Lb.mandatoryBreak ||
    type == _Lb.carriageReturn ||
    type == _Lb.lineFeed ||
    type == _Lb.nextLine;

bool _alphabetic(_Lb type) =>
    type == _Lb.alphabetic || type == _Lb.hebrewLetter;

bool _numericAffix(_Lb type) =>
    type == _Lb.prefixNumeric || type == _Lb.postfixNumeric;

bool _ideographicEmoji(_Lb type) =>
    type == _Lb.ideographic || type == _Lb.eBase || type == _Lb.eModifier;

bool _hangul(_Lb type) =>
    type == _Lb.jl ||
    type == _Lb.jv ||
    type == _Lb.jt ||
    type == _Lb.h2 ||
    type == _Lb.h3;

bool _initialQuoteContext(_Lb? type) =>
    type == null ||
    _hardBreak(type) ||
    type == _Lb.openPunctuation ||
    type == _Lb.quotation ||
    type == _Lb.glue ||
    type == _Lb.space ||
    type == _Lb.zwSpace;

bool _finalQuoteContext(_Lb? type) =>
    type == null ||
    _hardBreak(type) ||
    type == _Lb.space ||
    type == _Lb.glue ||
    type == _Lb.wordJoiner ||
    type == _Lb.closePunctuation ||
    type == _Lb.quotation ||
    type == _Lb.closeParenthesis ||
    type == _Lb.exclamation ||
    type == _Lb.infixNumeric ||
    type == _Lb.breakSymbols ||
    type == _Lb.zwSpace;

bool _initialHyphenContext(_Lb? type) =>
    type == null ||
    _hardBreak(type) ||
    type == _Lb.space ||
    type == _Lb.zwSpace ||
    type == _Lb.contingentBreak ||
    type == _Lb.glue;

bool _allowsLineBreak(
  List<_LineUnit> units,
  int i,
  int nonSpace,
  bool numericSuffix,
  bool numericBeforeLeft,
  int regionalCount,
) {
  final left = units[i - 1];
  final right = units[i];
  final a = left.type, b = right.type;
  final before = i > 1 ? units[i - 2] : null;
  final after = i + 1 < units.length ? units[i + 1] : null;
  final spaced = nonSpace >= 0 ? units[nonSpace] : null;

  // LB6, LB7.
  if (_hardBreak(b) || b == _Lb.space || b == _Lb.zwSpace) return false;
  // LB8.
  if (spaced?.type == _Lb.zwSpace) return true;
  // LB8a. Only the last raw character can supply this ZWJ.
  if (left.endsWithZwj) return false;
  // LB11.
  if (a == _Lb.wordJoiner || b == _Lb.wordJoiner) return false;
  // LB12.
  if (a == _Lb.glue) return false;
  // LB12a.
  if (b == _Lb.glue &&
      a != _Lb.space &&
      a != _Lb.hyphen &&
      a != _Lb.unambiguousHyphen) {
    return false;
  }
  // LB13.
  if (b == _Lb.closePunctuation ||
      b == _Lb.closeParenthesis ||
      b == _Lb.exclamation ||
      b == _Lb.breakSymbols) {
    return false;
  }
  // LB14.
  if (spaced?.type == _Lb.openPunctuation) return false;
  // LB15a.
  if (spaced?.type == _Lb.quotation &&
      spaced!.category == GeneralCategory.initialPunctuation &&
      _initialQuoteContext(nonSpace > 0 ? units[nonSpace - 1].type : null)) {
    return false;
  }
  // LB15b.
  if (b == _Lb.quotation &&
      right.category == GeneralCategory.finalPunctuation &&
      _finalQuoteContext(after?.type)) {
    return false;
  }
  // LB15c.
  if (a == _Lb.space && b == _Lb.infixNumeric && after?.type == _Lb.numeric) {
    return true;
  }
  // LB15d.
  if (b == _Lb.infixNumeric) return false;
  // LB16.
  if ((spaced?.type == _Lb.closePunctuation ||
          spaced?.type == _Lb.closeParenthesis) &&
      b == _Lb.nonstarter) {
    return false;
  }
  // LB17.
  if (spaced?.type == _Lb.breakBoth && b == _Lb.breakBoth) return false;
  // LB18.
  if (a == _Lb.space) return true;
  // LB19.
  if ((b == _Lb.quotation &&
          right.category != GeneralCategory.initialPunctuation) ||
      (a == _Lb.quotation &&
          left.category != GeneralCategory.finalPunctuation)) {
    return false;
  }
  // LB19a.
  if ((b == _Lb.quotation &&
          (!left.eastAsian || after == null || !after.eastAsian)) ||
      (a == _Lb.quotation &&
          (!right.eastAsian || before == null || !before.eastAsian))) {
    return false;
  }
  // LB20.
  if (a == _Lb.contingentBreak || b == _Lb.contingentBreak) return true;
  // LB20a.
  if ((a == _Lb.hyphen || a == _Lb.unambiguousHyphen) &&
      _alphabetic(b) &&
      _initialHyphenContext(before?.type)) {
    return false;
  }
  // LB21.
  if (b == _Lb.breakAfter ||
      b == _Lb.unambiguousHyphen ||
      b == _Lb.hyphen ||
      b == _Lb.nonstarter ||
      a == _Lb.breakBefore) {
    return false;
  }
  // LB21a.
  if (before?.type == _Lb.hebrewLetter &&
      (a == _Lb.hyphen || a == _Lb.unambiguousHyphen) &&
      b != _Lb.hebrewLetter) {
    return false;
  }
  // LB21b.
  if (a == _Lb.breakSymbols && b == _Lb.hebrewLetter) return false;
  // LB22.
  if (b == _Lb.inseparable) return false;
  // LB23.
  if ((_alphabetic(a) && b == _Lb.numeric) ||
      (a == _Lb.numeric && _alphabetic(b))) {
    return false;
  }
  // LB23a.
  if ((a == _Lb.prefixNumeric && _ideographicEmoji(b)) ||
      (_ideographicEmoji(a) && b == _Lb.postfixNumeric)) {
    return false;
  }
  // LB24.
  if ((_numericAffix(a) && _alphabetic(b)) ||
      (_alphabetic(a) && _numericAffix(b))) {
    return false;
  }
  // LB25. Numeric suffix state recognizes NU (SY | IS)*.
  if ((_numericAffix(b) &&
          (numericSuffix ||
              ((a == _Lb.closePunctuation || a == _Lb.closeParenthesis) &&
                  numericBeforeLeft))) ||
      (_numericAffix(a) &&
          (b == _Lb.numeric ||
              (b == _Lb.openPunctuation &&
                  (after?.type == _Lb.numeric ||
                      (after?.type == _Lb.infixNumeric &&
                          i + 2 < units.length &&
                          units[i + 2].type == _Lb.numeric))))) ||
      (b == _Lb.numeric &&
          (a == _Lb.hyphen || a == _Lb.infixNumeric || numericSuffix))) {
    return false;
  }
  // LB26.
  if ((a == _Lb.jl &&
          (b == _Lb.jl || b == _Lb.jv || b == _Lb.h2 || b == _Lb.h3)) ||
      ((a == _Lb.jv || a == _Lb.h2) && (b == _Lb.jv || b == _Lb.jt)) ||
      ((a == _Lb.jt || a == _Lb.h3) && b == _Lb.jt)) {
    return false;
  }
  // LB27.
  if ((_hangul(a) && b == _Lb.postfixNumeric) ||
      (a == _Lb.prefixNumeric && _hangul(b))) {
    return false;
  }
  // LB28.
  if (_alphabetic(a) && _alphabetic(b)) return false;
  // LB28a. Dotted circle participates as an aksara base.
  if ((a == _Lb.aksaraPrebase && right.aksara) ||
      (left.aksara && (b == _Lb.viramaFinal || b == _Lb.virama)) ||
      (before?.aksara == true &&
          a == _Lb.virama &&
          (b == _Lb.aksara || right.codePoint == 0x25cc)) ||
      (left.aksara && right.aksara && after?.type == _Lb.viramaFinal)) {
    return false;
  }
  // LB29.
  if (a == _Lb.infixNumeric && _alphabetic(b)) return false;
  // LB30.
  if (((_alphabetic(a) || a == _Lb.numeric) &&
          b == _Lb.openPunctuation &&
          !right.eastAsian) ||
      (a == _Lb.closeParenthesis &&
          !left.eastAsian &&
          (_alphabetic(b) || b == _Lb.numeric))) {
    return false;
  }
  // LB30a.
  if (a == _Lb.regionalIndicator &&
      b == _Lb.regionalIndicator &&
      regionalCount.isOdd) {
    return false;
  }
  // LB30b.
  if (b == _Lb.eModifier &&
      (a == _Lb.eBase ||
          (left.category == GeneralCategory.unassigned &&
              UnicodeProperties.isExtendedPictographic(left.codePoint)))) {
    return false;
  }
  // LB31.
  return true;
}
