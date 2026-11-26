part of 'text_layout.dart';

/// Which character a caret position attaches to, where the two sides of
/// the position are apart on screen, at a line wrap and where text changes
/// direction.
enum CaretAffinity {
  /// The character before the position.
  upstream,

  /// The character after the position.
  downstream,
}

/// A caret position between UTF-16 code units of a layout's text.
final class CaretPosition {
  const CaretPosition(this.offset, [this.affinity = CaretAffinity.downstream]);

  final int offset;
  final CaretAffinity affinity;

  @override
  bool operator ==(Object other) =>
      other is CaretPosition &&
      other.offset == offset &&
      other.affinity == affinity;

  @override
  int get hashCode => Object.hash(offset, affinity);

  @override
  String toString() =>
      'CaretPosition($offset${affinity == CaretAffinity.upstream ? ', upstream' : ''})';
}

/// Where a caret draws, a vertical line at [x] from [top] to [bottom] of
/// its line box, in layout units, y down.
final class CaretBox {
  const CaretBox._(this.x, this.top, this.bottom, this.line, this.rightToLeft);

  final double x, top, bottom;
  final int line;

  /// Whether the character the caret attaches to reads right to left, for
  /// carets that show their direction.
  final bool rightToLeft;
}

/// A box covering selected text on one line, in layout units, y down.
final class SelectionBox {
  const SelectionBox._(
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.line,
    this.rightToLeft,
  );

  final double left, top, right, bottom;
  final int line;
  final bool rightToLeft;

  @override
  String toString() =>
      'SelectionBox($left, $top, $right, $bottom, line $line'
      '${rightToLeft ? ', rtl' : ''})';
}

/// One grapheme cluster as laid out, with its text range and its box on
/// its line. A cluster shaped as one glyph from several graphemes (a ligature)
/// is split evenly between them.
final class TextCluster {
  const TextCluster._(
    this.start,
    this.end,
    this.left,
    this.top,
    this.right,
    this.bottom,
    this.line,
    this.rightToLeft,
  );

  /// The UTF-16 range. An ellipsis is one cluster for all the text it
  /// stands for.
  final int start, end;
  final double left, top, right, bottom;
  final int line;
  final bool rightToLeft;
}

/// A line's glyph cells in visual order, recorded as the line is placed.
final class _LineCells {
  _LineCells(int capacity, this.contentEnd, this.opaqueEnd)
    : cluster = Int32List(capacity),
      x = Float64List(capacity),
      advance = Float64List(capacity),
      flags = Uint8List(capacity);

  /// Where the line's last cluster ends, and where an ellipsis ends.
  final int contentEnd, opaqueEnd;
  final Int32List cluster;
  final Float64List x, advance;
  final Uint8List flags;

  /// The face of each cell's glyph, null for placeholders and an ellipsis.
  final List<FontFace?> faces = [];
  int length = 0;
  _Units? units;

  static const int rtl = 1, opaque = 2;

  void add(
    int cluster,
    double x,
    double advance,
    bool rtl,
    bool opaque, [
    FontFace? face,
  ]) {
    faces.add(face);
    final at = length++;
    this.cluster[at] = cluster;
    this.x[at] = x;
    this.advance[at] = advance;
    flags[at] = (rtl ? _LineCells.rtl : 0) | (opaque ? _LineCells.opaque : 0);
  }
}

/// A line's caret units, one per grapheme, in visual order.
final class _Units {
  final List<int> start = [], end = [];
  final List<double> left = [], right = [];
  final List<bool> rtl = [];

  int get length => start.length;

  void add(int s, int e, double l, double r, bool rightToLeft) {
    start.add(s);
    end.add(e);
    left.add(l);
    right.add(r);
    rtl.add(rightToLeft);
  }

  double leading(int i) => rtl[i] ? right[i] : left[i];
  double trailing(int i) => rtl[i] ? left[i] : right[i];

  CaretPosition leftEdge(int i) => rtl[i]
      ? CaretPosition(end[i], CaretAffinity.upstream)
      : CaretPosition(start[i]);

  CaretPosition rightEdge(int i) => rtl[i]
      ? CaretPosition(start[i])
      : CaretPosition(end[i], CaretAffinity.upstream);
}

_Units _unitsOf(TextLayout layout, int line) {
  final cells = layout._cells[line];
  return cells.units ??= _buildUnits(layout.text, cells);
}

