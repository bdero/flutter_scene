import '../../font/font_data.dart';
import 'buffer.dart';
import 'font.dart';
import 'harfbuzz.dart';
import 'ot_shape.dart';

final _plans = Expando<Map<String, OtShapePlan>>();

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
  final cache = _plans[font.face] ??= {};
  final key =
      '${buffer.direction.index}/${buffer.script}/${buffer.language}/${font.ptem}/${font.xScale}/${font.yScale}/$ignoreAat/'
      '${features.map((f) => '${f.tag}=${f.value}[${f.start}:${f.end}]').join(',')}';
  if (cache.length > 64) cache.clear();
  final plan = cache.putIfAbsent(
    key,
    () => OtShapePlan(font, buffer, features, ignoreAat: ignoreAat),
  );
  try {
    OtContext(plan, font, buffer, features).shape();
  } on FontFormatException {
    // An invalid optional glyph program cannot invalidate the whole run.
    buffer.clearPositions();
  }
}
