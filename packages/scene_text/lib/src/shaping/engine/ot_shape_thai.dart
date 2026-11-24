import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';

/// Thai and Lao vowel decomposition with legacy Thai glyph positioning.
final class ComplexShaperThai extends OtComplexShaper {
  /// Creates the Thai and Lao shaper.
  const ComplexShaperThai();

  /// Thai and Lao do not use geometric fallback attachment.
  @override
  bool get fallbackPosition => false;

  /// Decomposes sara am and selects legacy Thai presentation glyphs.
  @override
  void preprocessText(
    OtShapePlan plan,
    ShapingBuffer buffer,
    ShapingFont font,
  ) {
    buffer.clearOutput();
    final count = buffer.info.length;
    while (buffer.idx < count) {
      final u = buffer.cur().codepoint;
      if (!_isSaraAm(u)) {
        buffer.nextGlyph();
        continue;
      }

      // Only a nikhahit decomposed from sara am moves before above marks.
      buffer.outputRune(_nikhahitFromSaraAm(u));
      buffer.prev().setContinuation();
      buffer.replaceGlyph(_saraAaFromSaraAm(u));
      final end = buffer.outInfo.length;
      buffer.outInfo[end - 2].setGeneralCategory(
        GeneralCategory.nonspacingMark,
      );

      var start = end - 2;
      while (start > 0 &&
          _isAboveBaseMark(buffer.outInfo[start - 1].codepoint)) {
        start--;
      }
      if (start + 2 < end) {
        buffer.mergeOutClusters(start, end);
        final nikhahit = buffer.outInfo[end - 2];
        for (var i = end - 2; i > start; i--) {
          buffer.outInfo[i] = buffer.outInfo[i - 1];
        }
        buffer.outInfo[start] = nikhahit;
      }
      if (start != 0) buffer.mergeOutGraphemeClusters(start - 1, end);
    }
    buffer.swapBuffers();

    if (plan.script == 'Thai' && !plan.otMap.tables[0].foundScript) {
      _doThaiPuaShaping(buffer, font);
    }
  }
}

const _tcNC = 0;
const _tcAC = 1;
const _tcRC = 2;
const _tcDC = 3;
const _tcNotConsonant = 4;

int _getConsonantType(int u) {
  switch (u) {
    case 0x0e1b:
    case 0x0e1d:
    case 0x0e1f:
      return _tcAC;
    case 0x0e0d:
    case 0x0e10:
      return _tcRC;
    case 0x0e0e:
    case 0x0e0f:
      return _tcDC;
  }
  return 0x0e01 <= u && u <= 0x0e2e ? _tcNC : _tcNotConsonant;
}

const _tmAV = 0;
const _tmBV = 1;
const _tmT = 2;
const _tmNotMark = 3;

int _getMarkType(int u) {
  if (u == 0x0e31 ||
      (0x0e34 <= u && u <= 0x0e37) ||
      u == 0x0e47 ||
      (0x0e4d <= u && u <= 0x0e4e)) {
    return _tmAV;
  }
  if (0x0e38 <= u && u <= 0x0e3a) return _tmBV;
  if (0x0e48 <= u && u <= 0x0e4c) return _tmT;
  return _tmNotMark;
}

const _tcNop = 0;
const _tcSD = 1;
const _tcSL = 2;
const _tcSDL = 3;
const _tcRD = 4;

typedef _ThaiPuaMapping = ({int u, int winPua, int macPua});

const _sdMappings = <_ThaiPuaMapping>[
  (u: 0x0e48, winPua: 0xf70a, macPua: 0xf88b),
  (u: 0x0e49, winPua: 0xf70b, macPua: 0xf88e),
  (u: 0x0e4a, winPua: 0xf70c, macPua: 0xf891),
  (u: 0x0e4b, winPua: 0xf70d, macPua: 0xf894),
  (u: 0x0e4c, winPua: 0xf70e, macPua: 0xf897),
  (u: 0x0e38, winPua: 0xf718, macPua: 0xf89b),
  (u: 0x0e39, winPua: 0xf719, macPua: 0xf89c),
  (u: 0x0e3a, winPua: 0xf71a, macPua: 0xf89d),
];

const _sdlMappings = <_ThaiPuaMapping>[
  (u: 0x0e48, winPua: 0xf705, macPua: 0xf88c),
  (u: 0x0e49, winPua: 0xf706, macPua: 0xf88f),
  (u: 0x0e4a, winPua: 0xf707, macPua: 0xf892),
  (u: 0x0e4b, winPua: 0xf708, macPua: 0xf895),
  (u: 0x0e4c, winPua: 0xf709, macPua: 0xf898),
];

