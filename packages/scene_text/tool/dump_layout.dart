// Canonical layout records for comparison with layout_oracle.py.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_text/src/font/cff.dart';
import 'package:scene_text/src/font/cmap.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:scene_text/src/font/glyph_names.dart';
import 'package:scene_text/src/font/web_fonts.dart';
import 'package:scene_text/src/opentype/gdef.dart';
import 'package:scene_text/src/opentype/gpos.dart';
import 'package:scene_text/src/opentype/gsub.dart';
import 'package:scene_text/src/opentype/kern_table.dart';
import 'package:scene_text/src/opentype/layout_common.dart';

void main(List<String> args) {
  args = args.toList();
  final timing = args.remove('--timing');
  final tables = _tables(
    File(args[0]).readAsBytesSync(),
    args.length > 1 ? int.parse(args[1]) : 0,
  );
  if (timing) {
    _timing(tables);
    return;
  }
  final gdefBytes = tables['GDEF'];
  final gdef = gdefBytes == null
      ? null
      : layoutGuard(() => GdefTable.parse(gdefBytes));
  _emit(
    'GDEF',
    gdef == null
        ? null
        : {
            'version': 65536 + gdef.minorVersion,
            'glyphClasses': _classes(gdef.glyphClassDef),
            'markAttachClasses': _classes(gdef.markAttachClassDef),
            'markSets': gdef.markGlyphSets?.map(_coverage).toList(),
            'store': gdef.itemVariationStore == null
                ? null
                : layoutGuard(() => _store(gdefBytes!.from(gdefBytes.u32(14)))),
          },
  );
  final gsub = tables['GSUB'] == null
      ? null
      : layoutGuard(() => GsubTable.parse(tables['GSUB']!));
  _emit(
    'GSUB',
    gsub == null
        ? null
        : _header(
            gsub.minorVersion,
            gsub.scriptList,
            gsub.featureList,
            gsub.featureVariations,
            gsub.lookupCount,
          ),
  );
  if (gsub != null) {
    for (var i = 0; i < gsub.lookupCount; i++) {
      final lookup = gsub.lookup(i);
      _lookup(
        'GSUB.lookup[$i]',
        lookup?.type,
        lookup?.flag,
        lookup?.markFilteringSet,
        lookup?.subtables,
      );
    }
  }
  final gpos = tables['GPOS'] == null
      ? null
      : layoutGuard(() => GposTable.parse(tables['GPOS']!));
  _emit(
    'GPOS',
    gpos == null
        ? null
        : _header(
            gpos.minorVersion,
            gpos.scriptList,
            gpos.featureList,
            gpos.featureVariations,
            gpos.lookupCount,
          ),
  );
  if (gpos != null) {
    for (var i = 0; i < gpos.lookupCount; i++) {
      final lookup = gpos.lookup(i);
      _lookup(
        'GPOS.lookup[$i]',
        lookup?.type,
        lookup?.flag,
        lookup?.markFilteringSet,
        lookup?.subtables,
      );
    }
  }
  final kern = tables['kern'] == null ? null : KernTable.parse(tables['kern']!);
  _emit(
    'kern',
    kern == null
        ? null
        : {'version': kern.version, 'count': kern.subtables.length},
  );
  if (kern != null) {
    for (var i = 0; i < kern.subtables.length; i++) {
      final sub = kern.subtables[i];
      _emit(
        'kern.subtable[$i]',
        sub == null
            ? null
            : {
                'format': sub.format,
                'coverage': sub.coverage,
                'apple': sub.apple,
                'tupleIndex': sub.tupleIndex,
                'horizontal': sub.horizontal,
                'minimum': sub.minimum,
                'crossStream': sub.crossStream,
                'override': sub.override,
                'variation': sub.variation,
                if (sub.data case KernPairs pairs)
                  'pairs': [
                    for (final p in pairs.pairs) [p.left, p.right, p.value],
                  ],
              },
      );
    }
  }
  final glyphCount = tables['maxp']?.u16(4) ?? 0;
  final post = tables['post'] == null
      ? null
      : PostGlyphNames.parse(tables['post']!);
  final cff = tables['CFF '] == null
      ? null
      : layoutGuard(
          () => CffTable(tables['CFF ']!, cff2: false, numGlyphs: glyphCount),
        );
  for (var g = 0; g < glyphCount; g++) {
    _emit('name[$g]', {'post': post?.glyphName(g), 'cff': cff?.glyphName(g)});
  }
  final uvs = tables['cmap'] == null
      ? null
      : VariationCharacterMap.parse(tables['cmap']!);
  if (uvs != null) {
    for (final record in uvs.records) {
      final mappings = <int, int?>{};
      for (final range in record.defaultRanges) {
        for (var c = range.first; c <= range.last; c++) {
          mappings[c] = null;
        }
      }
      mappings.addAll(record.nonDefaultMappings);
      final codes = mappings.keys.toList()..sort();
      _emit('uvs[${record.selector}]', [
        for (final code in codes) [code, mappings[code]],
      ]);
    }
  }
}

