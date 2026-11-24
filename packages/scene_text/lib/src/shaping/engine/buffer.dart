import 'dart:math' as math;

import '../../unicode/unicode_properties.dart';
import 'glyph.dart';
import 'harfbuzz.dart';
import 'intset.dart';
import 'set_digest.dart';
import 'unicode.dart';

/// Text, context and mutable glyph storage for one shaping run.
final class ShapingBuffer {
  /// Beginning-of-text context is complete.
  static const flagBot = 1;

  /// End-of-text context is complete.
  static const flagEot = 2;

  /// Render default-ignorable characters normally.
  static const flagPreserveDefaultIgnorables = 4;

  /// Remove default-ignorable characters from the output.
  static const flagRemoveDefaultIgnorables = 8;

  /// Suppress insertion of a dotted-circle base.
  static const flagDoNotInsertDottedCircle = 16;

  /// Produce unsafe-to-concatenate glyph flags.
  static const flagProduceUnsafeToConcat = 64;

  /// Produce safe-to-insert-tatweel glyph flags.
  static const flagProduceSafeToInsertTatweel = 128;

  /// A break before this cluster requires reshaping.
  static const glyphFlagUnsafeToBreak = 1;

  /// Concatenating text at this cluster can affect shaping.
  static const glyphFlagUnsafeToConcat = 2;

  /// A tatweel may be inserted before this cluster.
  static const glyphFlagSafeToInsertTatweel = 4;

  /// All public glyph flags.
  static const glyphFlagDefined = 7;

  /// Creates an empty shaping buffer.
  ShapingBuffer();

  /// Source characters and resulting glyphs.
  List<GlyphInfo> info = [];

  /// Positions corresponding to [info].
  List<GlyphPosition> pos = [];

  /// The text progression, initially unset.
  ShapingDirection direction = ShapingDirection.invalid;

  /// The ISO 15924 script code, initially unset.
  String? script;

  /// The lowercase BCP 47 language, initially unset.
  String? language;

  /// Input handling flags.
  int flags = 0;

  /// Cluster policy, zero through three.
  int clusterLevel = 0;

  /// Optional glyph used to hide default ignorables.
  int invisibleGlyph = 0;

  /// Glyph used when no nominal glyph exists.
  int notFoundGlyph = 0;

  /// Optional glyph for an unsupported variation selector.
  int notFoundVariationSelectorGlyph = -1;

  /// Unicode replacement for malformed input text.
  int replacementCodePoint = 0xfffd;

  /// Preceding and following context, ordered outward from the item.
  final List<List<int>> context = [[], []];

  /// Output glyphs while an operation walks the input.
  List<GlyphInfo> outInfo = [];

  /// The current input index.
  int idx = 0;

  /// Whether glyph processing writes to [outInfo].
  bool haveOutput = false;

  /// Remaining shaping operation budget.
  int maxOps = 0x1fffffff;

  /// Maximum glyph count.
  int maxLen = 0x3fffffff;

  /// Accumulated properties of the run.
  int scratchFlags = 0;

  /// Ligature ID allocation counter.
  int serial = 0;

  /// Approximate glyph membership filter.
  final SetDigest digest = SetDigest();

  /// Whether the selected policy enforces monotone clusters.
  bool get isMonotone => clusterLevel == 0 || clusterLevel == 1;

  /// Whether the selected policy groups graphemes.
  bool get isGraphemes => clusterLevel == 0 || clusterLevel == 3;

  /// Appends code points, retaining surrounding context and source indices.
  void addCodePoints(List<int> text, {int itemOffset = 0, int? itemLength}) {
    final length = itemLength == null || itemLength < 0
        ? text.length - itemOffset
        : itemLength;
    RangeError.checkValidRange(itemOffset, itemOffset + length, text.length);
    if (info.isEmpty && itemOffset > 0) {
      context[0].clear();
      for (var i = itemOffset - 1; i >= 0 && context[0].length < 5; i--) {
        context[0].add(_validCodePoint(text[i]));
      }
    }
    for (var i = itemOffset; i < itemOffset + length; i++) {
      info.add(GlyphInfo(_validCodePoint(text[i]), cluster: i));
      pos.add(GlyphPosition());
    }
    context[1].clear();
    for (
      var i = itemOffset + length;
      i < text.length && context[1].length < 5;
      i++
    ) {
      context[1].add(_validCodePoint(text[i]));
    }
  }