_Units _buildUnits(String text, _LineCells cells) {
  final n = cells.length;
  // Visual clusters, runs of cells with one cluster start.
  final starts = <int>[], from = <int>[], to = <int>[];
  for (var i = 0; i < n;) {
    var j = i + 1;
    while (j < n && cells.cluster[j] == cells.cluster[i]) {
      j++;
    }
    starts.add(cells.cluster[i]);
    from.add(i);
    to.add(j);
    i = j;
  }
  final sorted = starts.toSet().toList()..sort();
  final next = <int, int>{
    for (var k = 0; k < sorted.length; k++)
      sorted[k]: k + 1 < sorted.length ? sorted[k + 1] : cells.contentEnd,
  };
  final units = _Units();
  for (var c = 0; c < starts.length; c++) {
    final s = starts[c];
    final first = from[c], last = to[c] - 1;
    final flags = cells.flags[first];
    final rtl = flags & _LineCells.rtl != 0;
    final opaque = flags & _LineCells.opaque != 0;
    final left = cells.x[first];
    final right = cells.x[last] + cells.advance[last];
    // Forced line ends hang at the end of their line but take no caret
    // positions, as a paragraph separator does not.
    if (!opaque &&
        s < text.length &&
        TextLayout._isLineEnd(text.codeUnitAt(s))) {
      continue;
    }
    final e = opaque && s >= cells.contentEnd ? cells.opaqueEnd : next[s]!;
    if (opaque || e - s <= 1) {
      units.add(s, e, left, right, rtl);
      continue;
    }
    final bounds = graphemeBoundaries(text, s, e).toList();
    final g = bounds.length - 1;
    if (g <= 1) {
      units.add(s, e, left, right, rtl);
      continue;
    }
    // A ligature splits by its graphemes' own advances in its face, so
    // lam-alef gives lam its width; evenly when those are all zero.
    // TODO(text-ligature-carets): use GDEF ligature caret values when the
    // font has them.
    final face = cells.faces[first];
    final weights = List<double>.filled(g, 1);
    var total = 0.0;
    if (face != null) {
      for (var k = 0; k < g; k++) {
        final unit = text.codeUnitAt(bounds[k]);
        var cp = unit;
        if (unit >= 0xd800 && unit < 0xdc00 && bounds[k] + 1 < e) {
          cp =
              0x10000 +
              (unit - 0xd800) * 0x400 +
              (text.codeUnitAt(bounds[k] + 1) - 0xdc00);
        }
        weights[k] = face.advanceOf(face.glyphOf(cp));
        total += weights[k];
      }
    }
    if (!(total > 0)) {
      weights.fillRange(0, g, 1);
      total = g.toDouble();
    }
    final scale = (right - left) / total;
    var x = left;
    for (var v = 0; v < g; v++) {
      final k = rtl ? g - 1 - v : v;
      final next = v == g - 1 ? right : x + weights[k] * scale;
      units.add(bounds[k], bounds[k + 1], x, next, rtl);
      x = next;
    }
  }
  return units;
}

int _snap(String text, int offset) {
  if (offset <= 0) return 0;
  if (offset >= text.length) return text.length;
  final before = previousGraphemeBoundary(text, offset);
  return nextGraphemeBoundary(text, before) == offset ? offset : before;
}

int _lineIndexOf(TextLayout layout, int offset, CaretAffinity affinity) {
  final lines = layout.lines;
  var lo = 0, hi = lines.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (lines[mid].start <= offset) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  if (lo > 0 &&
      offset == lines[lo].start &&
      affinity == CaretAffinity.upstream &&
      !lines[lo - 1].hardBreak &&
      lines[lo - 1].end == offset) {
    return lo - 1;
  }
  return lo;
}

int _lineAtY(TextLayout layout, double y) {
  final lines = layout.lines;
  var lo = 0, hi = lines.length - 1;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (y < lines[mid].top + lines[mid].height) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo;
}

// The unit [offset] attaches to and whether at its leading edge, or -1 for
// a line with none.
(int, bool) _attach(_Units u, int offset, CaretAffinity affinity) {
  var down = -1, up = -1, inside = -1, first = -1, last = -1;
  for (var i = 0; i < u.length; i++) {
    final s = u.start[i], e = u.end[i];
    if (s == offset) down = i;
    if (e == offset) up = i;
    if (s < offset && offset < e) inside = i;
    if (first < 0 || s < u.start[first]) first = i;
    if (last < 0 || e > u.end[last]) last = i;
  }
  if (affinity == CaretAffinity.downstream) {
    if (down >= 0) return (down, true);
    if (inside >= 0) return (inside, false);
    if (up >= 0) return (up, false);
  } else {
    if (up >= 0) return (up, false);
    if (inside >= 0) return (inside, false);
    if (down >= 0) return (down, true);
  }
  if (first < 0) return (-1, false);
  // Past the line's text, as after text that maxLines dropped.
  return offset >= u.end[last] ? (last, false) : (first, true);
}

