/// The index of the shader variants a link hook built for one app, written
/// beside their bundle and read back when the app starts.
library;

import 'dart:convert';

/// One built variant.
final class ShaderVariantIndexEntry {
  ShaderVariantIndexEntry({
    required this.entry,
    required this.family,
    required this.features,
  });

  /// The variant's entry name in the bundle.
  final String entry;

  /// The shader family the variant belongs to, the entry name prefix its
  /// generic variants share.
  final String family;

  /// The names of the shader features the variant carries.
  final List<String> features;

  Map<String, Object?> toJson() => {
    'entry': entry,
    'family': family,
    'features': features,
  };
}

final class ShaderVariantIndex {
  ShaderVariantIndex({required this.genericStamp, required this.variants});

  static const int schema = 1;

  /// The build stamp of the generic engine bundle the variants were built
  /// beside. Variants built from other sources than the generic ones an app
  /// loads would draw differently, so an index whose stamp does not match is
  /// ignored.
  final String genericStamp;

  final List<ShaderVariantIndexEntry> variants;

  String encode() => const JsonEncoder.withIndent('  ').convert({
    'schema': schema,
    'generic': genericStamp,
    'variants': [for (final variant in variants) variant.toJson()],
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
          ),
        );
      }
    }
    return ShaderVariantIndex(genericStamp: generic, variants: entries);
  }
}
