import 'package:scene_text/src/shaping/engine/glyph.dart';
import 'package:scene_text/src/unicode/unicode_properties.dart';
import 'package:test/test.dart';

void main() {
  test('property reuse restores combining and default-ignorable state', () {
    final mark = GlyphInfo(0x0301);
    final initial = mark.unicodeProps;
    mark
      ..modifiedCombiningClass = 1
      ..clearContinuation()
      ..setUnicodeProps();
    expect(mark.unicodeProps, initial);
    expect(mark.modifiedCombiningClass, 230);
    final joiner = GlyphInfo(0x200d)..clearDefaultIgnorable();
    expect(joiner.isDefaultIgnorable, isFalse);
    joiner.setUnicodeProps();
    expect(joiner.isDefaultIgnorable, isTrue);
    expect(joiner.isZwj, isTrue);
  });

  test('property reuse follows codepoint changes and colliding entries', () {
    final info = GlyphInfo(0x41);
    expect(info.generalCategory, GeneralCategory.uppercaseLetter);
    info
      ..codepoint = 0x0301
      ..setUnicodeProps();
    expect(info.generalCategory, GeneralCategory.nonspacingMark);
    for (var cp = 0; cp < 0x2000; cp++) {
      GlyphInfo(cp);
    }
    info
      ..codepoint = 0x41
      ..setUnicodeProps();
    expect(info.generalCategory, GeneralCategory.uppercaseLetter);
    expect(info.isContinuation, isFalse);
    expect(info.modifiedCombiningClass, 0);
  });

  test('copy preserves customized properties independently', () {
    final info = GlyphInfo(0x0301, glyph: 5, cluster: 3, mask: 17)
      ..modifiedCombiningClass = 7
      ..glyphProps = 0x38
      ..ligProps = 35
      ..syllable = 2
      ..complexCategory = 4
      ..complexAux = 6;
    final copy = info.copy();
    expect(copy.modifiedCombiningClass, 7);
    expect(copy.glyph, 5);
    expect(copy.cluster, 3);
    expect(copy.mask, 17);
    expect(copy.glyphProps, 0x38);
    expect(copy.ligProps, 35);
    expect(copy.syllable, 2);
    expect(copy.complexCategory, 4);
    expect(copy.complexAux, 6);
    copy.setUnicodeProps();
    expect(info.modifiedCombiningClass, 7);
    expect(copy.modifiedCombiningClass, 230);
  });
}
