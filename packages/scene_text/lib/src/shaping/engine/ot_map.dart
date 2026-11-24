import 'dart:math' as math;

import '../../font/font_data.dart';
import '../../opentype/gdef.dart';
import '../../opentype/gpos.dart';
import '../../opentype/gsub.dart';
import '../../opentype/layout_common.dart';
import 'buffer.dart';
import 'font.dart';
import 'harfbuzz.dart';
import 'ot_layout.dart';
import 'ot_tag.dart';
import 'ot_shape.dart';
import 'ot_shape_complex.dart';

/// Enables a feature for every glyph.
const ffGlobal = 1;

/// Allocates a mask even when a feature is absent.
const ffHasFallback = 2;

/// Leaves nonjoiners visible to contextual matching.
const ffManualZwnj = 4;

/// Leaves joiners visible to input matching.
const ffManualZwj = 8;

/// Enables a feature for every glyph.
/// Searches all language systems for the feature.
const ffGlobalSearch = 16;

/// Selects random alternates for the maximum feature value.
const ffRandom = 32;

/// Restricts substitution matching to the starting syllable.
const ffPerSyllable = 64;

/// Leaves both join controls visible to lookup matching.
const ffManualJoiners = ffManualZwnj | ffManualZwj;

/// Enables a feature globally with explicit join control handling.
const ffGlobalManualJoiners = ffGlobal | ffManualJoiners;
const _globalBitShift = 30;
const _globalBitMask = 0x40000000;

/// Feature settings and their allocated glyph-mask bits.
final class FeatureMap {
  /// Creates a compiled feature.
  FeatureMap(
    this.tag,
    this.index,
    this.stage,
    this.shift,
    this.mask,
    this.autoZwnj,
    this.autoZwj,
    this.random,
    this.needsFallback,
    this.perSyllable,
  );

  /// The four-letter feature tag.
  final String tag;

  /// The selected GSUB and GPOS feature indices.
  final List<int> index;

  /// The GSUB and GPOS stage indices.
  final List<int> stage;

  /// The first value bit.
  final int shift;

  /// The value bits.
  final int mask;

  /// Whether join controls are skipped in context.
  final bool autoZwnj;

  /// Whether joiners are skipped in input.
  final bool autoZwj;

  /// Whether alternate selection is randomized.
  final bool random;

  /// Whether no table supplies the feature.
  final bool needsFallback;

  /// Whether substitution matches stay within one syllable.
  final bool perSyllable;

  /// The mask for feature value one.
  int get mask1 => (1 << shift) & mask;
}

final class _FeatureInfo {
  _FeatureInfo(this.tag, this.flags, this.maxValue, this.stage)
    : defaultValue = flags & ffGlobal != 0 ? maxValue : 0;
  final String tag;
  int flags, maxValue, defaultValue;
  final List<int> stage;
}

/// The selected script, language and variable features of one layout table.
final class OtMapTable {
  /// Selects one table's script and language.
  OtMapTable(
    ScriptList? scripts,
    this.featureList,
    FeatureVariations? variations,
    List<String> scriptTags,
    List<String> languageTags,
    ShapingFont font,
    String tableTag,
  ) {
    for (final tag in [...scriptTags, 'DFLT', 'dflt', 'latn']) {
      final script = scripts?[tag];
      if (script == null) continue;
      chosenScript = tag;
      foundScript = scriptTags.contains(tag);
      for (final languageTag in [...languageTags, 'dflt']) {
        for (final record in script.languages) {
          if (record.tag == languageTag && record.value != null) {
            language = record.value;
            break;
          }
        }
        if (language != null) break;
      }
      language ??= script.defaultLangSys;
      break;
    }
    final evaluateCondition = _ConditionEvaluator(font);
    for (final record in variations?.records ?? <FeatureVariationRecord>[]) {
      final conditions = record.conditionSet;
      if (conditions == null ||
          !conditions.conditions.every(evaluateCondition.evaluate)) {
        continue;
      }
      for (final sub
          in record.substitutions?.substitutions ?? <FeatureSubstitution>[]) {
        alternates[sub.featureIndex] = sub.alternateFeature;
      }
      break;
    }
    _resolveLookupVariations(font, tableTag);
  }

  /// Selected script tag, or an empty tag when absent.
  String chosenScript = '';

  /// Whether a requested script was present.
  bool foundScript = false;

  /// Selected language system.
  LangSys? language;

  /// Indexed feature records.
  final FeatureList? featureList;

  /// Selected variable feature replacements.
  final Map<int, LayoutFeature?> alternates = {};

  /// Conditional lookup sets replacing one feature's selected lookups.
  final Map<int, List<int>> lookupAlternates = {};