  /// Appends UTF-16 text, using UTF-16 code-unit indices as clusters.
  ///
  /// With [withPositions] false, [clearPositions] allocates positions later.
  void addUtf16(
    String text, {
    int itemOffset = 0,
    int? itemLength,
    bool withPositions = true,
  }) {
    final length = itemLength == null || itemLength < 0
        ? text.length - itemOffset
        : itemLength;
    RangeError.checkValidRange(itemOffset, itemOffset + length, text.length);
    final limit = itemOffset + length;
    if (info.isEmpty && itemOffset > 0) {
      context[0].clear();
      var i = itemOffset;
      while (i > 0 && context[0].length < 5) {
        var cp = text.codeUnitAt(--i);
        if (cp >= 0xdc00 && cp <= 0xdfff && i > 0) {
          final high = text.codeUnitAt(i - 1);
          if (high >= 0xd800 && high <= 0xdbff) {
            i--;
            cp = 0x10000 + (high - 0xd800) * 1024 + cp - 0xdc00;
          }
        }
        context[0].add(_validCodePoint(cp));
      }
    }
    var i = itemOffset;
    while (i < limit) {
      final cluster = i;
      final decoded = _decodeUtf16(text, i, limit);
      i = decoded.$2;
      info.add(GlyphInfo(decoded.$1, cluster: cluster));
      if (withPositions) pos.add(GlyphPosition());
    }
    context[1].clear();
    while (i < text.length && context[1].length < 5) {
      final decoded = _decodeUtf16(text, i, text.length);
      context[1].add(decoded.$1);
      i = decoded.$2;
    }
  }

  (int, int) _decodeUtf16(String text, int i, int limit) {
    var cp = text.codeUnitAt(i++);
    if (cp >= 0xd800 && cp <= 0xdbff && i < limit) {
      final low = text.codeUnitAt(i);
      if (low >= 0xdc00 && low <= 0xdfff) {
        cp = 0x10000 + (cp - 0xd800) * 1024 + low - 0xdc00;
        i++;
      }
    }
    return (_validCodePoint(cp), i);
  }

  int _validCodePoint(int cp) =>
      cp < 0 || cp > 0x10ffff || (cp >= 0xd800 && cp <= 0xdfff)
      ? replacementCodePoint
      : cp;

  /// Infers missing script, direction and language from the text.
  void guessSegmentProperties() {
    if (script == null) {
      for (final glyph in info) {
        final value = UnicodeProperties.script(glyph.codepoint);
        if (value != UnicodeScript.common &&
            value != UnicodeScript.inherited &&
            value != UnicodeScript.unknown) {
          script = value.iso15924;
          break;
        }
      }
    }
    if (direction == ShapingDirection.invalid) {
      direction = getHorizontalDirection(script);
      if (direction == ShapingDirection.invalid) {
        direction = ShapingDirection.ltr;
      }
    }
    language ??= 'c';
  }

  /// Resets input, output and shaping options for another run.
  void clear() {
    info.clear();
    pos.clear();
    outInfo.clear();
    context[0].clear();
    context[1].clear();
    direction = ShapingDirection.invalid;
    script = language = null;
    flags = clusterLevel = invisibleGlyph = notFoundGlyph = 0;
    notFoundVariationSelectorGlyph = -1;
    replacementCodePoint = 0xfffd;
    idx = scratchFlags = serial = 0;
    haveOutput = false;
    maxOps = 0x1fffffff;
    maxLen = 0x3fffffff;
    digest.clear();
  }

  /// Appends a single code point with a caller-defined cluster.
  void addRune(int codepoint, int cluster) {
    info.add(GlyphInfo(_validCodePoint(codepoint), cluster: cluster));
    pos.add(GlyphPosition());
    context[1].clear();
  }

  /// Clears the preceding or following text context.
  void clearContext(int side) => context[side].clear();

  /// The glyph at the cursor plus [offset].
  GlyphInfo cur([int offset = 0]) => info[idx + offset];

  /// The position at the cursor plus [offset].
  GlyphPosition curPos([int offset = 0]) => pos[idx + offset];

  /// The most recently written glyph.
  GlyphInfo prev() => outInfo.last;

  /// Number of available preceding glyphs.
  int get backtrackLen => haveOutput ? outInfo.length : idx;

  /// Number of available following glyphs.
  int get lookaheadLen => info.length - idx;