const _slMappings = <_ThaiPuaMapping>[
  (u: 0x0e48, winPua: 0xf713, macPua: 0xf88a),
  (u: 0x0e49, winPua: 0xf714, macPua: 0xf88d),
  (u: 0x0e4a, winPua: 0xf715, macPua: 0xf890),
  (u: 0x0e4b, winPua: 0xf716, macPua: 0xf893),
  (u: 0x0e4c, winPua: 0xf717, macPua: 0xf896),
  (u: 0x0e31, winPua: 0xf710, macPua: 0xf884),
  (u: 0x0e34, winPua: 0xf701, macPua: 0xf885),
  (u: 0x0e35, winPua: 0xf702, macPua: 0xf886),
  (u: 0x0e36, winPua: 0xf703, macPua: 0xf887),
  (u: 0x0e37, winPua: 0xf704, macPua: 0xf888),
  (u: 0x0e47, winPua: 0xf712, macPua: 0xf889),
  (u: 0x0e4d, winPua: 0xf711, macPua: 0xf899),
];

const _rdMappings = <_ThaiPuaMapping>[
  (u: 0x0e0d, winPua: 0xf70f, macPua: 0xf89a),
  (u: 0x0e10, winPua: 0xf700, macPua: 0xf89e),
];

int _thaiPuaShape(int u, int action, ShapingFont font) {
  final mappings = switch (action) {
    _tcSD => _sdMappings,
    _tcSL => _slMappings,
    _tcSDL => _sdlMappings,
    _tcRD => _rdMappings,
    _ => const <_ThaiPuaMapping>[],
  };
  for (final pua in mappings) {
    if (pua.u != u) continue;
    if (font.glyphOf(pua.winPua) != 0) return pua.winPua;
    if (font.glyphOf(pua.macPua) != 0) return pua.macPua;
    break;
  }
  return u;
}

const _tcT0 = 0;
const _tcT1 = 1;
const _tcT2 = 2;
const _tcT3 = 3;
const _thaiAboveStartState = [_tcT0, _tcT1, _tcT0, _tcT0, _tcT3];

typedef _ThaiStateMachineEdge = ({int action, int nextState});

const _thaiAboveStateMachine = <List<_ThaiStateMachineEdge>>[
  [
    (action: _tcNop, nextState: _tcT3),
    (action: _tcNop, nextState: _tcT0),
    (action: _tcSD, nextState: _tcT3),
  ],
  [
    (action: _tcSL, nextState: _tcT2),
    (action: _tcNop, nextState: _tcT1),
    (action: _tcSDL, nextState: _tcT2),
  ],
  [
    (action: _tcNop, nextState: _tcT3),
    (action: _tcNop, nextState: _tcT2),
    (action: _tcSL, nextState: _tcT3),
  ],
  [
    (action: _tcNop, nextState: _tcT3),
    (action: _tcNop, nextState: _tcT3),
    (action: _tcNop, nextState: _tcT3),
  ],
];

const _tbB0 = 0;
const _tbB1 = 1;
const _tbB2 = 2;
const _thaiBelowStartState = [_tbB0, _tbB0, _tbB1, _tbB2, _tbB2];

const _thaiBelowStateMachine = <List<_ThaiStateMachineEdge>>[
  [
    (action: _tcNop, nextState: _tbB0),
    (action: _tcNop, nextState: _tbB2),
    (action: _tcNop, nextState: _tbB0),
  ],
  [
    (action: _tcNop, nextState: _tbB1),
    (action: _tcRD, nextState: _tbB2),
    (action: _tcNop, nextState: _tbB1),
  ],
  [
    (action: _tcNop, nextState: _tbB2),
    (action: _tcSD, nextState: _tbB2),
    (action: _tcNop, nextState: _tbB2),
  ],
];

void _doThaiPuaShaping(ShapingBuffer buffer, ShapingFont font) {
  var aboveState = _thaiAboveStartState[_tcNotConsonant];
  var belowState = _thaiBelowStartState[_tcNotConsonant];
  var base = 0;
  final info = buffer.info;
  for (var i = 0; i < info.length; i++) {
    final mt = _getMarkType(info[i].codepoint);
    if (mt == _tmNotMark) {
      final ct = _getConsonantType(info[i].codepoint);
      aboveState = _thaiAboveStartState[ct];
      belowState = _thaiBelowStartState[ct];
      base = i;
      continue;
    }
    final aboveEdge = _thaiAboveStateMachine[aboveState][mt];
    final belowEdge = _thaiBelowStateMachine[belowState][mt];
    aboveState = aboveEdge.nextState;
    belowState = belowEdge.nextState;
    final action = aboveEdge.action != _tcNop
        ? aboveEdge.action
        : belowEdge.action;
    buffer.unsafeToBreak(base, i);
    final target = action == _tcRD ? base : i;
    info[target].codepoint = _thaiPuaShape(
      info[target].codepoint,
      action,
      font,
    );
  }
}

bool _isSaraAm(int x) => x & ~0x0080 == 0x0e33;
int _nikhahitFromSaraAm(int x) => x - 0x0e33 + 0x0e4d;
int _saraAaFromSaraAm(int x) => x - 1;

bool _isAboveBaseMark(int x) {
  final u = x & ~0x0080;
  return 0x0e34 <= u && u <= 0x0e37 ||
      0x0e47 <= u && u <= 0x0e4e ||
      u == 0x0e31 ||
      u == 0x0e3b;
}