// The caret stop [offset] sits at. Stop i is the left edge of unit i, and
// stop length the right edge of the last.
int _stopOf(_Units u, int offset, CaretAffinity affinity) {
  final (i, leading) = _attach(u, offset, affinity);
  if (i < 0) return 0;
  return leading != u.rtl[i] ? i : i + 1;
}

CaretBox _caretAt(TextLayout layout, CaretPosition position) {
  final offset = _snap(layout.text, position.offset);
  final index = _lineIndexOf(layout, offset, position.affinity);
  final line = layout.lines[index];
  final u = _unitsOf(layout, index);
  final (i, leading) = _attach(u, offset, position.affinity);
  final double x;
  final bool rtl;
  if (i < 0) {
    x = line.rightToLeft ? line.left + line.width : line.left;
    rtl = line.rightToLeft;
  } else {
    x = leading ? u.leading(i) : u.trailing(i);
    rtl = u.rtl[i];
  }
  return CaretBox._(x, line.top, line.top + line.height, index, rtl);
}

CaretPosition _positionOnLine(TextLayout layout, int index, double x) {
  final u = _unitsOf(layout, index);
  if (u.length == 0) return CaretPosition(layout.lines[index].start);
  if (x <= u.left[0]) return u.leftEdge(0);
  for (var i = 0; i < u.length; i++) {
    if (x < u.right[i]) {
      return x < (u.left[i] + u.right[i]) / 2 ? u.leftEdge(i) : u.rightEdge(i);
    }
  }
  return u.rightEdge(u.length - 1);
}

TextCluster? _clusterOnLine(TextLayout layout, int index, double x) {
  final u = _unitsOf(layout, index);
  if (u.length == 0) return null;
  var i = 0;
  while (i < u.length - 1 && x >= u.right[i]) {
    i++;
  }
  return _cluster(layout, index, u, i);
}

TextCluster _cluster(TextLayout layout, int index, _Units u, int i) {
  final line = layout.lines[index];
  return TextCluster._(
    u.start[i],
    u.end[i],
    u.left[i],
    line.top,
    u.right[i],
    line.top + line.height,
    index,
    u.rtl[i],
  );
}

TextCluster? _clusterOf(TextLayout layout, int offset) {
  if (layout.lines.isEmpty) return null;
  final k = _snap(layout.text, offset);
  final index = _lineIndexOf(layout, k, CaretAffinity.downstream);
  final u = _unitsOf(layout, index);
  for (var i = 0; i < u.length; i++) {
    if (u.start[i] <= k && k < u.end[i]) return _cluster(layout, index, u, i);
  }
  return null;
}

List<SelectionBox> _selectionBoxes(TextLayout layout, int start, int end) {
  if (start > end) (start, end) = (end, start);
  start = math.max(0, start);
  end = math.min(layout.text.length, end);
  final out = <SelectionBox>[];
  if (start >= end || layout.lines.isEmpty) return out;
  final lines = layout.lines;
  for (
    var index = _lineIndexOf(layout, start, CaretAffinity.downstream);
    index < lines.length && lines[index].start < end;
    index++
  ) {
    final line = lines[index];
    final u = _unitsOf(layout, index);
    var previous = -2;
    for (var i = 0; i < u.length; i++) {
      if (u.start[i] >= end || u.end[i] <= start) continue;
      if (previous == i - 1 && out.last.rightToLeft == u.rtl[i]) {
        final last = out.removeLast();
        out.add(
          SelectionBox._(
            last.left,
            last.top,
            u.right[i],
            last.bottom,
            index,
            last.rightToLeft,
          ),
        );
      } else {
        out.add(
          SelectionBox._(
            u.left[i],
            line.top,
            u.right[i],
            line.top + line.height,
            index,
            u.rtl[i],
          ),
        );
      }
      previous = i;
    }
  }
  return out;
}