  /// Rebuilds the approximate glyph membership filter.
  void updateDigest() {
    digest.clear();
    for (final glyph in info) {
      digest.add(glyph.glyph);
    }
  }

  /// Initializes glyph masks and Unicode properties for a shaping run.
  void setUnicodeProps(int globalMask) {
    scratchFlags = 0;
    for (var i = 0; i < info.length; i++) {
      final glyph = info[i];
      glyph.mask = globalMask;
      glyph.setUnicodeProps();
      final cp = glyph.codepoint;
      if (cp >= 0 && cp < 0x80) continue;
      if (glyph.isDefaultIgnorable) scratchFlags |= 2;
      if (cp == 0x034f) scratchFlags |= 16;
      if (cp == 0x2044) scratchFlags |= 1;
      if (UnicodeProperties.isEmojiModifier(cp) ||
          (i > 0 &&
              isRegionalIndicator(cp) &&
              isRegionalIndicator(info[i - 1].codepoint) &&
              !info[i - 1].isContinuation) ||
          glyph.isZwj ||
          (cp >= 0xff9e && cp <= 0xff9f) ||
          (cp >= 0xe0020 && cp <= 0xe007f) ||
          (i > 0 &&
              info[i - 1].isZwj &&
              UnicodeProperties.isExtendedPictographic(cp))) {
        glyph.setContinuation();
      }
      if (glyph.isContinuation) scratchFlags |= 128;
    }
  }

  /// Groups source clusters according to grapheme continuation flags.
  void formClusters() {
    for (var start = 0, end = 1; start < info.length; start = end++) {
      while (end < info.length && info[end].isContinuation) {
        end++;
      }
      mergeGraphemeClusters(start, end);
    }
  }

  /// Arranges input in its script's natural direction, preserving graphemes.
  void ensureNativeDirection() {
    var horizontal = getHorizontalDirection(script);
    if (horizontal == ShapingDirection.rtl &&
        direction == ShapingDirection.ltr) {
      var number = false, letter = false, regional = false;
      for (final glyph in info) {
        letter |= isLetterCategory(glyph.generalCategory);
        number |= glyph.generalCategory == GeneralCategory.decimalNumber;
        regional |= isRegionalIndicator(glyph.codepoint);
      }
      if ((number || regional) && !letter) horizontal = ShapingDirection.ltr;
    }
    if ((direction.isHorizontal &&
            horizontal != ShapingDirection.invalid &&
            direction != horizontal) ||
        (direction.isVertical && direction != ShapingDirection.ttb)) {
      reverseGroups((a, b) => b.isContinuation, mergeClusters: isGraphemes);
      direction = direction.reverse;
    }
  }

  /// Applies a feature mask within a half-open source cluster range.
  void setMasks(int value, int mask, int clusterStart, int clusterEnd) {
    if (mask == 0) return;
    maxOps -= info.length;
    for (final glyph in info) {
      if (glyph.cluster >= clusterStart && glyph.cluster < clusterEnd) {
        glyph.mask = (glyph.mask & ~mask) | (value & mask);
      }
    }
  }

  /// Merges the clusters within a glyph range if the policy is monotone.
  void mergeClusters(int start, int end) {
    if (end - start < 2) return;
    if (!isMonotone) {
      unsafeToBreak(start, end);
      return;
    }
    mergeClustersImpl(start, end);
  }

  /// Merges a grapheme under grapheme cluster policies.
  void mergeGraphemeClusters(int start, int end) {
    if (end - start < 2) return;
    if (!isGraphemes) {
      unsafeToBreak(start, end);
      return;
    }
    mergeClustersImpl(start, end);
  }

  /// Merges a glyph range and any equal-cluster neighbors.
  void mergeClustersImpl(int start, int end) {
    if (start < 0 || end > info.length || start >= end) return;
    maxOps -= end - start;
    var cluster = info[start].cluster;
    for (var i = start + 1; i < end; i++) {
      cluster = math.min(cluster, info[i].cluster);
    }
    if (cluster != info[end - 1].cluster) {
      while (end < info.length && info[end - 1].cluster == info[end].cluster) {
        end++;
      }
    }
    if (cluster != info[start].cluster) {
      while (idx < start && info[start - 1].cluster == info[start].cluster) {
        start--;
      }
    }
    if (idx == start && info[start].cluster != cluster) {
      final startCluster = info[start].cluster;
      for (
        var i = outInfo.length - 1;
        i >= 0 && outInfo[i].cluster == startCluster;
        i--
      ) {
        outInfo[i].setCluster(cluster, 0);
      }
    }
    for (var i = start; i < end; i++) {
      info[i].setCluster(cluster, 0);
    }
  }

