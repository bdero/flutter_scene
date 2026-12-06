// Covers the shader feature registry, the key and how a variant set picks a
// variant for a draw.

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/shader_variants/shader_feature.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';

enum _Feature implements ShaderFeature {
  cube(ShaderFeatureKind.layout, define: 'CUBE'),
  text(ShaderFeatureKind.layout, define: 'TEXT'),
  lightmap(ShaderFeatureKind.layout, define: 'LIGHTMAP'),
  shadows(ShaderFeatureKind.optional, define: 'SKIP_SHADOWS', off: true),
  fog(ShaderFeatureKind.optional, define: 'FOG'),
  softShadows(ShaderFeatureKind.optional);

  const _Feature(this.kind, {this.define, bool off = false})
    : defineWhenOff = off;

  @override
  final ShaderFeatureKind kind;
  @override
  final String? define;
  @override
  final bool defineWhenOff;

  @override
  String get name => EnumName(this).name;
  @override
  ShaderFeatureGroup get group => ShaderFeatureGroup.scene;
  @override
  ShaderFeatureStage get stage => ShaderFeatureStage.fragment;
  @override
  int get samplers => this == shadows ? 1 : 0;
  @override
  List<ShaderFeature> get implies => switch (this) {
    softShadows => const [shadows],
    _ => const [],
  };
  @override
  List<ShaderFeature> get excludes => switch (this) {
    text => const [lightmap],
    _ => const [],
  };
}

final class _Loose implements ShaderFeature {
  _Loose(this.index, this.name, {this.implies = const []});

  @override
  final int index;
  @override
  final String name;
  @override
  final List<ShaderFeature> implies;
  @override
  List<ShaderFeature> get excludes => const [];
  @override
  ShaderFeatureGroup get group => ShaderFeatureGroup.scene;
  @override
  ShaderFeatureStage get stage => ShaderFeatureStage.fragment;
  @override
  ShaderFeatureKind get kind => ShaderFeatureKind.optional;
  @override
  String? get define => null;
  @override
  bool get defineWhenOff => false;
  @override
  int get samplers => 0;
}

ShaderKey _key(List<_Feature> features) => ShaderKey.of(features);