  // TODO(text-layout-tables): parse the FeatureVariations 1.1 lookup
  // records in FeatureVariations (layout_common.dart) and read them here,
  // instead of walking the raw table.
  void _resolveLookupVariations(ShapingFont font, String tag) {
    final evaluateCondition = _ConditionEvaluator(font);
    final bytes = font.face.tableBytes(tag);
    if (bytes == null) return;
    try {
      final table = FontBytes(bytes);
      if (table.u16(2) < 1) return;
      final offset = table.u32(10);
      if (offset == 0) return;
      final variations = table.from(offset);
      if (variations.u16(0) != 1 || variations.u16(2) < 1) return;
      final first = 8 + variations.u32(4) * 8;
      final count = layoutCount(
        variations,
        first + 4,
        variations.u32(first),
        6,
      );
      for (var i = 0; i < count; i++) {
        final at = first + 4 + i * 6;
        final index = variations.u16(at);
        final lookups = layoutOffset(variations, variations.u32(at + 2), (
          data,
        ) {
          if (data.u16(0) != 1) return <int>[];
          final values = <int>{
            if (data.u16(4) & 1 != 0) ...?feature(index)?.lookupIndices,
          };
          final records = layoutCount(data, 10, data.u32(6), 8);
          for (var j = 0; j < records; j++) {
            final record = 10 + j * 8;
            final conditionOffset = data.u32(record);
            final condition = layoutOffset(
              data,
              conditionOffset,
              LayoutCondition.parse,
            );
            if (conditionOffset != 0 &&
                !evaluateCondition.evaluate(condition)) {
              continue;
            }
            final indices = layoutOffset(
              data,
              data.u32(record + 4),
              (list) => layoutUint16s(list, 2, list.u16(0)),
            );
            if (indices != null) values.addAll(indices);
          }
          return values.toList()..sort();
        });
        if (lookups != null) lookupAlternates[index] = lookups;
      }
    } on FontFormatException {
      // Keep valid feature substitutions if the optional extension is absent.
    }
  }

  /// Resolves lookup alternatives after feature substitutions.
  List<int> featureLookups(int index) =>
      lookupAlternates[index] ?? feature(index)?.lookupIndices ?? const [];

  /// Finds an enabled language feature.
  int findFeature(String tag, {bool global = false}) {
    final records = featureList?.records;
    if (records == null) return -1;
    for (final index
        in global
            ? List<int>.generate(records.length, (i) => i)
            : language?.featureIndices ?? <int>[]) {
      if (index < records.length && records[index].tag == tag) return index;
    }
    return -1;
  }

  /// Required feature index, or -1.
  int get requiredFeatureIndex {
    final index = language?.requiredFeatureIndex ?? 0xffff;
    return index < (featureList?.records.length ?? 0) ? index : -1;
  }

  /// Reads a selected feature by index.
  LayoutFeature? feature(int index) {
    if (index < 0 || index >= (featureList?.records.length ?? 0)) return null;
    return alternates.containsKey(index)
        ? alternates[index]
        : featureList!.records[index].value;
  }
}

final class _ConditionEvaluator {
  _ConditionEvaluator(this.font);
  final ShapingFont font;
  final Map<LayoutCondition, bool> results = {};

  bool evaluate(LayoutCondition? condition) {
    if (condition == null) return false;
    final cached = results[condition];
    if (cached != null) return cached;
    results[condition] = false;
    return results[condition] = _evaluate(condition);
  }

  bool _evaluate(LayoutCondition condition) {
    switch (condition) {
      case AxisRangeCondition():
        final coords = font.varCoords;
        final coord = condition.axisIndex < coords.length
            ? coords[condition.axisIndex]
            : 0;
        return coord >= condition.minimum && coord <= condition.maximum;
      case ValueCondition():
        final store = gdefTableOf(font.face)?.itemVariationStore;
        final delta = store == null
            ? 0.0
            : font.variationDelta(
                store,
                condition.variationIndex >> 16,
                condition.variationIndex & 0xffff,
              );
        return condition.defaultValue + delta > 0;
      case AndCondition():
        return condition.conditions.every(evaluate);
      case OrCondition():
        return condition.conditions.any(evaluate);
      case NegateCondition():
        return !evaluate(condition.condition);
    }
  }
}

