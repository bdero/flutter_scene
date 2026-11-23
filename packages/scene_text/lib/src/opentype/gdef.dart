import '../font/font_data.dart';
import '../font/font_face.dart';
import '../font/variations.dart';
import 'layout_common.dart';
import 'variation_store.dart';

final _tables = Expando<_CachedGdef>();

/// The face's glyph definitions, or null when absent or malformed.
GdefTable? gdefTableOf(FontFace face) {
  final bytes = face.tableBytes('GDEF');
  if (bytes == null) return null;
  return (_tables[bytes] ??= _CachedGdef(
    layoutGuard(() => GdefTable.parse(FontBytes(bytes))),
  )).table;
}

final class _CachedGdef {
  _CachedGdef(this.table);
  final GdefTable? table;
}

/// Glyph classes, mark sets and positioning variation data.
final class GdefTable {
  GdefTable._(
    this.minorVersion,
    this.glyphClassDef,
    this.markAttachClassDef,
    this.markGlyphSets,
    this.itemVariationStore,
  );

  /// Reads an OpenType 1.9.1 GDEF table of version 1.0 through 1.3.
  factory GdefTable.parse(FontBytes data) {
    final major = data.u16(0), minor = data.u16(2);
    if (major != 1 || minor > 3) {
      throw const FontFormatException('unsupported GDEF version');
    }
    data.check(0, minor >= 3 ? 18 : (minor >= 2 ? 14 : 12));
    final classes = layoutOffset(data, data.u16(4), ClassDef.parse);
    final markClasses = layoutOffset(data, data.u16(10), ClassDef.parse);
    final sets = minor < 2 ? null : layoutOffset(data, data.u16(12), _markSets);
    final store = minor < 3
        ? null
        : layoutOffset(data, data.u32(14), layoutVariationStore);
    // TODO(text-gdef-carets): Parse attachment points and ligature carets when needed.
    return GdefTable._(minor, classes, markClasses, sets, store);
  }

  /// The minor version under major version 1.
  final int minorVersion;

  /// Base, ligature, mark and component glyph classifications.
  final ClassDef? glyphClassDef;

  /// The attachment class of each mark glyph.
  final ClassDef? markAttachClassDef;

  /// Mark filtering sets in stored order, preserving invalid offsets as null.
  final List<Coverage?>? markGlyphSets;

  /// Deltas referenced by variation devices in positioning records.
  final ItemVariationStore? itemVariationStore;
}

List<Coverage?> _markSets(FontBytes data) {
  if (data.u16(0) != 1) {
    throw const FontFormatException('unsupported mark glyph sets format');
  }
  final count = layoutCount(data, 4, data.u16(2), 4);
  return List.unmodifiable(
    layoutOffsets(data, [
      for (var i = 0; i < count; i++) data.u32(4 + i * 4),
    ], Coverage.parse),
  );
}
