import '../../font/font_data.dart';
import 'buffer.dart';
import 'font.dart';
import 'harfbuzz.dart';
import 'ot_shape.dart';

final _plans = Expando<_PlanCache>();

final class _CachedPlan {
  _CachedPlan(
    ShapingFont font,
    ShapingBuffer buffer,
    List<ShapingFeature> features,
    this.ignoreAat,
  ) : direction = buffer.direction,
      script = buffer.script,
      language = buffer.language,
      ptem = font.ptem,
      xScale = font.xScale,
      yScale = font.yScale,
      features = List.of(features, growable: false),
      plan = OtShapePlan(font, buffer, features, ignoreAat: ignoreAat);

  final ShapingDirection direction;
  final String? script, language;
  final double ptem;
  final int xScale, yScale;
  final bool ignoreAat;
  final List<ShapingFeature> features;
  final OtShapePlan plan;

  bool matches(
    ShapingFont font,
    ShapingBuffer buffer,
    List<ShapingFeature> requested,
    bool ignoreAat,
  ) {
    if (direction != buffer.direction ||
        script != buffer.script ||
        language != buffer.language ||
        ptem != font.ptem ||
        xScale != font.xScale ||
        yScale != font.yScale ||
        this.ignoreAat != ignoreAat ||
        features.length != requested.length) {
      return false;
    }
    for (var i = 0; i < features.length; i++) {
      final a = features[i], b = requested[i];
      if (a.tag != b.tag ||
          a.value != b.value ||
          a.start != b.start ||
          a.end != b.end) {
        return false;
      }
    }
    return true;
  }
}

final class _PlanCache {
  final List<_CachedPlan> entries = [];
  _CachedPlan? last;

  OtShapePlan get(
    ShapingFont font,
    ShapingBuffer buffer,
    List<ShapingFeature> features,
    bool ignoreAat,
  ) {
    final recent = last;
    if (recent != null && recent.matches(font, buffer, features, ignoreAat)) {
      return recent.plan;
    }
    for (var i = entries.length - 1; i >= 0; i--) {
      final entry = entries[i];
      if (entry.matches(font, buffer, features, ignoreAat)) {
        last = entry;
        return entry.plan;
      }
    }
    final entry = _CachedPlan(font, buffer, features, ignoreAat);
    if (entries.length > 64) entries.clear();
    entries.add(entry);
    last = entry;
    return entry.plan;
  }
}

/// Shapes the buffer in place using the face's OpenType layout tables.
///
/// Where the reference would apply Apple Advanced Typography (`morx`,
/// `kerx`, `trak`), this throws [ShapingNotSupported] unless [ignoreAat],
/// which shapes from the OpenType tables alone, as the reference does when
/// built without AAT shaping.
void shape(
  ShapingFont font,
  ShapingBuffer buffer, {
  List<ShapingFeature> features = const [],
  String shaper = 'ot',
  bool ignoreAat = false,
}) {
  if (shaper != 'ot') throw ShapingNotSupported('shaper $shaper');
  buffer.guessSegmentProperties();
  if (buffer.info.isEmpty) {
    buffer.clearPositions();
    return;
  }
  final cache = _plans[font.face] ??= _PlanCache();
  final plan = cache.get(font, buffer, features, ignoreAat);
  try {
    OtContext(plan, font, buffer, features).shape();
  } on FontFormatException {
    // An invalid optional glyph program cannot invalidate the whole run.
    buffer.clearPositions();
  }
}