Map<String, FontBytes> _tables(Uint8List data, int index) {
  final bytes = FontBytes(ByteData.sublistView(decodeWebFont(data)));
  final base = bytes.u32(0) == tagOf('ttcf') ? bytes.u32(12 + index * 4) : 0;
  final count = layoutCount(bytes, base + 12, bytes.u16(base + 4), 16);
  return {
    for (var i = 0; i < count; i++)
      tagName(bytes.u32(base + 12 + i * 16)): bytes.sub(
        bytes.u32(base + 20 + i * 16),
        bytes.u32(base + 24 + i * 16),
      ),
  };
}

Object? _canonical(Object? value) {
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is Iterable) return value.map(_canonical).toList();
  if (value is double && value == value.roundToDouble()) return value.toInt();
  return value;
}

void _emit(String label, Object? value) =>
    stdout.writeln('$label ${jsonEncode(_canonical(value))}');

List<int>? _coverage(Coverage? coverage) {
  if (coverage == null) return null;
  final indexed = <(int, int)>[];
  coverage.forEachRange((first, last, index) {
    for (var glyph = first; glyph <= last; glyph++) {
      indexed.add((index + glyph - first, glyph));
    }
  });
  indexed.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final item in indexed) item.$2];
}

List<List<int>>? _classes(ClassDef? classes) {
  if (classes == null) return null;
  final out = <List<int>>[];
  classes.forEachRange((first, last, value) {
    if (value != 0) {
      for (var glyph = first; glyph <= last; glyph++) {
        out.add([glyph, value]);
      }
    }
  });
  out.sort((a, b) => a[0].compareTo(b[0]));
  return out;
}

Object? _device(DeviceTable? device) => switch (device) {
  HintingDevice d => {
    'format': d.deltaFormat,
    'start': d.startSize,
    'end': d.endSize,
    'deltas': d.values,
  },
  VariationDevice d => {
    'format': d.deltaFormat,
    'outer': d.outerIndex,
    'inner': d.innerIndex,
  },
  null => null,
};

Object? _anchor(Anchor? anchor) => anchor == null
    ? null
    : {
        'format': anchor.format,
        'x': anchor.x,
        'y': anchor.y,
        if (anchor.format == 2) 'point': anchor.pointIndex,
        if (anchor.format == 3) ...{
          'xDevice': _device(anchor.xDevice),
          'yDevice': _device(anchor.yDevice),
        },
      };

