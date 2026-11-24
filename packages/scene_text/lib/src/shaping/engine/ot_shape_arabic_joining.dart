import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'font.dart';
import 'ot_map.dart';
import 'ot_shape.dart';
import 'ot_shape_arabic.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_normalize.dart';

/// Shared cursive joining with simultaneous topographical features.
final class ComplexShaperArabicJoining extends OtComplexShaper {
  final _arabic = ComplexShaperArabic();

  /// Clears mark advances before positioning.
  @override
  ZeroWidthMarks get zeroWidthMarks => ZeroWidthMarks.byGdefEarly;

  /// Requires font-provided positioning.
  @override
  bool get fallbackPosition => false;

  /// Always considers canonical decompositions.
  @override
  NormalizationMode get normalizationPreference =>
      NormalizationMode.composedDiacriticsNoShortCircuit;

  /// Collects preprocessing, joining and presentation features in stages.
  @override
  void collectFeatures(OtMapBuilder builder) {
    builder.addGSUBPause(null);
    for (final tag in ['locl', 'ccmp', 'nukt']) {
      builder.enableFeature(tag);
    }
    builder.enableFeature('akhn', ffGlobal | ffManualZwj);
    builder.addGSUBPause(null);
    builder.addFeatureExt('rphf', ffManualZwj, 1);
    builder.addGSUBPause(null);
    builder.enableFeature('pref', ffGlobal | ffManualZwj);
    builder.addGSUBPause(null);
    for (final tag in [
      'rkrf',
      'abvf',
      'blwf',
      'half',
      'pstf',
      'vatu',
      'cjct',
    ]) {
      builder.enableFeature(tag, ffGlobal | ffManualZwj);
    }
    builder.addGSUBPause(null);
    for (final tag in ['isol', 'init', 'medi', 'fina']) {
      builder.addFeatureExt(tag, 0, 1);
    }
    builder.addGSUBPause(null);
    for (final tag in ['abvs', 'blws', 'haln', 'pres', 'psts']) {
      builder.enableFeature(tag, ffGlobal | ffManualZwj);
    }
  }

  /// Shares the contextual joining masks.
  @override
  void dataCreate(OtShapePlan plan) => _arabic.dataCreate(plan);

  /// Assigns forms and propagates Mongolian selector masks.
  @override
  void setupMasks(OtShapePlan plan, ShapingBuffer buffer, ShapingFont font) =>
      _arabic.setupMasks(plan, buffer, font);

  /// Prevents recomposition of split marks.
  @override
  int? compose(OtNormalizeContext context, int a, int b) {
    final category = UnicodeProperties.generalCategory(a);
    if (category == GeneralCategory.spacingMark ||
        category == GeneralCategory.nonspacingMark ||
        category == GeneralCategory.enclosingMark) {
      return null;
    }
    return UnicodeProperties.compose(a, b);
  }
}
