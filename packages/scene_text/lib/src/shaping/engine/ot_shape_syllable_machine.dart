import 'buffer.dart';

/// Cursor shared by the generated syllable actions.
final class SyllableMachineCursor {
  /// Creates a cursor over original or filtered character indices.
  SyllableMachineCursor(this.buffer, this.indices);

  /// The glyph run receiving syllable labels.
  final ShapingBuffer buffer;

  /// Original glyph indices, or null for unfiltered input.
  final List<int>? indices;

  /// Current input index.
  int p = 0;

  /// Tentative syllable start.
  int ts = 0;

  /// Tentative syllable end.
  int te = 0;

  /// Deferred action identifier.
  int act = 0;
  int _serial = 1;

  /// Labels a completed syllable in the original glyph run.
  void found(int type) {
    final data = indices;
    final start = data == null ? ts : data[ts];
    final end = data == null
        ? te
        : te < data.length
        ? data[te]
        : buffer.info.length;
    for (var i = start; i < end; i++) {
      buffer.info[i].syllable = (_serial << 4) | type;
    }
    if (++_serial == 16) _serial = 1;
  }
}

/// Compact transition tables and generated action dispatch.
final class SyllableMachine {
  /// Creates a machine from generated tables.
  const SyllableMachine(
    this._start,
    this._actions,
    this._keyOffsets,
    this._transKeys,
    this._singleLengths,
    this._rangeLengths,
    this._indexOffsets,
    this._indices,
    this._transTargets,
    this._transActions,
    this._toStateActions,
    this._fromStateActions,
    this._eofTrans,
    this._execute,
  );

  final int _start;
  final List<int> _actions, _keyOffsets, _transKeys;
  final List<int> _singleLengths, _rangeLengths, _indexOffsets, _indices;
  final List<int> _transTargets, _transActions, _toStateActions;
  final List<int> _fromStateActions, _eofTrans;
  final void Function(SyllableMachineCursor, int) _execute;

  void _dispatch(SyllableMachineCursor cursor, int at) {
    final count = _actions[at++];
    for (var end = at + count; at < end; at++) {
      _execute(cursor, _actions[at]);
    }
  }

  int _transition(int state, int category) {
    var keys = _keyOffsets[state];
    var trans = _indexOffsets[state];
    final singles = _singleLengths[state];
    var lower = keys, upper = keys + singles - 1;
    while (lower <= upper) {
      final mid = lower + ((upper - lower) >> 1);
      if (category < _transKeys[mid]) {
        upper = mid - 1;
      } else if (category > _transKeys[mid]) {
        lower = mid + 1;
      } else {
        return _indices[trans + mid - keys];
      }
    }
    keys += singles;
    trans += singles;
    final ranges = _rangeLengths[state];
    lower = keys;
    upper = keys + ranges * 2 - 2;
    while (lower <= upper) {
      final mid = lower + (((upper - lower) >> 1) & ~1);
      if (category < _transKeys[mid]) {
        upper = mid - 2;
      } else if (category > _transKeys[mid + 1]) {
        lower = mid + 2;
      } else {
        return _indices[trans + ((mid - keys) >> 1)];
      }
    }
    return _indices[trans + ranges];
  }

  /// Runs transitions, including deferred matches at the end of input.
  void run(ShapingBuffer buffer, {List<int>? indices}) {
    final cursor = SyllableMachineCursor(buffer, indices);
    final length = indices?.length ?? buffer.info.length;
    var state = _start;
    while (true) {
      int trans;
      if (cursor.p == length) {
        trans = _eofTrans[state] - 1;
        if (trans < 0) return;
      } else {
        _dispatch(cursor, _fromStateActions[state]);
        final at = indices == null ? cursor.p : indices[cursor.p];
        trans = _transition(state, buffer.info[at].complexCategory);
      }
      state = _transTargets[trans];
      _dispatch(cursor, _transActions[trans]);
      _dispatch(cursor, _toStateActions[state]);
      cursor.p++;
    }
  }
}