Object _value(ValueRecord value) => {
  'format': value.format,
  if (value.format & 1 != 0) 'xPlacement': value.xPlacement,
  if (value.format & 2 != 0) 'yPlacement': value.yPlacement,
  if (value.format & 4 != 0) 'xAdvance': value.xAdvance,
  if (value.format & 8 != 0) 'yAdvance': value.yAdvance,
  if (value.format & 16 != 0)
    'xPlacementDevice': _device(value.xPlacementDevice),
  if (value.format & 32 != 0)
    'yPlacementDevice': _device(value.yPlacementDevice),
  if (value.format & 64 != 0) 'xAdvanceDevice': _device(value.xAdvanceDevice),
  if (value.format & 128 != 0) 'yAdvanceDevice': _device(value.yAdvanceDevice),
};

Object? _lang(LangSys? lang) => lang == null
    ? null
    : {'required': lang.requiredFeatureIndex, 'features': lang.featureIndices};
Object? _feature(LayoutFeature? feature) => feature == null
    ? null
    : {'paramsOffset': feature.paramsOffset, 'lookups': feature.lookupIndices};
Object? _condition(LayoutCondition? c) => switch (c) {
  AxisRangeCondition c => {
    'format': 1,
    'axis': c.axisIndex,
    'min': c.minimum,
    'max': c.maximum,
  },
  ValueCondition c => {
    'format': 2,
    'value': c.defaultValue,
    'variationIndex': c.variationIndex,
  },
  AndCondition c => {
    'format': 3,
    'conditions': c.conditions.map(_condition).toList(),
  },
  OrCondition c => {
    'format': 4,
    'conditions': c.conditions.map(_condition).toList(),
  },
  NegateCondition c => {'format': 5, 'condition': _condition(c.condition)},
  null => null,
};

Object _header(
  int minor,
  ScriptList? scripts,
  FeatureList? features,
  FeatureVariations? variations,
  int count,
) => {
  'version': 65536 + minor,
  'scripts': scripts?.records
      .map(
        (r) => r.value == null
            ? null
            : {
                'tag': r.tag,
                'default': _lang(r.value!.defaultLangSys),
                'languages': r.value!.languages
                    .map((l) => {'tag': l.tag, 'lang': _lang(l.value)})
                    .toList(),
              },
      )
      .toList(),
  'features': features?.records
      .map((r) => {'tag': r.tag, 'feature': _feature(r.value)})
      .toList(),
  'variations': variations?.records
      .map(
        (r) => {
          'conditions': r.conditionSet?.conditions.map(_condition).toList(),
          'substitutions': r.substitutions?.substitutions
              .map(
                (s) => {
                  'index': s.featureIndex,
                  'feature': _feature(s.alternateFeature),
                },
              )
              .toList(),
        },
      )
      .toList(),
  'lookupCount': count,
};

void _lookup(
  String label,
  int? type,
  int? flag,
  int? filtering,
  List<LayoutSubtable?>? subtables,
) {
  _emit(
    label,
    type == null
        ? null
        : {
            'type': type,
            'flag': flag,
            'markFilteringSet': filtering,
            'count': subtables!.length,
          },
  );
  if (subtables != null) {
    for (var i = 0; i < subtables.length; i++) {
      _emit('$label.subtable[$i]', _subtable(subtables[i]));
    }
  }
}

Object _records(List<SequenceLookupRecord> records) => [
  for (final r in records) [r.sequenceIndex, r.lookupListIndex],
];
Object? _marks(List<MarkRecord>? marks) => marks
    ?.map((r) => {'markClass': r.classValue, 'anchor': _anchor(r.anchor)})
    .toList();
Object? _anchors(List<List<Anchor?>>? rows) =>
    rows?.map((r) => r.map(_anchor).toList()).toList();
Object? _pair(ClassPairRecord? p) =>
    p == null ? null : {'value1': _value(p.value1), 'value2': _value(p.value2)};

