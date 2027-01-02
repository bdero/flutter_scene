@TestOn('vm')
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:scene_text/src/font/font_data.dart';
import 'package:scene_text/src/font/font_face.dart';
import 'package:scene_text/src/opentype/gdef.dart';
import 'package:scene_text/src/opentype/gpos.dart';
import 'package:scene_text/src/opentype/gsub.dart';
import 'package:scene_text/src/opentype/kern_table.dart';
import 'package:scene_text/src/opentype/layout_common.dart';
import 'package:scene_text/src/opentype/variation_store.dart';
import 'package:test/test.dart';

void main() {
  group('common layout structures', () {
    test('coverage formats preserve glyph order and indices', () {
      final first = Coverage.parse(_words([1, 3, 2, 3, 7]));
      final second = Coverage.parse(_words([2, 2, 2, 3, 0, 7, 7, 2]));
      for (final coverage in [first, second]) {
        expect(coverage.length, 3);
        expect(
          [
            for (final g in [1, 2, 3, 4, 7]) coverage.indexOf(g),
          ],
          [-1, 0, 1, -1, 2],
        );
        final glyphs = <int>[];
        coverage.forEachRange((first, last, index) {
          for (var g = first; g <= last; g++) {
            expect(coverage.indexOf(g), index + g - first);
            glyphs.add(g);
          }
        });
        expect(glyphs, [2, 3, 7]);
      }
    });

    test('a glyph listed twice keeps its first coverage index', () {
      // The dense index table, then the binary search.
      for (final last in [203, 9000]) {
        final coverage = Coverage.parse(_words([1, 6, 2, 3, 3, 4, last, last]));
        expect(coverage.length, 6);
        expect(
          [
            for (final g in [1, 2, 3, 4, last, last + 1]) coverage.indexOf(g),
          ],
          [-1, 0, 1, 3, 4, -1],
        );
        final glyphs = <int>[];
        coverage.forEachRange((first, last, index) {
          for (var g = first; g <= last; g++) {
            glyphs.add(g);
          }
        });
        expect(glyphs, [2, 3, 4, last]);
      }
    });

    test('a glyph two ranges share keeps its first coverage index', () {
      // Glyphs 5 to 6, 6 to 8, and 8 again.
      final coverage = Coverage.parse(
        _words([2, 3, 5, 6, 0, 6, 8, 2, 8, 8, 5]),
      );
      expect(coverage.length, 6);
      expect(
        [for (var g = 4; g < 10; g++) coverage.indexOf(g)],
        [-1, 0, 1, 3, 4, -1],
      );

      // The dense index table, then the binary search, past a 16-bit index.
      for (final last in [9, 9000]) {
        final high = Coverage.parse(_words([2, 2, 1, 5, 0, 5, last, 65535]));
        expect([high.indexOf(5), high.indexOf(6)], [4, 65536]);
      }
    });

    test('coverage rejects glyphs and ranges out of order', () {
      for (final words in [
        [1, 3, 2, 7, 3],
        [2, 2, 5, 7, 0, 6, 9, 3],
      ]) {
        expect(
          () => Coverage.parse(_words(words)),
          throwsA(isA<FontFormatException>()),
        );
      }
    });

    test('class formats preserve explicit and implicit class zero', () {
      final first = ClassDef.parse(_words([1, 2, 3, 1, 0, 4]));
      final second = ClassDef.parse(_words([2, 2, 2, 2, 1, 4, 4, 4]));
      for (final classes in [first, second]) {
        expect(
          [for (var g = 0; g < 6; g++) classes.classOf(g)],
          [0, 0, 1, 0, 4, 0],
        );
        final explicit = <int, int>{};
        classes.forEachRange((first, last, value) {
          for (var g = first; g <= last; g++) {
            if (value != 0) explicit[g] = value;
          }
        });
        expect(explicit, {2: 1, 4: 4});
      }
    });

    test('coverage preserves gaps and indices beyond the glyph id range', () {
      final coverage = Coverage.parse(
        _words([2, 3, 1, 3, 65534, 8, 9, 7, 65535, 65535, 0]),
      );
      expect(coverage.length, 65537);
      expect(
        [
          for (final glyph in [-1, 0, 1, 2, 3, 4, 8, 9, 10, 65535, 65536])
            coverage.indexOf(glyph),
        ],
        [-1, -1, 65534, 65535, 65536, -1, 7, 8, -1, 0, -1],
      );
      expect(Coverage.parse(_words([1, 0])).indexOf(0), -1);
      expect(Coverage.parse(_words([2, 0])).indexOf(65535), -1);
    });

    test('compact and sparse ranges preserve every membership result', () {
      for (final spacing in [3, 500]) {
        final coverageWords = <int>[2, 32];
        final classWords = <int>[2, 32];
        final indices = <int, int>{};
        final values = <int, int>{};
        for (var i = 0; i < 32; i++) {
          final first = i * spacing;
          final index = 65534 - i;
          coverageWords.addAll([first, first + 1, index]);
          classWords.addAll([first, first + 1, i * 1000]);
          indices[first] = index;
          indices[first + 1] = index + 1;
          values[first] = values[first + 1] = i * 1000;
        }
        final coverage = Coverage.parse(_words(coverageWords));
        final classes = ClassDef.parse(_words(classWords));
        for (var glyph = -1; glyph <= 31 * spacing + 2; glyph++) {
          expect(coverage.indexOf(glyph), indices[glyph] ?? -1);
          expect(classes.classOf(glyph), values[glyph] ?? 0);
        }
      }
      final coverage = Coverage.parse(_words([2, 1, 1, 3, 65534]));
      expect(coverage.indexOf(3), 65536);
    });

    test('sparse compact coverage preserves isolated ranges and holes', () {
      final words = <int>[2, 16];
      final expected = <int, int>{};
      for (var i = 0; i < 16; i++) {
        final glyph = 17 + i * 97;
        final index = 65535 - i * 3;
        words.addAll([glyph, glyph, index]);
        expected[glyph] = index;
      }
      final coverage = Coverage.parse(_words(words));
      for (var glyph = -1; glyph <= 17 + 15 * 97 + 1; glyph++) {
        expect(coverage.indexOf(glyph), expected[glyph] ?? -1);
      }
    });

    test('classes retain the glyph limit and full unsigned class values', () {
      final classes = ClassDef.parse(_words([1, 65534, 3, 65535, 8, 9]));
      expect(
        [
          for (final glyph in [-1, 65533, 65534, 65535, 65536])
            classes.classOf(glyph),
        ],
        [0, 0, 65535, 8, 0],
      );
      expect(ClassDef.parse(_words([1, 0, 0])).classOf(0), 0);
      expect(ClassDef.parse(_words([2, 0])).classOf(65535), 0);
    });

    for (final (format, packed, expected) in [
      (1, 0xb100, [-2, -1, 0, 1]),
      (2, 0x8f07, [-8, -1, 0, 7]),
      (3, 0x807f, [-128, 127]),
    ]) {
      test('device format $format decodes signed packed deltas', () {
        final device =
            DeviceTable.parse(_words([10, 9 + expected.length, format, packed]))
                as HintingDevice;
        expect(device.startSize, 10);
        expect(device.endSize, 9 + expected.length);
        expect(device.values, expected);
      });
    }

    test('variation devices preserve outer and inner indices', () {
      final device =
          DeviceTable.parse(_words([12, 34, 0x8000])) as VariationDevice;
      expect(device.outerIndex, 12);
      expect(device.innerIndex, 34);
    });

    test(
      'scripts, default and tagged languages and raw feature parameters',
      () {
        final script = _Build([0, 1, 0x5552, 0x4420, 0]);
        script.set(0, script.add([0, 0xffff, 2, 0, 2]));
        script.set(8, script.add([0, 1, 1, 3]));
        final list = _Build([1, 0x6172, 0x6162, 8]);
        list.append(script.bytes);
        final parsed = ScriptList.parse(list.font);
        expect(parsed.records.single.tag, 'arab');
        final arab = parsed.records.single.value!;
        expect(arab.defaultLangSys!.requiredFeatureIndex, 0xffff);
        expect(arab.defaultLangSys!.featureIndices, [0, 2]);
        expect(arab.languages.single.tag, 'URD ');
        expect(arab.languages.single.value!.requiredFeatureIndex, 1);
        expect(arab.languages.single.value!.featureIndices, [3]);
        final feature = LayoutFeature.parse(_words([8, 2, 4, 7, 123]));
        expect(feature.lookupIndices, [4, 7]);
        expect(feature.paramsOffset, 8);
        expect(feature.params!.u16(0), 123);
        final featureList = FeatureList.parse(
          _words([1, 0x6b65, 0x726e, 8, 0, 1, 4]),
        );
        expect(featureList.records.single.tag, 'kern');
        expect(featureList.records.single.value!.lookupIndices, [4]);
      },
    );

    test('all five condition formats and feature substitutions', () {
      final axis =
          LayoutCondition.parse(_words([1, 2, -8192, 12288]))
              as AxisRangeCondition;
      expect((axis.axisIndex, axis.minimum, axis.maximum), (2, -0.5, 0.75));
      final value =
          LayoutCondition.parse(_words([2, -7, 1, 2])) as ValueCondition;
      expect((value.defaultValue, value.variationIndex), (-7, 65538));
      for (final format in [3, 4]) {
        final condition = _Build([format]);
        condition.bytes.addAll([1, 0, 0, 6]);
        condition.add([1, 0, 0, 16384]);
        final parsed = LayoutCondition.parse(condition.font);
        final children = parsed is AndCondition
            ? parsed.conditions
            : (parsed as OrCondition).conditions;
        expect(children.single, isA<AxisRangeCondition>());
      }
      final negate = _Build([5]);
      negate.bytes.addAll([0, 0, 5]);
      negate.add([1, 0, 0, 16384]);
      expect(
        (LayoutCondition.parse(negate.font) as NegateCondition).condition,
        isA<AxisRangeCondition>(),
      );
      final variations = _Build([1, 0, 0, 1, 0, 0, 0, 0]);
      final conditionSet = variations.add([1, 0, 6, 1, 0, 0, 16384]);
      variations.set32(8, conditionSet);
      final substitution = variations.add([1, 0, 1, 2, 0, 12, 0, 1, 9]);
      variations.set32(12, substitution);
      final parsed = FeatureVariations.parse(variations.font).records.single;
      expect(parsed.conditionSet!.conditions.single, isA<AxisRangeCondition>());
      expect(parsed.substitutions!.substitutions.single.featureIndex, 2);
      expect(
        parsed
            .substitutions!
            .substitutions
            .single
            .alternateFeature!
            .lookupIndices,
        [9],
      );
    });

    test('bad default languages preserve valid tagged languages', () {
      final script = _Build([65535, 1, 0x5552, 0x4420, 10, 0, 0xffff, 1, 2]);
      final parsed = LayoutScript.parse(script.font);
      expect(parsed.defaultLangSys, isNull);
      expect(parsed.languages.single.value!.featureIndices, [2]);
    });

    test('condition null offsets and deep negation terminate safely', () {
      expect(
        (LayoutCondition.parse(_words([5, 0, 0])) as NegateCondition).condition,
        isNull,
      );
      final bytes = <int>[
        for (var i = 0; i < 40; i++) ...[0, 5, 0, 0, 5],
        ..._Build([1, 0, 0, 16384]).bytes,
      ];
      LayoutCondition? condition = LayoutCondition.parse(
        FontBytes(ByteData.sublistView(Uint8List.fromList(bytes))),
      );
      var depth = 0;
      while (condition is NegateCondition) {
        condition = condition.condition;
        depth++;
      }
      expect(condition, isNull);
      expect(depth, 32);
    });

    test('truncated coverage and class counts retain available entries', () {
      expect(Coverage.parse(_words([1, 100, 7, 8])).length, 2);
      expect(ClassDef.parse(_words([1, 3, 100, 2])).classOf(3), 2);
      expect(ClassDef.parse(_words([2, 100, 5, 6, 3])).classOf(6), 3);
    });
  });

  group('GSUB', () {
    for (final format in [1, 2]) {
      test('single format $format', () {
        final sub = _singleSub(format);
        final lookup = GsubTable.parse(_layout(1, [sub])).lookup(0)!;
        final single = lookup.subtables.single as SingleSubstitution;
        expect(single.format, format);
        expect(single.coverage!.indexOf(3), 0);
        expect(
          format == 1
              ? (3 + single.deltaGlyphId!) & 65535
              : single.substitutes.single,
          5,
        );
      });
    }
    test('multiple substitution', () {
      final sub = _Build([1, 0, 1, 0]);
      sub.set(2, sub.add([1, 1, 3]));
      sub.set(6, sub.add([2, 5, 6]));
      final parsed =
          GsubTable.parse(_layout(2, [sub.bytes])).lookup(0)!.subtables.single
              as MultipleSubstitution;
      expect(parsed.sequences.single, [5, 6]);
    });
    test('alternate substitution', () {
      final sub = _Build([1, 0, 1, 0]);
      sub.set(2, sub.add([1, 1, 3]));
      sub.set(6, sub.add([2, 5, 6]));
      final parsed =
          GsubTable.parse(_layout(3, [sub.bytes])).lookup(0)!.subtables.single
              as AlternateSubstitution;
      expect(parsed.alternateSets.single, [5, 6]);
    });
    test('ligature substitution', () {
      final sub = _Build([1, 0, 1, 0]);
      sub.set(2, sub.add([1, 1, 3]));
      sub.set(6, sub.add([1, 4, 9, 3, 4, 5]));
      final parsed =
          GsubTable.parse(_layout(4, [sub.bytes])).lookup(0)!.subtables.single
              as LigatureSubstitution;
      final ligature = parsed.ligatureSets.single!.single!;
      expect(ligature.glyph, 9);
      expect(ligature.components, [4, 5]);
    });
    test('reverse chained single substitution', () {
      final sub = _Build([1, 0, 1, 0, 1, 0, 1, 9]);
      sub.set(2, sub.add([1, 1, 3]));
      sub.set(6, sub.add([1, 1, 2]));
      sub.set(10, sub.add([1, 1, 4]));
      final parsed =
          GsubTable.parse(_layout(8, [sub.bytes])).lookup(0)!.subtables.single
              as ReverseChainedSingleSubstitution;
      expect(parsed.substitutes, [9]);
      expect(parsed.backtrackCoverages.single!.indexOf(2), 0);
      expect(parsed.lookaheadCoverages.single!.indexOf(4), 0);
    });
    test('extensions unwrap and discard mismatched types', () {
      final table = GsubTable.parse(
        _layout(
          7,
          [_extension(1, _singleSub(1)), _extension(2, _singleSub(2))],
          flag: 0x10,
          markSet: 7,
        ),
      );
      final lookup = table.lookup(0)!;
      expect(lookup.type, 1);
      expect(lookup.markFilteringSet, 7);
      expect(lookup.subtables.first, isA<SingleSubstitution>());
      expect(lookup.subtables.last, isNull);
      expect(identical(lookup, table.lookup(0)), isTrue);
      expect(table.lookup(-1), isNull);
      expect(table.lookup(1), isNull);
    });
    test('an invalid first extension leaves later extensions absent', () {
      final lookup = GsubTable.parse(
        _layout(7, [
          _Build([2, 1, 0, 8]).bytes,
          _extension(1, _singleSub(1)),
        ]),
      ).lookup(0)!;
      expect(lookup.subtables, everyElement(isNull));
    });

    test('bad child offsets and truncated lookup counts are neutered', () {
      final sub = _Build([1, 65535, 2]);
      final table = GsubTable.parse(_layout(1, [sub.bytes]));
      expect(
        (table.lookup(0)!.subtables.single as SingleSubstitution).coverage,
        isNull,
      );
      final bytes = _Build([1, 0, 0, 0, 10, 65535, 0]);
      expect(GsubTable.parse(bytes.font).lookupCount, 1);
      expect(GsubTable.parse(bytes.font).lookup(0), isNull);
    });
  });

  for (final gpos in [false, true]) {
    for (final chained in [false, true]) {
      for (final format in [1, 2, 3]) {
        test(
          '${gpos ? 'GPOS' : 'GSUB'} ${chained ? 'chained context' : 'context'} format $format',
          () {
            final sub = _context(format, chained);
            final type = (gpos ? 7 : 5) + (chained ? 1 : 0);
            final LayoutSubtable parsed = gpos
                ? GposTable.parse(
                    _layout(type, [sub]),
                  ).lookup(0)!.subtables.single!
                : GsubTable.parse(
                    _layout(type, [sub]),
                  ).lookup(0)!.subtables.single!;
            expect(parsed.format, format);
            if (parsed is ContextSubtable) {
              final records = format == 3
                  ? parsed.lookupRecords
                  : parsed.ruleSets.single!.single!.lookupRecords;
              expect(records.single.sequenceIndex, 1);
              expect(records.single.lookupListIndex, 2);
              if (format < 3) {
                expect(parsed.ruleSets.single!.single!.input, [4]);
              }
              if (format == 2) expect(parsed.classDef!.classOf(3), 1);
              if (format == 3) expect(parsed.coverages.length, 2);
            } else {
              final context = parsed as ChainedContextSubtable;
              final records = format == 3
                  ? context.lookupRecords
                  : context.ruleSets.single!.single!.lookupRecords;
              expect(records.single.sequenceIndex, 1);
              expect(records.single.lookupListIndex, 2);
              if (format < 3) {
                final rule = context.ruleSets.single!.single!;
                expect(rule.backtrack, [2]);
                expect(rule.input, [4]);
                expect(rule.lookahead, [5]);
              } else {
                expect(context.backtrackCoverages.single!.indexOf(2), 0);
                expect(context.inputCoverages.length, 2);
                expect(context.lookaheadCoverages.single!.indexOf(5), 0);
              }
            }
          },
        );
      }
    }
  }

  for (final gpos in [false, true]) {
    for (final chained in [false, true]) {
      for (final offset in [0, 65535]) {
        test('${gpos ? 'GPOS' : 'GSUB'} class context reads class definition '
            'offset $offset as all class 0', () {
          final data = _Build([])..append(_context(2, chained));
          data.set(4, offset);
          final type = (gpos ? 7 : 5) + (chained ? 1 : 0);
          final subtable = gpos
              ? GposTable.parse(
                  _layout(type, [data.bytes]),
                ).lookup(0)!.subtables.single
              : GsubTable.parse(
                  _layout(type, [data.bytes]),
                ).lookup(0)!.subtables.single;
          if (chained) {
            final context = subtable! as ChainedContextSubtable;
            expect(context.backtrackClassDef, isNull);
            expect(context.inputClassDef, isNotNull);
          } else {
            expect((subtable! as ContextSubtable).classDef, isNull);
          }
        });
      }
    }
  }

  group('GPOS', () {
    for (final format in [1, 2]) {
      test('single format $format retains every value field and device', () {
        final sub = _positionSingle(format);
        final parsed =
            GposTable.parse(_layout(1, [sub])).lookup(0)!.subtables.single
                as SinglePositioning;
        expect(parsed.format, format);
        final value = parsed.values.single;
        expect(value.format, 0xff);
        expect(
          [value.xPlacement, value.yPlacement, value.xAdvance, value.yAdvance],
          [-1, 2, -3, 4],
        );
        for (final device in [
          value.xPlacementDevice,
          value.yPlacementDevice,
          value.xAdvanceDevice,
          value.yAdvanceDevice,
        ]) {
          expect((device as VariationDevice).outerIndex, 3);
          expect(device.innerIndex, 5);
        }
      });
    }
    test('pair format 1 resolves devices from the pair set', () {
      final sub = _Build([1, 0, 0x11, 4, 1, 0]);
      sub.set(2, sub.add([1, 1, 3]));
      sub.set(10, sub.add([1, 4, -20, 10, 9, 7, 8, 0x8000]));
      final parsed =
          GposTable.parse(_layout(2, [sub.bytes])).lookup(0)!.subtables.single
              as PairPositioning1;
      final pair = parsed.pairSets.single!.single;
      expect(pair.secondGlyph, 4);
      expect(pair.value1.xPlacement, -20);
      expect(pair.value2.xAdvance, 9);
      expect((pair.value1.xPlacementDevice as VariationDevice).outerIndex, 7);
    });
    test('pair set search retains first duplicates and unordered entries', () {
      for (final glyphs in [
        [1, 2, 3, 3, 4, 5, 6, 7, 8, 9],
        [9, 2, 3, 3, 4, 5, 6, 7, 8, 1],
        [3, 2, 3],
      ]) {
        final words = <int>[1, 0, 4, 0, 1, 12, glyphs.length];
        for (var i = 0; i < glyphs.length; i++) {
          words.addAll([glyphs[i], -i - 1]);
        }
        final pair = PairPositioning1.parse(_words(words));
        for (var glyph = 0; glyph < 11; glyph++) {
          final index = glyphs.indexOf(glyph);
          expect(
            pair.record(0, glyph)?.value1.xAdvance,
            index < 0 ? null : -index - 1,
          );
        }
        expect(pair.record(-1, 3), isNull);
        expect(pair.record(1, 3), isNull);
      }
    });

    test('pair format 2 reads class pairs without expanding the matrix', () {
      final sub = _Build([2, 0, 4, 1, 0, 0, 2, 2, -1, 2, -3, 4, -5, 6, -7, 8]);
      sub.set(2, sub.add([1, 1, 3]));
      sub.set(8, sub.add([1, 3, 1, 1]));
      sub.set(10, sub.add([2, 1, 4, 4, 1]));
      final parsed =
          GposTable.parse(_layout(2, [sub.bytes])).lookup(0)!.subtables.single
              as PairPositioning2;
      expect(parsed.recordCount, 4);
      expect(parsed.classDef1!.classOf(3), 1);
      expect(parsed.classDef2!.classOf(4), 1);
      expect(parsed.record(1, 1)!.value1.xAdvance, -7);
      expect(parsed.record(1, 1)!.value2.xPlacement, 8);
      expect(parsed.record(2, 0), isNull);
    });
    test('class pair cache retains devices and zero-size matrix bounds', () {
      final pair = PairPositioning2.parse(
        _words([2, 0, 0x14, 0, 0, 0, 1, 1, -8, 20, 7, 9, 0x8000]),
      );
      for (var i = 0; i < 3; i++) {
        final record = pair.record(0, 0)!;
        expect(record.value1.xAdvance, -8);
        final device = record.value1.xPlacementDevice as VariationDevice;
        expect(device.outerIndex, 7);
        expect(device.innerIndex, 9);
        expect(pair.record(-1, 0), isNull);
        expect(pair.record(0, 1), isNull);
      }
      final zero = PairPositioning2.parse(
        _words([2, 0, 0, 0, 0, 0, 65535, 65535]),
      );
      expect(zero.recordCount, 0);
      expect(zero.record(65534, 65534)!.value1.xAdvance, 0);
      expect(zero.record(65535, 0), isNull);
      expect(identical(zero.record(0, 0), zero.record(65534, 65534)), isTrue);
    });

    test('cursive positioning retains all anchor formats', () {
      final sub = _Build([1, 0, 2, 0, 0, 0, 0]);
      sub.set(2, sub.add([1, 2, 3, 4]));
      sub.set(6, sub.add([1, 10, -20]));
      sub.set(8, sub.add([2, 30, 40, 9]));
      sub.set(10, sub.add([3, 50, 60, 10, 16, 1, 2, 0x8000, 3, 4, 0x8000]));
      final parsed =
          GposTable.parse(_layout(3, [sub.bytes])).lookup(0)!.subtables.single
              as CursivePositioning;
      expect(parsed.entries[0].entryAnchor!.format, 1);
      expect(parsed.entries[0].entryAnchor!.y, -20);
      expect(parsed.entries[0].exitAnchor!.pointIndex, 9);
      expect(parsed.entries[1].entryAnchor!.format, 3);
      expect(
        (parsed.entries[1].entryAnchor!.xDevice as VariationDevice).innerIndex,
        2,
      );
      expect(
        (parsed.entries[1].entryAnchor!.yDevice as VariationDevice).innerIndex,
        4,
      );
      expect(parsed.entries[1].exitAnchor, isNull);
    });
    for (final type in [4, 5, 6]) {
      test('mark positioning type $type preserves class anchors', () {
        final sub = _markPositioning(type);
        final parsed = GposTable.parse(
          _layout(type, [sub]),
        ).lookup(0)!.subtables.single!;
        final (marks, anchors) = switch (parsed) {
          MarkBasePositioning p => (p.marks!, p.baseAnchors!),
          MarkLigaturePositioning p => (p.marks!, p.ligatureAnchors!.single!),
          MarkMarkPositioning p => (p.marks!, p.mark2Anchors!),
          _ => throw StateError('wrong mark positioning type'),
        };
        expect(marks.single.classValue, 1);
        expect(marks.single.anchor!.x, 10);
        expect(anchors.single[0], isNull);
        expect(anchors.single[1]!.x, 30);
      });
    }
    test('extensions unwrap and preserve invalid subtable slots', () {
      final parsed = GposTable.parse(
        _layout(
          9,
          [
            _extension(1, _positionSingle(1)),
            _extension(2, _positionSingle(2)),
          ],
          flag: 0x10,
          markSet: 3,
        ),
      );
      final lookup = parsed.lookup(0)!;
      expect(lookup.type, 1);
      expect(lookup.markFilteringSet, 3);
      expect(lookup.subtables.first, isA<SinglePositioning>());
      expect(lookup.subtables.last, isNull);
      expect(identical(lookup, parsed.lookup(0)), isTrue);
    });
    test('shared lookup, subtable and pair set offsets decode once', () {
      final raw = _layout(1, [_positionSingle(1)]).from(14);
      final data = _Build([1, 0, 0, 0, 10, 2, 6, 6]);
      data.append([for (var i = 0; i < raw.length; i++) raw.u8(i)]);
      final table = GposTable.parse(data.font);
      expect(identical(table.lookup(0), table.lookup(1)), isTrue);
      final lookupData = _Build([1, 0, 2, 10, 10])..append(_positionSingle(1));
      final lookup = GposLookup.parse(lookupData.font);
      expect(identical(lookup.subtables[0], lookup.subtables[1]), isTrue);
      final pair = PairPositioning1.parse(
        _words([1, 0, 4, 0, 2, 14, 14, 1, 4, -10]),
      );
      expect(identical(pair.pairSets[0], pair.pairSets[1]), isTrue);
    });

    test('shared ligature, anchor and device targets decode once', () {
      final ligature = MarkLigaturePositioning.parse(
        _words([1, 0, 0, 2, 0, 12, 2, 6, 6, 1, 0, 6, 1, 30, 40]),
      );
      expect(
        identical(ligature.ligatureAnchors![0], ligature.ligatureAnchors![1]),
        isTrue,
      );
      final cursive = CursivePositioning.parse(
        _words([1, 0, 1, 10, 10, 1, 20, 30]),
      );
      expect(
        identical(
          cursive.entries.single.entryAnchor,
          cursive.entries.single.exitAnchor,
        ),
        isTrue,
      );
      final single = SinglePositioning.parse(
        _words([2, 0, 0x10, 2, 12, 12, 7, 8, 0x8000]),
      );
      expect(
        identical(
          single.values[0].xPlacementDevice,
          single.values[1].xPlacementDevice,
        ),
        isTrue,
      );
    });

    test('zero-size single values are bounded by coverage and shared', () {
      final single = SinglePositioning.parse(
        _words([2, 8, 0, 65535, 1, 2, 3, 4]),
      );
      expect(single.values.length, 2);
      expect(identical(single.values[0], single.values[1]), isTrue);
    });

    test('truncated value counts retain complete records', () {
      final single = SinglePositioning.parse(_words([2, 0, 4, 65535, -7]));
      expect(single.values.single.xAdvance, -7);
      final pair = PairPositioning2.parse(_words([2, 0, 4, 0, 0, 0, 2, 2, -8]));
      expect(pair.recordCount, 1);
      expect(pair.record(0, 0)!.value1.xAdvance, -8);
      expect(pair.record(0, 1), isNull);
    });

    test('malformed devices leave their value record usable', () {
      final parsed = SinglePositioning.parse(_words([1, 0, 0x14, -8, 65535]));
      expect(parsed.values.single.xAdvance, -8);
      expect(parsed.values.single.xPlacementDevice, isNull);
    });
  });

  group('GDEF', () {
    for (final minor in [0, 1, 2, 3]) {
      test('version 1.$minor classes and available optional tables', () {
        final data = _Build([
          1,
          minor,
          0,
          0,
          0,
          0,
          if (minor >= 2) 0,
          if (minor >= 3) ...[0, 0],
        ]);
        data.set(4, data.add([1, 3, 1, 2]));
        data.set(10, data.add([2, 1, 4, 4, 7]));
        if (minor >= 2) data.set(12, data.add([1, 1, 0, 8, 1, 1, 4]));
        if (minor >= 3) data.set32(14, data.append(_variationStore()));
        final parsed = GdefTable.parse(data.font);
        expect(parsed.glyphClassDef!.classOf(3), 2);
        expect(parsed.markAttachClassDef!.classOf(4), 7);
        expect(parsed.markGlyphSets?.single?.indexOf(4), minor >= 2 ? 0 : null);
        expect(
          parsed.itemVariationStore?.delta(0, 0, [0.5]),
          minor >= 3 ? 15 : null,
        );
      });
    }
    test('variation stores preserve valid items beside bad offsets', () {
      final data = _words([
        1,
        0,
        16,
        2,
        0,
        65535,
        0,
        26,
        1,
        1,
        0,
        16384,
        16384,
        1,
        1,
        1,
        0,
        30,
      ]);
      final store = layoutVariationStore(data)!;
      expect(store.delta(0, 0, [0.5]), 0);
      expect(store.delta(1, 0, [0.5]), 15);
    });

    test('variation store row and column counts truncate independently', () {
      final rows = _Build([])..append(_variationStore());
      rows.set(22, 65535);
      final rowStore = layoutVariationStore(rows.font)!;
      expect(rowStore.delta(0, 0, [0.5]), 15);
      expect(layoutGuard(() => rowStore.delta(0, 1, [0.5])), isNull);
      final columns = _words([
        1,
        0,
        16,
        2,
        0,
        36,
        0,
        26,
        1,
        1,
        0,
        16384,
        16384,
        1,
        1,
        1,
        0,
        30,
        2,
        1,
        3,
        0,
      ]);
      final columnStore = layoutVariationStore(columns)!;
      expect(layoutGuard(() => columnStore.delta(0, 0, [0.5])), isNull);
      expect(columnStore.delta(1, 0, [0.5]), 15);
    });

    test('bad children do not remove the GDEF header', () {
      final parsed = GdefTable.parse(
        _words([1, 3, 65535, 65535, 65535, 65535, 65535, 0xffff, 0xffff]),
      );
      expect(parsed.glyphClassDef, isNull);
      expect(parsed.markAttachClassDef, isNull);
      expect(parsed.markGlyphSets, isNull);
      expect(parsed.itemVariationStore, isNull);
    });
  });

  group('legacy kern', () {
    test('OpenType format 0 and flags', () {
      final parsed = KernTable.parse(
        _words([0, 1, 0, 20, 0x000f, 1, 0, 0, 0, 3, 4, -25]),
      )!;
      final sub = parsed.subtables.single!;
      expect(sub.horizontal, isTrue);
      expect(sub.minimum, isTrue);
      expect(sub.crossStream, isTrue);
      expect(sub.override, isTrue);
      expect((sub.data as KernPairs).adjustment(3, 4), -25);
    });
    test('Apple format 0 and variation flags', () {
      final parsed = KernTable.parse(
        _words([1, 0, 0, 1, 0, 22, 0x6000, 5, 1, 0, 0, 0, 3, 4, -25]),
      )!;
      final sub = parsed.subtables.single!;
      expect(sub.horizontal, isTrue);
      expect(sub.crossStream, isTrue);
      expect(sub.variation, isTrue);
      expect(sub.tupleIndex, 5);
      expect((sub.data as KernPairs).pairs.single.value, -25);
    });
    for (final apple in [false, true]) {
      test(
        '${apple ? 'Apple' : 'OpenType'} format 2 uses byte class offsets',
        () {
          final header = apple ? 8 : 6;
          final sub = _Build(apple ? [0, 0, 2, 0] : [0, 0, 0x0201]);
          sub.add([4, header + 8, header + 14, header + 20]);
          sub.add([3, 1, header + 24]);
          sub.add([4, 1, 2]);
          sub.add([0, 0, 0, -40]);
          if (apple) {
            sub.set32(0, sub.bytes.length);
          } else {
            sub.set(2, sub.bytes.length);
          }
          final table = _Build(apple ? [1, 0, 0, 1] : [0, 1]);
          table.append(sub.bytes);
          final classes =
              KernTable.parse(table.font)!.subtables.single!.data
                  as KernClasses;
          expect(classes.rowWidth, 4);
          expect(classes.adjustment(3, 4), -40);
          expect(classes.adjustment(1, 1), 0);
          expect(classes.adjustment(1, 4), 0);
          expect(classes.adjustment(3, 1), 0);
          expect(
            classes.left!.offsetOf(1, fallback: classes.arrayOffset),
            classes.arrayOffset,
          );
          expect(classes.right!.offsetOf(1), 0);
        },
      );
    }
    test('Apple format 3 indexes glyph classes into a compact value array', () {
      final table = _Build([1, 0, 0, 1]);
      final sub = _Build([0, 0, 3, 0]);
      sub.add([5]);
      sub.bytes.addAll([2, 2, 2, 0]);
      sub.add([0, -50]);
      sub.bytes.addAll([0, 0, 0, 1, 0]);
      sub.bytes.addAll([0, 0, 0, 0, 1]);
      sub.bytes.addAll([0, 0, 0, 1]);
      sub.set32(0, sub.bytes.length);
      table.append(sub.bytes);
      final indexes =
          KernTable.parse(table.font)!.subtables.single!.data as KernIndexes;
      expect(indexes.glyphCount, 5);
      expect(indexes.adjustment(3, 4), -50);
      expect(indexes.adjustment(1, 1), 0);
    });
    test('format 1 is recorded without decoding its state machine', () {
      final parsed = KernTable.parse(_words([0, 1, 0, 6, 0x0101]))!;
      expect(parsed.subtables.single!.data, isA<KernStateMachine>());
    });
    test('invalid header is absent', () {
      expect(KernTable.parse(_words([9, 1])), isNull);
      expect(KernTable.parse(_words([0])), isNull);
    });
  });

  test('malformed table headers are cached as absent', () {
    final face = FontFace.parse(
      File('test/fonts/scene_text_test.ttf').readAsBytesSync(),
    );
    final data = face.tableBytes('GPOS')!;
    data.setUint16(0, 9);
    expect(gposTableOf(face), isNull);
    data.setUint16(0, 1);
    expect(gposTableOf(face), isNull);
  });

  test('face table caches are shared by variable instances', () {
    final face = FontFace.parse(
      File('test/fonts/scene_text_test.ttf').readAsBytesSync(),
    );
    final instance = face.instance({});
    expect(gposTableOf(face), isNotNull);
    expect(identical(gposTableOf(face), gposTableOf(instance)), isTrue);
    expect(gsubTableOf(face), isNull);
  });

  test(
    'DecoType lookups and subtables remain available during a full walk',
    () {
      final face = FontFace.parse(File(_decoType).readAsBytesSync());
      final gsub = gsubTableOf(face)!;
      final gpos = gposTableOf(face)!;
      expect(gsub.lookupCount, greaterThan(0));
      expect(gpos.lookupCount, greaterThan(0));
      for (var i = 0; i < gsub.lookupCount; i++) {
        expect(gsub.lookup(i), isNotNull);
        expect(gsub.lookup(i)!.subtables, everyElement(isNotNull));
      }
      for (var i = 0; i < gpos.lookupCount; i++) {
        expect(gpos.lookup(i), isNotNull);
        expect(gpos.lookup(i)!.subtables, everyElement(isNotNull));
      }
    },
    skip: !File(_decoType).existsSync() ? 'system font absent' : false,
  );

  test(
    '2000 corrupted corpus layout tables can be walked without throwing',
    () {
      final corpus = <(String, Uint8List)>[];
      for (final file in _corpusFiles()) {
        try {
          corpus.addAll(_rawTables(file.readAsBytesSync()));
        } on FontFormatException {
          // Unsupported containers do not contribute table bytes.
        }
      }
      expect(corpus, isNotEmpty);
      final random = Random(0x6c61796f);
      for (var trial = 0; trial < 2000; trial++) {
        final (tag, original) = corpus[trial % corpus.length];
        final data = Uint8List.fromList(original);
        if (data.isEmpty) continue;
        for (
          var edit = 0, count = 1 + random.nextInt(5);
          edit < count;
          edit++
        ) {
          data[random.nextInt(data.length)] = random.nextInt(256);
        }
        final cut = random.nextInt(10) == 0
            ? random.nextInt(data.length)
            : data.length;
        final bytes = FontBytes(ByteData.sublistView(data, 0, cut));
        _walkTable(tag, bytes);
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

const _decoType = '/System/Library/Fonts/DecoTypeNastaleeqUrdu.ttc';
const _reference =
    '/Users/bdero/projects/flutter_scene_root/reference/harfbuzz-14.6.0/test/shape/data';

FontBytes _words(List<int> words) => _Build(words).font;

final class _Build {
  _Build(List<int> words) {
    add(words);
  }
  final List<int> bytes = [];
  FontBytes get font =>
      FontBytes(ByteData.sublistView(Uint8List.fromList(bytes)));
  int add(List<int> words) {
    final at = bytes.length;
    for (final word in words) {
      bytes.addAll([(word >> 8) & 255, word & 255]);
    }
    return at;
  }

  int append(List<int> data) {
    final at = bytes.length;
    bytes.addAll(data);
    return at;
  }

  void set(int offset, int value) {
    bytes[offset] = (value >> 8) & 255;
    bytes[offset + 1] = value & 255;
  }

  void set32(int offset, int value) {
    set(offset, value ~/ 65536);
    set(offset + 2, value & 65535);
  }
}

FontBytes _layout(
  int type,
  List<List<int>> subtables, {
  int flag = 0,
  int markSet = 0,
}) {
  final data = _Build([
    1,
    0,
    0,
    0,
    10,
    1,
    4,
    type,
    flag,
    subtables.length,
    for (var i = 0; i < subtables.length; i++) 0,
    if (flag & 0x10 != 0) markSet,
  ]);
  for (var i = 0; i < subtables.length; i++) {
    data.set(20 + i * 2, data.append(subtables[i]) - 14);
  }
  return data.font;
}

List<int> _extension(int type, List<int> subtable) =>
    (_Build([1, type, 0, 8])..append(subtable)).bytes;

List<int> _singleSub(int format) {
  final data = _Build(format == 1 ? [1, 0, 2] : [2, 0, 1, 5]);
  data.set(2, data.add([1, 1, 3]));
  return data.bytes;
}

List<int> _positionSingle(int format) {
  final data = _Build([
    format,
    0,
    0xff,
    if (format == 2) 1,
    -1,
    2,
    -3,
    4,
    0,
    0,
    0,
    0,
  ]);
  data.set(2, data.add([1, 1, 3]));
  final device = data.add([3, 5, 0x8000]);
  for (var i = 0; i < 4; i++) {
    data.set((format == 1 ? 14 : 16) + i * 2, device);
  }
  return data.bytes;
}

List<int> _markPositioning(int type) {
  final data = _Build([1, 0, 0, 2, 0, 0]);
  data.set(2, data.add([1, 1, 3]));
  data.set(4, data.add([1, 1, 4]));
  data.set(8, data.add([1, 1, 6, 1, 10, 20]));
  data.set(
    10,
    data.add(type == 5 ? [1, 4, 1, 0, 6, 1, 30, 40] : [1, 0, 6, 1, 30, 40]),
  );
  return data.bytes;
}

List<int> _context(int format, bool chained) {
  if (!chained) {
    if (format == 3) {
      final data = _Build([3, 2, 1, 0, 0, 1, 2]);
      data.set(6, data.add([1, 1, 3]));
      data.set(8, data.add([1, 1, 4]));
      return data.bytes;
    }
    final data = _Build(format == 1 ? [1, 0, 1, 0] : [2, 0, 0, 1, 0]);
    data.set(2, data.add([1, 1, 3]));
    if (format == 2) data.set(4, data.add([1, 3, 1, 1]));
    data.set(format == 1 ? 6 : 8, data.add([1, 4, 2, 1, 4, 1, 2]));
    return data.bytes;
  }
  if (format == 3) {
    final data = _Build([3, 1, 0, 2, 0, 0, 1, 0, 1, 1, 2]);
    data.set(4, data.add([1, 1, 2]));
    data.set(8, data.add([1, 1, 3]));
    data.set(10, data.add([1, 1, 4]));
    data.set(14, data.add([1, 1, 5]));
    return data.bytes;
  }
  final data = _Build(format == 1 ? [1, 0, 1, 0] : [2, 0, 0, 0, 0, 1, 0]);
  data.set(2, data.add([1, 1, 3]));
  if (format == 2) {
    for (final offset in [4, 6, 8]) {
      data.set(offset, data.add([1, 3, 1, 1]));
    }
  }
  data.set(format == 1 ? 6 : 12, data.add([1, 4, 1, 2, 2, 4, 1, 5, 1, 1, 2]));
  return data.bytes;
}

List<int> _variationStore() =>
    _Build([1, 0, 12, 1, 0, 22, 1, 1, 0, 16384, 16384, 1, 1, 1, 0, 30]).bytes;

Iterable<File> _corpusFiles() sync* {
  yield* Directory('test/fonts').listSync().whereType<File>().where(
    (f) => f.path.endsWith('.ttf') || f.path.endsWith('.otf'),
  );
  final reference = Directory(_reference);
  if (reference.existsSync()) {
    yield* reference
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.contains('/fonts/'));
  }
  for (final path in [
    _decoType,
    '/System/Library/Fonts/ZitherIndia.otf',
    '/System/Library/Fonts/ZitherIndiaNarrow.otf',
    '/System/Library/Fonts/SFNS.ttf',
    '/System/Library/Fonts/SFArabic.ttf',
    '/System/Library/Fonts/NotoNastaliq.ttc',
    '/System/Library/Fonts/NotoSerifMyanmar.ttc',
    '/System/Library/Fonts/MuktaMahee.ttc',
    '/System/Library/Fonts/Kohinoor.ttc',
    '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
    '/System/Library/Fonts/Supplemental/Tahoma.ttf',
    '/System/Library/Fonts/Supplemental/NotoSansMongolian-Regular.ttf',
    '/System/Library/Fonts/Supplemental/NotoSansNewa-Regular.ttf',
    '/System/Library/Fonts/Supplemental/STIXTwoText.ttf',
  ]) {
    final file = File(path);
    if (file.existsSync()) yield file;
  }
}

Iterable<(String, Uint8List)> _rawTables(Uint8List bytes) sync* {
  final data = FontBytes(ByteData.sublistView(bytes));
  var offset = 0;
  if (data.u32(0) == tagOf('ttcf')) offset = data.u32(12);
  final magic = data.u32(offset);
  if (magic != 0x00010000 && magic != tagOf('OTTO') && magic != tagOf('true')) {
    return;
  }
  final count = data.u16(offset + 4);
  data.check(offset + 12, count * 16);
  for (var i = 0; i < count; i++) {
    final at = offset + 12 + i * 16;
    final tag = tagName(data.u32(at));
    if (!['GDEF', 'GSUB', 'GPOS', 'kern'].contains(tag)) continue;
    final table = data.sub(data.u32(at + 8), data.u32(at + 12));
    yield (
      tag,
      Uint8List.fromList(
        table.data.buffer.asUint8List(table.data.offsetInBytes, table.length),
      ),
    );
  }
}

void _walkTable(String tag, FontBytes bytes) {
  switch (tag) {
    case 'GSUB':
      final table = layoutGuard(() => GsubTable.parse(bytes));
      if (table == null) return;
      for (var i = 0; i < table.lookupCount; i++) {
        for (final subtable
            in table.lookup(i)?.subtables ?? <LayoutSubtable?>[]) {
          _walkSubtable(subtable);
        }
      }
    case 'GPOS':
      final table = layoutGuard(() => GposTable.parse(bytes));
      if (table == null) return;
      for (var i = 0; i < table.lookupCount; i++) {
        for (final subtable
            in table.lookup(i)?.subtables ?? <LayoutSubtable?>[]) {
          _walkSubtable(subtable);
        }
      }
    case 'GDEF':
      final table = layoutGuard(() => GdefTable.parse(bytes));
      table?.glyphClassDef?.forEachRange((first, last, value) {});
      table?.markAttachClassDef?.forEachRange((first, last, value) {});
      for (final coverage in table?.markGlyphSets ?? <Coverage?>[]) {
        coverage?.forEachRange((first, last, index) {});
      }
    case 'kern':
      for (final subtable
          in KernTable.parse(bytes)?.subtables ?? <KernSubtable?>[]) {
        switch (subtable?.data) {
          case KernPairs p:
            if (p.pairs.isNotEmpty) {
              p.adjustment(p.pairs.first.left, p.pairs.first.right);
            }
          case KernClasses p:
            p.adjustment(3, 4);
          case KernIndexes p:
            p.adjustment(3, 4);
          default:
            break;
        }
      }
  }
}

void _walkSubtable(LayoutSubtable? subtable) {
  if (subtable is PairPositioning2) {
    for (var i = 0; i < subtable.recordCount; i++) {
      subtable.record(i ~/ subtable.class2Count, i % subtable.class2Count);
    }
  }
}
