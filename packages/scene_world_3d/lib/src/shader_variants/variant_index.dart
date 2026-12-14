/// The index of the shader variants a link hook built for one app, written
/// beside their bundle and read back when the app starts.
library;

import 'dart:convert';

/// The key of the material bundle [id] owned by [package] (null for the
/// engine's own) in [ShaderVariantIndex.materialStamps], or null without an
/// id.
String? materialBundleKey(String? id, String? package) =>
    id == null ? null : (package == null ? id : '$package/$id');

/// One built variant.
final class ShaderVariantIndexEntry {
  ShaderVariantIndexEntry({
    required this.entry,
    required this.family,
    required this.features,
    this.beside,
    this.besidePackage,
  });

  /// The variant's entry name in the bundle.
  final String entry;

  /// The shader family the variant belongs to, the entry name prefix its
  /// generic variants share.
  final String family;

  /// The names of the shader features the variant carries.
  final List<String> features;

  /// The id of the material bundle holding the generic variants this one
  /// stands in for, or null for a variant of the engine's base shaders.
  final String? beside;

  /// The package that owns the [beside] bundle, or null for the engine's.
  final String? besidePackage;

  /// What [ShaderVariantIndex.materialStamps] holds the [beside] bundle's
  /// stamp under, or null without one.
  String? get besideKey => materialBundleKey(beside, besidePackage);

  Map<String, Object?> toJson() => {
    'entry': entry,
    'family': family,
    'features': features,
    'beside': ?beside,
    'beside_package': ?besidePackage,
  };
}

final class ShaderVariantIndex {
  ShaderVariantIndex({
    required this.genericStamp,
    required this.variants,
    this.materialStamps = const {},
    this.attention = const [],
    this.leftOut = const {},
  });

  static const int schema = 1;

  /// The build stamp of the generic engine bundle the variants were built
  /// beside. Variants built from other sources than the generic ones an app
  /// loads would draw differently, so an index whose stamp does not match is
  /// ignored.
  final String genericStamp;

  /// The build stamp of each material bundle a variant was built beside, by
  /// its [ShaderVariantIndexEntry.besideKey]. A variant whose bundle has
  /// another stamp in the running app is ignored.
  final Map<String, String> materialStamps;

  final List<ShaderVariantIndexEntry> variants;

  /// What the build could not cover, each a line for the developer: a
  /// source it could not read and a variant it left out. Draws these touch
  /// use a generic shader. A profile build prints them when it loads.
  final List<String> attention;

  /// The planned variants the build left out, by entry, each with why. Kept
  /// here because the runs of one build (one for each architecture) share
  /// this file and nothing else, and only the first of them compiles.
  final Map<String, List<String>> leftOut;

  String encode() => const JsonEncoder.withIndent('  ').convert({
    'schema': schema,
    'generic': genericStamp,
    if (materialStamps.isNotEmpty) 'materials': materialStamps,
    'variants': [for (final variant in variants) variant.toJson()],
    if (attention.isNotEmpty) 'attention': attention,
    if (leftOut.isNotEmpty)
      'left_out': [
        for (final MapEntry(:key, :value) in leftOut.entries)
          {'entry': key, 'problems': value},
      ],
  });

  /// The index in [source], or null when it is not one this build reads.
  static ShaderVariantIndex? decode(String source) {
    final Object? json;
    try {
      json = jsonDecode(source);
    } on FormatException {
      return null;
    }
    if (json is! Map || json['schema'] != schema) return null;
    final generic = json['generic'];
    final variants = json['variants'];
    if (generic is! String || variants is! List) return null;
    final entries = <ShaderVariantIndexEntry>[];
    for (final variant in variants) {
      if (variant case {
        'entry': final String entry,
        'family': final String family,
        'features': final List features,
      }) {
        entries.add(
          ShaderVariantIndexEntry(
            entry: entry,
            family: family,
            features: [...features.whereType<String>()],
            beside: variant['beside'] is String
                ? variant['beside'] as String
                : null,
            besidePackage: variant['beside_package'] is String
                ? variant['beside_package'] as String
                : null,
          ),
        );
      }
    }
    final materials = json['materials'];
    final attention = json['attention'];
    final leftOut = json['left_out'];
    return ShaderVariantIndex(
      genericStamp: generic,
      variants: entries,
      attention: [if (attention is List) ...attention.whereType<String>()],
      leftOut: {
        if (leftOut is List)
          for (final entry in leftOut)
            if (entry case {
              'entry': final String name,
              'problems': final List problems,
            })
              name: [...problems.whereType<String>()],
      },
      materialStamps: {
        if (materials is Map)
          for (final MapEntry(:key, :value) in materials.entries)
            if (key is String && value is String) key: value,
      },
    );
  }
}