void main() {
  final registry = ShaderFeatureRegistry(_Feature.values);

  group('ShaderKey', () {
    test('holds features past the first lane', () {
      final high = _Loose(40, 'high');
      final low = _Loose(31, 'low');
      final key = ShaderKey.of([high, low]);
      expect(key.has(high), isTrue);
      expect(key.has(low), isTrue);
      expect(key.has(_Loose(32, 'other')), isFalse);
      expect(key.lane0, 0x80000000);
      expect(key.lane1, 0x100);
      expect(key.count, 2);
      expect(key.withoutFeature(low).lane0, 0);
      expect(key.withoutFeature(high).lane1, 0);
    });

    test('compares by value', () {
      expect(
        _key([_Feature.cube, _Feature.fog]),
        _key([_Feature.fog, _Feature.cube]),
      );
      expect(
        _key([_Feature.cube]).hashCode,
        ShaderKey.empty.withFeature(_Feature.cube).hashCode,
      );
      expect(_key([_Feature.cube]) == _key([_Feature.fog]), isFalse);
    });

    test('covers, unions and subtracts', () {
      final both = _key([_Feature.shadows, _Feature.fog]);
      final fog = _key([_Feature.fog]);
      expect(both.covers(fog), isTrue);
      expect(fog.covers(both), isFalse);
      expect(both.covers(ShaderKey.empty), isTrue);
      expect(fog | _key([_Feature.shadows]), both);
      expect(both & fog, fog);
      expect(both.without(fog), _key([_Feature.shadows]));
      expect(ShaderKey.empty.isEmpty, isTrue);
    });
  });

  group('ShaderFeatureRegistry', () {
    test('rejects a feature whose index is not its position', () {
      expect(
        () => ShaderFeatureRegistry([_Loose(1, 'a')]),
        throwsArgumentError,
      );
    });

    test('rejects a repeated name', () {
      expect(
        () => ShaderFeatureRegistry([_Loose(0, 'a'), _Loose(1, 'a')]),
        throwsArgumentError,
      );
    });

    test('rejects a relation to a feature outside it', () {
      expect(
        () => ShaderFeatureRegistry([
          _Loose(0, 'a', implies: [_Loose(1, 'elsewhere')]),
          _Loose(1, 'b'),
        ]),
        throwsArgumentError,
      );
    });

    test('rejects more features than a key holds', () {
      expect(
        () => ShaderFeatureRegistry([
          for (var i = 0; i <= ShaderKey.capacity; i++) _Loose(i, 'f$i'),
        ]),
        throwsArgumentError,
      );
    });

    test('knows the layout features', () {
      expect(
        registry.layoutMask,
        _key([_Feature.cube, _Feature.text, _Feature.lightmap]),
      );
    });

    test('describes a key', () {
      expect(registry.describe(ShaderKey.empty), 'none');
      expect(
        registry.describe(_key([_Feature.fog, _Feature.cube])),
        'cube+fog',
      );
    });

    test('says why a key is invalid', () {
      expect(registry.invalidReason(_key([_Feature.softShadows])), isNotNull);
      expect(
        registry.invalidReason(_key([_Feature.softShadows, _Feature.shadows])),
        isNull,
      );
      expect(
        registry.invalidReason(_key([_Feature.text, _Feature.lightmap])),
        isNotNull,
      );
    });

    test('counts samplers', () {
      expect(registry.samplersOf(_key([_Feature.shadows, _Feature.fog])), 1);
    });

    test('gives the defines of a key in either polarity', () {
      final relevant = _key([_Feature.cube, _Feature.shadows, _Feature.fog]);
      expect(registry.definesFor(ShaderKey.empty, relevant: relevant), [
        'SKIP_SHADOWS',
      ]);
      expect(
        registry.definesFor(
          _key([_Feature.cube, _Feature.shadows, _Feature.fog]),
          relevant: relevant,
        ),
        ['CUBE', 'FOG'],
      );
      // A feature outside the relevant set adds nothing.
      expect(registry.definesFor(_key([_Feature.text]), relevant: relevant), [
        'SKIP_SHADOWS',
      ]);
    });
  });

  group('ShaderVariantSet', () {
    ShaderVariantSet set(Map<String, List<_Feature>> variants) =>
        ShaderVariantSet(registry, [
          for (final MapEntry(:key, :value) in variants.entries)
            ShaderVariant(key, _key(value)),
        ]);

    String pick(ShaderVariantSet set, List<_Feature> need) =>
        set.resolve(_key(need)).name;

    test('rejects an empty set, twins and invalid variants', () {
      expect(() => ShaderVariantSet(registry, []), throwsArgumentError);
      expect(
        () => set({
          'a': [_Feature.fog],
          'b': [_Feature.fog],
        }),
        throwsArgumentError,
      );
      expect(
        () => set({
          'a': [_Feature.softShadows],
        }),
        throwsArgumentError,
      );
    });

    test('rejects a variant that already belongs to a set', () {
      final variant = ShaderVariant('a', ShaderKey.empty);
      ShaderVariantSet(registry, [variant]);
      expect(() => ShaderVariantSet(registry, [variant]), throwsArgumentError);
    });

    test('numbers its variants', () {
      final variants = set({
        'a': [],
        'b': [_Feature.fog],
      });
      expect([for (final v in variants.variants) v.index], [0, 1]);
      expect(variants.exactly(_key([_Feature.fog]))!.name, 'b');
      expect(variants.exactly(_key([_Feature.cube])), isNull);
    });

    test('ignores features no variant carries', () {
      final variants = set({
        'plain': [],
        'fog': [_Feature.fog],
      });
      expect(variants.relevant, _key([_Feature.fog]));
      expect(pick(variants, [_Feature.cube, _Feature.shadows]), 'plain');
      expect(pick(variants, [_Feature.cube, _Feature.fog]), 'fog');
    });

    test('matches the layout before anything else', () {
      final variants = set({
        'flat': [_Feature.shadows, _Feature.fog],
        'cube': [_Feature.cube],
      });
      // The cube variant lacks both optional features and still wins.
      expect(
        pick(variants, [_Feature.cube, _Feature.shadows, _Feature.fog]),
        'cube',
      );
      expect(pick(variants, []), 'flat');
    });

    test('takes the cheapest variant that covers the draw', () {
      final variants = set({
        'full': [_Feature.shadows, _Feature.fog],
        'shadows': [_Feature.shadows],
        'fog': [_Feature.fog],
        'lean': [],
      });
      expect(pick(variants, []), 'lean');
      expect(pick(variants, [_Feature.shadows]), 'shadows');
      expect(pick(variants, [_Feature.fog]), 'fog');
      expect(pick(variants, [_Feature.shadows, _Feature.fog]), 'full');
    });

    test('a broader variant serves a draw with no exact one', () {
      final variants = set({
        'full': [_Feature.shadows, _Feature.fog],
        'lean': [],
      });
      expect(pick(variants, [_Feature.fog]), 'full');
    });

    test('with nothing covering, takes the variant missing the least', () {
      final variants = set({
        'fog': [_Feature.fog],
        'soft': [_Feature.shadows, _Feature.softShadows],
      });
      expect(
        pick(variants, [_Feature.shadows, _Feature.softShadows, _Feature.fog]),
        'soft',
      );
    });

    test('with no layout match, takes the nearest layout', () {
      final variants = set({
        'plain': [],
        'text': [_Feature.text],
        'text cube': [_Feature.text, _Feature.cube],
      });
      // No plain cube variant exists, and plain is declared before the text
      // one that is as near.
      expect(pick(variants, [_Feature.cube]), 'plain');
      expect(pick(variants, [_Feature.text, _Feature.cube]), 'text cube');
    });

    test('earlier variants win ties', () {
      final variants = set({
        'fog': [_Feature.fog],
        'shadows': [_Feature.shadows],
      });
      expect(pick(variants, []), 'fog');
    });

    test('resolves keys past the first lane', () {
      final features = [for (var i = 0; i < 40; i++) _Loose(i, 'f$i')];
      final wide = ShaderFeatureRegistry(features);
      final variants = ShaderVariantSet(wide, [
        ShaderVariant('low', ShaderKey.of([features[3]])),
        ShaderVariant('high', ShaderKey.of([features[3], features[39]])),
      ]);
      expect(variants.resolve(ShaderKey.of([features[39]])).name, 'high');
      expect(variants.resolve(ShaderKey.of([features[3]])).name, 'low');
      // Asked twice, to read the cached answer.
      expect(variants.resolve(ShaderKey.of([features[39]])).name, 'high');
    });

    test('where keeps a subset, or itself when nothing goes', () {
      final variants = set({
        'full': [_Feature.shadows],
        'lean': [],
      });
      expect(variants.where((_) => true), same(variants));
      expect(variants.where((_) => false), isNull);
      final lean = variants.where((v) => v.name == 'lean')!;
      expect(lean.variants.single.name, 'lean');
      expect(lean.resolve(_key([_Feature.shadows])).name, 'lean');
    });
  });
}