  /// Marks glyphs affected by a boundary within a cluster range.
  void setGlyphFlags(
    int mask,
    int start,
    int end,
    bool interior,
    bool fromOutBuffer,
  ) {
    if (end != 0xffffffff && end - start > 255) return;
    end = math.min(end, info.length);
    start = math.max(0, start);
    if (!fromOutBuffer || !haveOutput) {
      if (start >= end || (interior && end - start < 2)) return;
      final cluster = interior
          ? findMinCluster(info, start, end, 0xffffffff)
          : -1;
      infosSetGlyphFlags(info, start, end, cluster, mask);
    } else {
      start = math.min(start, outInfo.length);
      var cluster = -1;
      if (interior) {
        cluster = findMinCluster(info, idx, end, 0xffffffff);
        cluster = findMinCluster(outInfo, start, outInfo.length, cluster);
      }
      infosSetGlyphFlags(outInfo, start, outInfo.length, cluster, mask);
      infosSetGlyphFlags(info, idx, end, cluster, mask);
    }
  }

  /// Minimum cluster within [infos] and the supplied initial minimum.
  int findMinCluster(List<GlyphInfo> infos, int start, int end, int cluster) {
    for (var i = start; i < end; i++) {
      cluster = math.min(cluster, infos[i].cluster);
    }
    return cluster;
  }

  /// Sets flags except on the excluded [cluster].
  void infosSetGlyphFlags(
    List<GlyphInfo> infos,
    int start,
    int end,
    int cluster,
    int mask,
  ) {
    maxOps -= end - start;
    for (var i = start; i < end; i++) {
      if (infos[i].cluster != cluster) infos[i].mask |= mask;
    }
  }

  /// Marks interior cluster boundaries as requiring reshaping.
  void unsafeToBreak(int start, int end) =>
      setGlyphFlags(3, start, end, true, false);

  /// Marks boundaries that may change when text is concatenated.
  void unsafeToConcat([int start = 0, int end = 0xffffffff]) {
    if ((flags & flagProduceUnsafeToConcat) != 0) {
      setGlyphFlags(2, start, end, false, false);
    }
  }

  /// Marks an interior boundary where tatweel insertion is safe.
  void safeToInsertTatweel(int start, int end) {
    if ((flags & flagProduceSafeToInsertTatweel) == 0) {
      unsafeToBreak(start, end);
    } else {
      setGlyphFlags(4, start, end, true, false);
    }
  }

  /// Marks unsafe boundaries spanning output and input storage.
  void unsafeToBreakFromOutbuffer(int start, int end) =>
      setGlyphFlags(3, start, end, true, true);

  /// Marks concatenation boundaries spanning output and input storage.
  void unsafeToConcatFromOutbuffer(int start, int end) {
    if ((flags & flagProduceUnsafeToConcat) != 0) {
      setGlyphFlags(2, start, end, false, true);
    }
  }

  /// Clears positions and disables the output buffer.
  void clearPositions() {
    haveOutput = false;
    outInfo.clear();
    pos = List.generate(info.length, (_) => GlyphPosition());
  }

  /// Begins producing replacement glyphs from the current input.
  void clearOutput() {
    outInfo.clear();
    haveOutput = true;
    idx = 0;
  }

  /// Discards pending output and selects whether further glyphs are copied.
  void removeOutput(bool setOutput) {
    outInfo.clear();
    haveOutput = setOutput;
  }

  /// Ends output processing and appends any untouched input.
  void swapBuffers() {
    nextGlyphs(info.length - idx);
    final old = info;
    info = outInfo;
    outInfo = old;
    haveOutput = false;
    idx = 0;
  }

  /// Copies the current glyph without consuming it.
  void copyGlyph() {
    if (outInfo.length < maxLen) outInfo.add(cur().copy());
  }

  /// Copies and consumes the current glyph.
  void nextGlyph() {
    if (haveOutput) copyGlyph();
    idx++;
  }

  /// Copies and consumes a run of glyphs.
  void nextGlyphs(int count) {
    final end = math.min(idx + count, info.length);
    while (idx < end) {
      nextGlyph();
    }
  }