Object? _subtable(LayoutSubtable? sub) {
  if (sub == null) return null;
  final result = <String, Object?>{'format': sub.format};
  switch (sub) {
    case SingleSubstitution s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        if (s.format == 1)
          'delta': s.deltaGlyphId
        else
          'substitutes': s.substitutes,
      });
    case MultipleSubstitution s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'sequences': s.sequences,
      });
    case AlternateSubstitution s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'alternates': s.alternateSets,
      });
    case LigatureSubstitution s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'ligatures': s.ligatureSets
            .map(
              (set) => set
                  ?.map(
                    (l) => l == null
                        ? null
                        : {'glyph': l.glyph, 'components': l.components},
                  )
                  .toList(),
            )
            .toList(),
      });
    case ReverseChainedSingleSubstitution s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'backtrack': s.backtrackCoverages.map(_coverage).toList(),
        'lookahead': s.lookaheadCoverages.map(_coverage).toList(),
        'substitutes': s.substitutes,
      });
    case ContextSubtable s:
      if (s.format == 3) {
        result.addAll({
          'input': s.coverages.map(_coverage).toList(),
          'records': _records(s.lookupRecords),
        });
      } else {
        result.addAll({
          'coverage': _coverage(s.coverage),
          if (s.format == 2) 'classDef': _classes(s.classDef),
          'sets': s.ruleSets
              .map(
                (set) => set
                    ?.map(
                      (r) => r == null
                          ? null
                          : {
                              'input': r.input,
                              'records': _records(r.lookupRecords),
                            },
                    )
                    .toList(),
              )
              .toList(),
        });
      }
    case ChainedContextSubtable s:
      if (s.format == 3) {
        result.addAll({
          'backtrack': s.backtrackCoverages.map(_coverage).toList(),
          'input': s.inputCoverages.map(_coverage).toList(),
          'lookahead': s.lookaheadCoverages.map(_coverage).toList(),
          'records': _records(s.lookupRecords),
        });
      } else {
        result.addAll({
          'coverage': _coverage(s.coverage),
          if (s.format == 2) ...{
            'backtrackClass': _classes(s.backtrackClassDef),
            'inputClass': _classes(s.inputClassDef),
            'lookaheadClass': _classes(s.lookaheadClassDef),
          },
          'sets': s.ruleSets
              .map(
                (set) => set
                    ?.map(
                      (r) => r == null
                          ? null
                          : {
                              'backtrack': r.backtrack,
                              'input': r.input,
                              'lookahead': r.lookahead,
                              'records': _records(r.lookupRecords),
                            },
                    )
                    .toList(),
              )
              .toList(),
        });
      }
    case SinglePositioning s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'valueFormat': s.valueFormat,
        'values': s.values.map(_value).toList(),
      });
    case PairPositioning1 s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'valueFormat1': s.valueFormat1,
        'valueFormat2': s.valueFormat2,
        'sets': s.pairSets
            .map(
              (set) => set
                  ?.map(
                    (p) => {
                      'second': p.secondGlyph,
                      'value1': _value(p.value1),
                      'value2': _value(p.value2),
                    },
                  )
                  .toList(),
            )
            .toList(),
      });
    case PairPositioning2 s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'valueFormat1': s.valueFormat1,
        'valueFormat2': s.valueFormat2,
        'classDef1': _classes(s.classDef1),
        'classDef2': _classes(s.classDef2),
        'class1Count': s.class1Count,
        'class2Count': s.class2Count,
        'rows': [
          for (var i = 0; i < s.class1Count; i++)
            [for (var j = 0; j < s.class2Count; j++) _pair(s.record(i, j))],
        ],
      });
    case CursivePositioning s:
      result.addAll({
        'coverage': _coverage(s.coverage),
        'entries': s.entries
            .map((r) => [_anchor(r.entryAnchor), _anchor(r.exitAnchor)])
            .toList(),
      });
    case MarkBasePositioning s:
      result.addAll({
        'markCoverage': _coverage(s.markCoverage),
        'baseCoverage': _coverage(s.baseCoverage),
        'classCount': s.classCount,
        'marks': _marks(s.marks),
        'anchors': _anchors(s.baseAnchors),
      });
    case MarkLigaturePositioning s:
      result.addAll({
        'markCoverage': _coverage(s.markCoverage),
        'ligatureCoverage': _coverage(s.ligatureCoverage),
        'classCount': s.classCount,
        'marks': _marks(s.marks),
        'anchors': s.ligatureAnchors?.map(_anchors).toList(),
      });
    case MarkMarkPositioning s:
      result.addAll({
        'mark1Coverage': _coverage(s.mark1Coverage),
        'mark2Coverage': _coverage(s.mark2Coverage),
        'classCount': s.classCount,
        'marks': _marks(s.marks),
        'anchors': _anchors(s.mark2Anchors),
      });
  }
  return result;
}