/// Compiles feature values and lookup stages for the default shaper.
final class OtMapBuilder {
  /// Selects the face's layout systems.
  OtMapBuilder(this.font, ShapingBuffer buffer) : script = buffer.script {
    final (scriptTags, languageTags) = otTagsFromScriptAndLanguage(
      buffer.script,
      buffer.language,
    );
    final gsub = gsubTableOf(font.face);
    final gpos = gposTableOf(font.face);
    tables = [
      OtMapTable(
        gsub?.scriptList,
        gsub?.featureList,
        gsub?.featureVariations,
        scriptTags,
        languageTags,
        font,
        'GSUB',
      ),
      OtMapTable(
        gpos?.scriptList,
        gpos?.featureList,
        gpos?.featureVariations,
        scriptTags,
        languageTags,
        font,
        'GPOS',
      ),
    ];
  }

  /// The font whose feature variations are selected.
  final ShapingFont font;

  /// The requested Unicode script.
  final String? script;

  /// GSUB and GPOS selections.
  late final List<OtMapTable> tables;
  final List<_FeatureInfo> _featureInfos = [];
  final List<int> _currentStage = [0, 0];
  final Map<int, OtMapPause> _gsubPauses = {};

  /// Ends a substitution stage and optionally runs a script callback.
  void addGSUBPause(OtMapPause? pause) {
    if (pause != null) _gsubPauses[_currentStage[0]] = pause;
    _currentStage[0]++;
  }

  /// Enables a feature with the given selection flags.
  void enableFeature(String tag, [int flags = ffGlobal, int value = 1]) =>
      addFeatureExt(tag, flags, value);

  /// Whether the selected substitution system contains a feature.
  bool hasFeature(String tag) => tables[0].findFeature(tag) >= 0;

  /// Adds a feature setting to the current stage.
  void addFeatureExt(String tag, int flags, int value) {
    _featureInfos.add(_FeatureInfo(tag, flags, value, [..._currentStage]));
  }

  /// Collects the common default-shaper features and caller overrides.
  void collectFeatures(
    ShapingDirection direction,
    List<ShapingFeature> features,
    OtComplexShaper shaper,
  ) {
    addFeatureExt('rvrn', ffGlobal, 1);
    addGSUBPause(null);
    if (direction == ShapingDirection.ltr) {
      addFeatureExt('ltra', ffGlobal, 1);
      addFeatureExt('ltrm', ffGlobal, 1);
    } else if (direction == ShapingDirection.rtl) {
      addFeatureExt('rtla', ffGlobal, 1);
      addFeatureExt('rtlm', 0, 1);
    }
    for (final tag in ['frac', 'numr', 'dnom']) {
      addFeatureExt(tag, 0, 1);
    }
    addFeatureExt('rand', ffGlobal | ffRandom, 255);
    for (final tag in ['Harf', 'HARF']) {
      addFeatureExt(tag, ffGlobal, 1);
    }
    shaper.collectFeatures(this);
    for (final tag in ['Buzz', 'BUZZ']) {
      addFeatureExt(tag, ffGlobal, 1);
    }
    for (final tag in [
      'abvm',
      'blwm',
      'ccmp',
      'locl',
      'mark',
      'mkmk',
      'rlig',
    ]) {
      addFeatureExt(
        tag,
        ffGlobal |
            (tag == 'mark' || tag == 'mkmk' ? ffManualZwnj | ffManualZwj : 0),
        1,
      );
    }
    if (direction.isHorizontal) {
      for (final tag in [
        'calt',
        'clig',
        'curs',
        'dist',
        'kern',
        'liga',
        'rclt',
      ]) {
        addFeatureExt(tag, ffGlobal | (tag == 'kern' ? ffHasFallback : 0), 1);
      }
    } else {
      addFeatureExt('vert', ffGlobal | ffGlobalSearch, 1);
    }
    for (final feature in features) {
      addFeatureExt(
        feature.tag,
        feature.start == 0 && feature.end == 0xffffffff ? ffGlobal : 0,
        feature.value,
      );
    }
    shaper.overrideFeatures(this);
  }