  /// Consumes the current glyph without output.
  void skipGlyph() => idx++;

  /// Deletes the current input glyph while retaining its cluster boundary.
  void deleteGlyph() {
    final cluster = cur().cluster;
    if ((idx + 1 < info.length && info[idx + 1].cluster == cluster) ||
        (outInfo.isNotEmpty && outInfo.last.cluster == cluster)) {
      skipGlyph();
      return;
    }
    if (outInfo.isNotEmpty) {
      if (cluster < outInfo.last.cluster) {
        final mask = cur().mask, oldCluster = outInfo.last.cluster;
        for (
          var i = outInfo.length - 1;
          i >= 0 && outInfo[i].cluster == oldCluster;
          i--
        ) {
          outInfo[i].setCluster(cluster, mask);
        }
      }
    } else if (idx + 1 < info.length) {
      mergeClusters(idx, idx + 2);
    }
    skipGlyph();
  }

  /// Removes matching glyphs while preserving surviving source clusters.
  void deleteGlyphsInplace(bool Function(GlyphInfo) filter) {
    var output = 0;
    final hasPositions = pos.length == info.length;
    for (var i = 0; i < info.length; i++) {
      if (filter(info[i])) {
        final cluster = info[i].cluster;
        if (i + 1 < info.length && cluster == info[i + 1].cluster) continue;
        if (output != 0) {
          if (cluster < info[output - 1].cluster) {
            final mask = info[i].mask, oldCluster = info[output - 1].cluster;
            for (
              var j = output - 1;
              j >= 0 && info[j].cluster == oldCluster;
              j--
            ) {
              info[j].setCluster(cluster, mask);
            }
          }
          continue;
        }
        if (i + 1 < info.length) mergeClusters(i, i + 2);
        continue;
      }
      if (output != i) {
        info[output] = info[i];
        if (hasPositions) pos[output] = pos[i];
      }
      output++;
    }
    info.length = output;
    if (hasPositions) pos.length = output;
  }

  /// Replaces input glyphs with characters or glyph indices.
  void replaceGlyphs(int numIn, List<int>? codepoints, List<int>? glyphs) {
    if (idx + numIn > info.length || maxOps-- <= 0) return;
    mergeClusters(idx, idx + numIn);
    final original = idx < info.length ? cur() : prev();
    final length = math.max(codepoints?.length ?? 0, glyphs?.length ?? 0);
    if (outInfo.length + length > maxLen) {
      idx += numIn;
      return;
    }
    for (var i = 0; i < length; i++) {
      final glyph = original.copy();
      if (codepoints != null) glyph.codepoint = codepoints[i];
      if (glyphs != null) glyph.glyph = glyphs[i];
      outInfo.add(glyph);
    }
    idx += numIn;
  }

  /// Replaces the current character while preserving glyph properties.
  void replaceGlyph(int cp) => replaceGlyphs(1, [cp], null);

  /// Replaces the current glyph index.
  void replaceGlyphIndex(int glyph) => replaceGlyphs(1, null, [glyph]);

  /// Writes a character before the current input glyph.
  void outputRune(int cp) => replaceGlyphs(0, [cp], null);

  /// Writes a glyph before the current input glyph.
  void outputGlyphIndex(int glyph) => replaceGlyphs(0, null, [glyph]);

  /// Reverses glyphs and positions in a half-open range.
  void reverseRange(int start, int end) {
    for (var i = start, j = end - 1; i < j; i++, j--) {
      final item = info[i];
      info[i] = info[j];
      info[j] = item;
      if (pos.length == info.length) {
        final position = pos[i];
        pos[i] = pos[j];
        pos[j] = position;
      }
    }
  }

  /// Reverses the complete run.
  void reverse() => reverseRange(0, info.length);

  /// Reverses clusters while preserving the glyph order in each cluster.
  void reverseClusters() => reverseGroups((a, b) => a.cluster == b.cluster);

  /// Reverses groups selected by adjacent glyphs.
  void reverseGroups(
    bool Function(GlyphInfo, GlyphInfo) groupFunc, {
    bool mergeClusters = false,
  }) {
    var start = 0;
    for (var i = 1; i <= info.length; i++) {
      if (i == info.length || !groupFunc(info[i - 1], info[i])) {
        if (mergeClusters) mergeClustersImpl(start, i);
        reverseRange(start, i);
        start = i;
      }
    }
    reverse();
  }