Object _store(FontBytes data) {
  final regions = data.from(data.u32(2));
  final axisCount = regions.u16(0), regionCount = regions.u16(2);
  regions.check(4, axisCount * regionCount * 6);
  final itemCount = layoutCount(data, 8, data.u16(6), 4);
  return {
    'format': data.u16(0),
    'axisCount': axisCount,
    'regions': [
      for (var r = 0; r < regionCount; r++)
        [
          for (var a = 0; a < axisCount; a++)
            [
              for (var c = 0; c < 3; c++)
                regions.f2dot14(4 + (r * axisCount + a) * 6 + c * 2),
            ],
        ],
    ],
    'items': [
      for (var i = 0; i < itemCount; i++)
        layoutOffset(data, data.u32(8 + i * 4), _item),
    ],
  };
}

Object _item(FontBytes data) {
  final rows = data.u16(0), wordField = data.u16(2), columns = data.u16(4);
  final wordCount = wordField & 0x7fff, longWords = wordField & 0x8000 != 0;
  final indexes = layoutUint16s(data, 6, columns);
  var offset = 6 + columns * 2;
  int delta(int column) {
    final wide = column < wordCount;
    final width = longWords ? (wide ? 4 : 2) : (wide ? 2 : 1);
    final value = width == 4
        ? data.i32(offset)
        : width == 2
        ? data.i16(offset)
        : data.i8(offset);
    offset += width;
    return value;
  }

  data.check(offset, rows * (columns + wordCount) * (longWords ? 2 : 1));
  return {
    'wordCount': wordField,
    'regionIndexes': indexes,
    'deltas': [
      for (var r = 0; r < rows; r++)
        [for (var c = 0; c < columns; c++) delta(c)],
    ],
  };
}

void _timing(Map<String, FontBytes> tables) {
  for (final tag in ['GSUB', 'GPOS']) {
    final data = tables[tag];
    if (data == null) continue;
    final first = Stopwatch()..start();
    final table = tag == 'GSUB' ? GsubTable.parse(data) : GposTable.parse(data);
    first.stop();
    final full = Stopwatch()..start();
    var count = 0, subtables = 0, fields = 0;
    List<LayoutSubtable?>? lookup(int i) => table is GsubTable
        ? table.lookup(i)?.subtables
        : (table as GposTable).lookup(i)?.subtables;
    count = table is GsubTable
        ? table.lookupCount
        : (table as GposTable).lookupCount;
    for (var i = 0; i < count; i++) {
      for (final sub in lookup(i) ?? <LayoutSubtable?>[]) {
        if (sub == null) continue;
        subtables++;
        if (sub is PairPositioning2) {
          for (var k = 0; k < sub.recordCount; k++) {
            final p = sub.record(k ~/ sub.class2Count, k % sub.class2Count);
            fields += (p?.value1.xAdvance ?? 0) + (p?.value2.xAdvance ?? 0);
          }
        }
      }
    }
    full.stop();
    _emit('timing.$tag', {
      'firstAccessUs': first.elapsedMicroseconds,
      'fullWalkUs': full.elapsedMicroseconds,
      'lookups': count,
      'subtables': subtables,
      'checksum': fields,
    });
  }
}
