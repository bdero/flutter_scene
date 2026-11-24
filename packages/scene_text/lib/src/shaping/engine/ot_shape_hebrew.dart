import '../../unicode/unicode_properties.dart';
import 'buffer.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';
import 'ot_shape_normalize.dart';

/// Hebrew presentation-form composition and mark ordering.
final class ComplexShaperHebrew extends OtComplexShaper {
  /// Creates the Hebrew shaper.
  const ComplexShaperHebrew();

  /// Requires the Hebrew script system for mark positioning.
  @override
  String get gposTag => 'hebr';

  /// Composes presentation forms when mark positioning is unavailable.
  @override
  int? compose(OtNormalizeContext context, int a, int b) {
    final composed = UnicodeProperties.compose(a, b);
    if (composed != null || context.plan.hasGposMark) return composed;

    // Legacy fonts use presentation forms excluded from normalization.
    switch (b) {
      case 0x05b4:
        if (a == 0x05d9) return 0xfb1d;
      case 0x05b7:
        if (a == 0x05f2) return 0xfb1f;
        if (a == 0x05d0) return 0xfb2e;
      case 0x05b8:
        if (a == 0x05d0) return 0xfb2f;
      case 0x05b9:
        if (a == 0x05d5) return 0xfb4b;
      case 0x05bc:
        if (a >= 0x05d0 && a <= 0x05ea) {
          final form = _sDageshForms[a - 0x05d0];
          return form == 0 ? null : form;
        }
        if (a == 0xfb2a) return 0xfb2c;
        if (a == 0xfb2b) return 0xfb2d;
      case 0x05bf:
        return switch (a) {
          0x05d1 => 0xfb4c,
          0x05db => 0xfb4d,
          0x05e4 => 0xfb4e,
          _ => null,
        };
      case 0x05c1:
        if (a == 0x05e9) return 0xfb2a;
        if (a == 0xfb49) return 0xfb2c;
      case 0x05c2:
        if (a == 0x05e9) return 0xfb2b;
        if (a == 0xfb49) return 0xfb2d;
    }
    return null;
  }

  /// Places below marks before sheva or hiriq in vowel sequences.
  @override
  void reorderMarks(
    OtShapePlan plan,
    ShapingBuffer buffer,
    int start,
    int end,
  ) {
    final info = buffer.info;
    for (var i = start + 2; i < end; i++) {
      final c0 = info[i - 2].modifiedCombiningClass;
      final c1 = info[i - 1].modifiedCombiningClass;
      final c2 = info[i].modifiedCombiningClass;
      // Move meteg or a below mark before sheva or hiriq after a vowel.
      if ((c0 == 20 || c0 == 21) &&
          (c1 == 22 || c1 == 23) &&
          (c2 == 25 || c2 == 220)) {
        buffer.mergeClusters(i - 1, i + 1);
        final previous = info[i - 1];
        info[i - 1] = info[i];
        info[i] = previous;
        break;
      }
    }
  }
}

const _sDageshForms = <int>[
  0xfb30,
  0xfb31,
  0xfb32,
  0xfb33,
  0xfb34,
  0xfb35,
  0xfb36,
  0x0000,
  0xfb38,
  0xfb39,
  0xfb3a,
  0xfb3b,
  0xfb3c,
  0x0000,
  0xfb3e,
  0x0000,
  0xfb40,
  0xfb41,
  0x0000,
  0xfb43,
  0xfb44,
  0x0000,
  0xfb46,
  0xfb47,
  0xfb48,
  0xfb49,
  0xfb4a,
];