  /// Allocates a nonzero ligature tracking identifier.
  int allocateLigID() {
    var value = serial++ & 7;
    if (value == 0) value = serial++ & 7;
    return value;
  }

  /// Creates room before the unread input while respecting operation limits.
  bool shiftForward(int count) {
    if (count < 0 || info.length + count > maxLen) return false;
    maxOps -= info.length - idx;
    if (maxOps < 0) return false;
    info.insertAll(idx, List.generate(count, (_) => GlyphInfo(0)));
    idx += count;
    return true;
  }

  /// Moves the cursor through the combined output and unread-input stream.
  void moveTo(int index) {
    if (!haveOutput) {
      idx = index.clamp(0, info.length);
      return;
    }
    final length = outInfo.length;
    if (index < 0 || index > length + info.length - idx) return;
    if (length < index) {
      final count = index - length;
      maxOps -= count;
      if (maxOps < 0) return;
      nextGlyphs(count);
    } else if (length > index) {
      final count = length - index;
      if (idx < count && !shiftForward(count - idx)) return;
      maxOps -= count;
      if (maxOps < 0) return;
      idx -= count;
      for (var i = 0; i < count; i++) {
        info[idx + i] = outInfo[index + i].copy();
      }
      outInfo.length = index;
    }
  }

  /// Collects the glyph indices present in this run.
  void collectGlyphs(IntSet output) {
    output.clear();
    for (final glyph in info) {
      output.add(glyph.glyph);
    }
  }

  /// Iterates grapheme boundaries in glyph-index space.
  Iterable<(int, int)> graphemesIterator() sync* {
    var start = 0;
    while (start < info.length) {
      var end = start + 1;
      while (end < info.length && info[end].isContinuation) {
        end++;
      }
      yield (start, end);
      start = end;
    }
  }

  /// Iterates equal-cluster glyph ranges.
  Iterable<(int, int)> clusterIterator() sync* {
    var start = 0;
    while (start < info.length) {
      var end = start + 1;
      while (end < info.length && info[end].cluster == info[start].cluster) {
        end++;
      }
      yield (start, end);
      start = end;
    }
  }

  /// Iterates syllable ranges, limiting each range to 64 glyphs.
  Iterable<(int, int)> syllableIterator() sync* {
    var start = 0;
    while (start < info.length) {
      final limit = math.min(start + 64, info.length);
      var end = start + 1;
      while (end < limit && info[end].syllable == info[start].syllable) {
        end++;
      }
      yield (start, end);
      start = end;
    }
  }

  /// Stably sorts glyphs before positioning and merges affected clusters.
  void sort(int start, int end, int Function(GlyphInfo, GlyphInfo) compare) {
    for (var i = start + 1; i < end; i++) {
      var j = i;
      while (j > start && compare(info[j - 1], info[i]) > 0) {
        j--;
      }
      if (i == j) continue;
      mergeClusters(j, i + 1);
      final glyph = info[i];
      for (var k = i; k > j; k--) {
        info[k] = info[k - 1];
      }
      info[j] = glyph;
    }
  }

  /// Merges a range of output clusters and equal-cluster neighbors.
  void mergeOutClustersImpl(int start, int end) {
    if (start < 0 || end > outInfo.length || start >= end) return;
    var cluster = outInfo[start].cluster;
    for (var i = start + 1; i < end; i++) {
      cluster = math.min(cluster, outInfo[i].cluster);
    }
    while (start > 0 && outInfo[start - 1].cluster == outInfo[start].cluster) {
      start--;
    }
    while (end < outInfo.length &&
        outInfo[end - 1].cluster == outInfo[end].cluster) {
      end++;
    }
    if (end == outInfo.length) {
      final endCluster = outInfo[end - 1].cluster;
      for (var i = idx; i < info.length && info[i].cluster == endCluster; i++) {
        info[i].setCluster(cluster, 0);
      }
    }
    for (var i = start; i < end; i++) {
      outInfo[i].setCluster(cluster, 0);
    }
  }

  /// Merges output clusters under a monotone cluster policy.
  void mergeOutClusters(int start, int end) {
    if (end - start >= 2 && isMonotone) mergeOutClustersImpl(start, end);
  }

  /// Merges an output grapheme under a grapheme cluster policy.
  void mergeOutGraphemeClusters(int start, int end) {
    if (end - start >= 2 && isGraphemes) mergeOutClustersImpl(start, end);
  }
}