  /// Allocates 32-bit mask lanes and orders lookups within each stage.
  OtMap compile() {
    final map = OtMap(tables)..gsubPauses.addAll(_gsubPauses);
    final merged = <String, _FeatureInfo>{};
    for (final info in _featureInfos) {
      final previous = merged[info.tag];
      if (previous == null) {
        merged[info.tag] = info;
        continue;
      }
      if (info.flags & ffGlobal != 0) {
        previous.flags |= ffGlobal;
        previous.maxValue = info.maxValue;
        previous.defaultValue = info.defaultValue;
      } else {
        previous.flags &= ~ffGlobal;
        previous.maxValue = math.max(previous.maxValue, info.maxValue);
      }
      previous.flags |= info.flags & ffHasFallback;
      for (var t = 0; t < 2; t++) {
        previous.stage[t] = math.min(previous.stage[t], info.stage[t]);
      }
    }
    final infos = merged.values.toList()
      ..sort((a, b) => a.tag.compareTo(b.tag));
    var nextBit = 4;
    final requiredStage = [0, 0];
    for (final info in infos) {
      final global = info.flags & ffGlobal != 0 && info.maxValue == 1;
      final bitsNeeded = global ? 0 : math.min(8, info.maxValue.bitLength);
      if (info.maxValue == 0 || nextBit + bitsNeeded >= _globalBitShift) {
        continue;
      }
      final indices = [-1, -1];
      for (var t = 0; t < 2; t++) {
        final table = tables[t];
        final required = table.requiredFeatureIndex;
        if (required >= 0 &&
            table.featureList!.records[required].tag == info.tag) {
          requiredStage[t] = info.stage[t];
        }
        indices[t] = table.findFeature(info.tag);
      }
      var found = indices.any((i) => i >= 0);
      if (!found && info.flags & ffGlobalSearch != 0) {
        for (var t = 0; t < 2; t++) {
          indices[t] = tables[t].findFeature(info.tag, global: true);
        }
        found = indices.any((i) => i >= 0);
      }
      if (!found && info.flags & ffHasFallback == 0) continue;
      final shift = global ? _globalBitShift : nextBit;
      final mask = global ? _globalBitMask : ((1 << bitsNeeded) - 1) << shift;
      if (!global) {
        nextBit += bitsNeeded;
        map.globalMask |= (info.defaultValue & (mask >> shift)) << shift;
      }
      map.features[info.tag] = FeatureMap(
        info.tag,
        indices,
        info.stage,
        shift,
        mask,
        info.flags & ffManualZwnj == 0,
        info.flags & ffManualZwj == 0,
        info.flags & ffRandom != 0,
        !found,
        info.flags & ffPerSyllable != 0,
      );
    }
    for (var t = 0; t < 2; t++) {
      final table = tables[t];
      for (var stage = 0; stage <= _currentStage[t]; stage++) {
        final lookups = <int, OtMapLookup>{};
        void add(
          int featureIndex,
          int mask,
          int shift,
          bool autoZwnj,
          bool autoZwj,
          bool random,
          bool perSyllable,
        ) {
          for (final index in table.featureLookups(featureIndex)) {
            final old = lookups[index];
            lookups[index] = OtMapLookup(
              index,
              (old?.mask ?? 0) | mask,
              shift: old == null ? shift : math.min(old.shift, shift),
              autoZwnj: (old?.autoZwnj ?? true) && autoZwnj,
              autoZwj: (old?.autoZwj ?? true) && autoZwj,
              random: (old?.random ?? false) || random,
              perSyllable: old?.perSyllable ?? perSyllable,
            );
          }
        }

        if (requiredStage[t] == stage) {
          add(
            table.requiredFeatureIndex,
            _globalBitMask,
            _globalBitShift,
            true,
            true,
            false,
            false,
          );
        }
        for (final feature in map.features.values) {
          if (feature.stage[t] == stage) {
            add(
              feature.index[t],
              feature.mask,
              feature.shift,
              feature.autoZwnj,
              feature.autoZwj,
              feature.random,
              feature.perSyllable,
            );
          }
        }
        map.lookups[t].add(
          lookups.values.toList()..sort((a, b) => a.index.compareTo(b.index)),
        );
      }
    }
    return map;
  }
}

/// A callback at a substitution stage boundary.
typedef OtMapPause =
    bool Function(OtShapePlan plan, ShapingFont font, ShapingBuffer buffer);

/// Compiled default feature values and ordered lookup stages.
final class OtMap {
  /// Creates an empty map for selected tables.
  OtMap(this.tables);

  /// Selected layout systems.
  final List<OtMapTable> tables;

  /// Features indexed by tag.
  final Map<String, FeatureMap> features = {};

  /// Lookup stages by table.
  final List<List<List<OtMapLookup>>> lookups = [[], []];

  /// Script callbacks indexed by substitution stage.
  final Map<int, OtMapPause> gsubPauses = {};

  /// Whether a feature requires synthesized substitutions.
  bool needsFallback(String tag) => features[tag]?.needsFallback ?? false;

  /// Initial mask applied to each glyph.
  int globalMask = _globalBitMask;

  /// Feature value-one mask, or zero.
  int getMask1(String tag) => features[tag]?.mask1 ?? 0;

  /// All feature value bits, or zero.
  int getMask(String tag) => features[tag]?.mask ?? 0;

  /// Whether a table contains the requested enabled feature.
  bool hasFeature(int table, String tag) =>
      (features[tag]?.index[table] ?? -1) >= 0;
}