CaretPosition _moveVisually(
  TextLayout layout,
  CaretPosition position,
  bool right,
) {
  final offset = _snap(layout.text, position.offset);
  final index = _lineIndexOf(layout, offset, position.affinity);
  final u = _unitsOf(layout, index);
  final stop = u.length == 0 ? 0 : _stopOf(u, offset, position.affinity);
  // Within a line every stop is its own spot on screen, even where two
  // share an offset at a direction change, so each step takes the next.
  if (right && stop < u.length) return u.rightEdge(stop);
  if (!right && stop > 0) return u.leftEdge(stop - 1);
  // On to the line before or after, by the paragraph's direction.
  final next = index + (right != layout.lines[index].rightToLeft ? 1 : -1);
  if (next < 0 || next >= layout.lines.length) {
    return CaretPosition(offset, position.affinity);
  }
  final v = _unitsOf(layout, next);
  final q = v.length == 0
      ? CaretPosition(layout.lines[next].start)
      : right
      ? v.leftEdge(0)
      : v.rightEdge(v.length - 1);
  // A wrap's two sides are one offset; step once more on the new line.
  return q.offset == offset ? _moveVisually(layout, q, right) : q;
}

// The end of the text a caret can reach, the text's end or where maxLines
// dropped the rest without an ellipsis.
int _reachableEnd(TextLayout layout) {
  final last = layout.lines.last;
  return layout.didExceedMaxLines && !last.ellipsized
      ? last.end
      : layout.text.length;
}

CaretPosition _moveLogically(
  TextLayout layout,
  CaretPosition position,
  bool forward,
) {
  final text = layout.text;
  final k = _snap(text, position.offset);
  final last = layout.lines.last;
  final cut = last.ellipsized ? last.end : null;
  if (forward) {
    final end = _reachableEnd(layout);
    if (k >= end) return CaretPosition(end, CaretAffinity.upstream);
    final next = nextGraphemeBoundary(text, k);
    return CaretPosition(
      cut != null && next > cut ? text.length : math.min(next, end),
    );
  }
  if (k <= 0) return const CaretPosition(0);
  if (cut != null && k > cut) return CaretPosition(cut);
  return CaretPosition(previousGraphemeBoundary(text, k));
}

({int start, int end}) _wordBoundary(TextLayout layout, int offset) {
  final text = layout.text;
  final k = math.max(0, math.min(offset, text.length));
  final breaks = layout._wordBreaks;
  // The last boundary at or before k.
  var lo = 0, hi = breaks.length - 1;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (breaks[mid] <= k) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  if (lo + 1 < breaks.length) return (start: breaks[lo], end: breaks[lo + 1]);
  return (start: lo > 0 ? breaks[lo - 1] : 0, end: breaks[lo]);
}

// Whether a word segment holds a letter or a number, so word movement
// stops at it rather than skipping it as space or punctuation.
bool _isWord(TextLayout layout, int start, int end) {
  for (var i = start; i < end;) {
    final cp = layout._codePointAt(i, end);
    if (_wordCategories.contains(UnicodeProperties.generalCategory(cp))) {
      return true;
    }
    i += cp > 0xffff ? 2 : 1;
  }
  return false;
}

const _wordCategories = {
  GeneralCategory.lowercaseLetter,
  GeneralCategory.uppercaseLetter,
  GeneralCategory.titlecaseLetter,
  GeneralCategory.modifierLetter,
  GeneralCategory.otherLetter,
  GeneralCategory.decimalNumber,
  GeneralCategory.letterNumber,
  GeneralCategory.otherNumber,
};

int _nextWordEnd(TextLayout layout, int offset) {
  final breaks = layout._wordBreaks;
  for (var b = 1; b < breaks.length; b++) {
    if (breaks[b] <= offset) continue;
    if (_isWord(layout, breaks[b - 1], breaks[b])) return breaks[b];
  }
  return layout.text.length;
}

int _previousWordStart(TextLayout layout, int offset) {
  final breaks = layout._wordBreaks;
  for (var b = breaks.length - 2; b >= 0; b--) {
    if (breaks[b] >= offset) continue;
    if (_isWord(layout, breaks[b], breaks[b + 1])) return breaks[b];
  }
  return 0;
}

({int start, int end}) _lineBoundary(TextLayout layout, CaretPosition p) {
  final offset = _snap(layout.text, p.offset);
  final line = layout.lines[_lineIndexOf(layout, offset, p.affinity)];
  var end = line.end;
  final text = layout.text;
  if (line.hardBreak && end > line.start) {
    final unit = text.codeUnitAt(end - 1);
    if (TextLayout._isParagraphSeparator(unit) || TextLayout._isLineEnd(unit)) {
      end--;
      // CR LF is one break.
      if (unit == 0x0a &&
          end > line.start &&
          text.codeUnitAt(end - 1) == 0x0d) {
        end--;
      }
    }
  }
  return (start: line.start, end: end);
}
