@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/font/cff.dart';
import 'package:scene_text/src/font/cmap.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:scene_text/src/font/glyph_names.dart';
import 'package:scene_text/src/opentype/vertical_metrics.dart';
import 'package:test/test.dart';

final _fixture = File('test/fonts/scene_text_test.ttf').readAsBytesSync();

void main() {
  test('post format 1 has the standard Macintosh names', () {
    final names = PostGlyphNames.parse(_post(0x10000))!;
    expect(names.version, 0x10000);
    expect(names.glyphName(0), '.notdef');
    expect(names.glyphName(1), '.null');
    expect(names.glyphName(36), 'A');
    expect(names.glyphName(257), 'dcroat');
    for (var glyph = 0; glyph < 258; glyph++) {
      expect(names.glyphName(glyph), isNotNull);
    }
    expect(names.glyphName(-1), isNull);
    expect(names.glyphName(258), isNull);
  });

  test('post format 2 preserves duplicate and empty custom names', () {
    final data = _post(0x20000, [
      ..._u16(6),
      for (final index in [0, 36, 258, 258, 259, 260]) ..._u16(index),
      1,
      65,
      0,
      3,
      102,
      111,
      111,
    ]);
    final names = PostGlyphNames.parse(data)!;
    expect(
      [for (var i = 0; i < 6; i++) names.glyphName(i)],
      ['.notdef', 'A', 'A', 'A', '', 'foo'],
    );
    expect(identical(PostGlyphNames.parse(data), names), isTrue);
  });

  test('unsupported and malformed post names are absent', () {
    expect(PostGlyphNames.parse(_post(0x30000)), isNull);
    expect(PostGlyphNames.parse(_post(0x25000)), isNull);
    expect(PostGlyphNames.parse(_bytes([0, 1])), isNull);
    final names = PostGlyphNames.parse(
      _post(0x20000, [
        ..._u16(3),
        ..._u16(36),
        ..._u16(258),
        ..._u16(259),
        1,
        120,
        4,
        121,
      ]),
    )!;
    expect(names.glyphName(0), 'A');
    expect(names.glyphName(1), 'x');
    expect(names.glyphName(2), isNull);
    final short = PostGlyphNames.parse(
      _post(0x20000, [..._u16(65535), ..._u16(36)]),
    )!;
    expect(short.glyphName(0), 'A');
    expect(short.glyphName(1), isNull);
  });

  test('face names prefer post and reject invalid glyph ids', () {
    final face = FontFace.parse(_fixture);
    expect(face.glyphName(2), 'A');
    expect(face.glyphName(10), 'smiley');
    expect(face.glyphName(-1), isNull);
    expect(face.glyphName(face.glyphCount), isNull);
    expect(face.instance({}).glyphName(10), 'smiley');
  });

  test('CFF charset names match the committed name-keyed fixture', () {
    final bytes = File('test/fonts/scene_text_cff.otf').readAsBytesSync();
    final face = FontFace.parse(bytes);
    final cff = CffTable(
      FontBytes(face.tableBytes('CFF ')!),
      cff2: false,
      numGlyphs: face.glyphCount,
    );
    final expected =
        (jsonDecode(
              File('test/fonts/scene_text_cff_metrics.json').readAsStringSync(),
            )
            as Map<String, dynamic>)['names'];
    expect([
      for (var g = 0; g < face.glyphCount; g++) cff.glyphName(g),
    ], expected);
    final fallback = FontFace.parse(
      _replaceTables(bytes, {'post': _post(0x30000).data}),
    );
    expect([
      for (var g = 0; g < face.glyphCount; g++) fallback.glyphName(g),
    ], expected);
    final priority = FontFace.parse(
      _replaceTables(bytes, {'post': _post(0x10000).data}),
    );
    expect(priority.glyphName(1), '.null');
  });

  test('CID-keyed and CFF2 fonts have no charset names', () {
    for (final stem in [
      'scene_text_cid0',
      'scene_text_cid3',
      'scene_text_cff2',
    ]) {
      final bytes = File('test/fonts/$stem.otf').readAsBytesSync();
      final face = FontFace.parse(
        _replaceTables(bytes, {'post': _post(0x30000).data}),
      );
      for (var g = 0; g < face.glyphCount; g++) {
        expect(face.glyphName(g), isNull);
      }
    }
  });

  test('format 14 resolves default and non-default UVS mappings', () {
    final face = FontFace.parse(
      _replaceTables(_fixture, {'cmap': _cmap().data}),
    );
    expect(face.glyphOf(0x41), 2);
    expect(face.variationGlyphOf(0x41, 0xfe0f), 2);
    expect(face.variationGlyphOf(0x42, 0xfe0f), 0);
    expect(face.variationGlyphOf(0x43, 0xfe0f), 7);
    expect(face.variationGlyphOf(0x44, 0xfe0f), isNull);
    expect(face.variationGlyphOf(0x43, 0xfe0e), isNull);
    expect(face.instance({}).variationGlyphOf(0x43, 0xfe0f), 7);
    final map = VariationCharacterMap.parse(
      FontBytes(face.tableBytes('cmap')!),
    )!;
    expect(map.records.single.selector, 0xfe0f);
    expect(map.records.single.defaultRanges, [(first: 0x41, last: 0x42)]);
    expect(map.records.single.nonDefaultMappings, {0x43: 7});
  });

  test('format 14 neuters offsets and truncates selector counts', () {
    final data = _cmap();
    data.data.setUint32(48 + 6, 0xffffffff);
    data.data.setUint32(48 + 10 + 3, 0xffffffff);
    final map = VariationCharacterMap.parse(data)!;
    expect(map.records.first.defaultRanges, isEmpty);
    expect(map.glyphOf(0x43, 0xfe0f, (_) => 2), 7);
    expect(map.glyphOf(0x41, 0xfe0f, (_) => 2), isNull);
    expect(VariationCharacterMap.parse(_bytes([0, 0])), isNull);
  });

  test('vertical metrics preserve missing tables', () {
    expect(verticalMetricsOf(FontFace.parse(_fixture)), isNull);
    final face = FontFace.parse(
      _replaceTables(_fixture, {'VORG': _vorg().data}),
    );
    final metrics = verticalMetricsOf(face)!;
    expect(metrics.vhea, isNull);
    expect(metrics.vmtx, isNull);
    expect(metrics.vvar, isNull);
    expect(metrics.advanceOf(2), isNull);
    expect(metrics.verticalOriginOf(2), 950);
    expect(metrics.verticalOriginOf(1), 880);
    expect(metrics.verticalOriginOf(-1), isNull);
    expect(metrics.verticalOriginOf(face.glyphCount), isNull);
  });

  test('vmtx repeats its last advance and retains each top side bearing', () {
    final face = FontFace.parse(
      _replaceTables(_fixture, {
        'vhea': _vhea(2).data,
        'vmtx': _bytes([
          ..._u16(1000),
          ..._u16(20),
          ..._u16(1100),
          ..._u16(-10),
          for (var g = 2; g < 11; g++) ..._u16(30 + g),
        ]).data,
        'VORG': _vorg().data,
      }),
    );
    final metrics = verticalMetricsOf(face)!;
    expect(metrics.ascender, 900);
    expect(metrics.descender, -300);
    expect(metrics.lineGap, 50);
    expect(metrics.longMetricCount, 2);
    expect(metrics.advanceOf(0), 1000);
    expect(metrics.advanceOf(1), 1100);
    expect(metrics.advanceOf(10), 1100);
    expect(metrics.topSideBearingOf(1), -10);
    expect(metrics.topSideBearingOf(10), 40);
    expect(identical(metrics, verticalMetricsOf(face)), isTrue);
    expect(
      identical(metrics.vmtx, verticalMetricsOf(face.instance({}))!.vmtx),
      isTrue,
    );
  });

  test('vertical truncated records retain the metrics that fit', () {
    final vorg = _vorg();
    vorg.data.setUint16(6, 65535);
    final metrics = verticalMetricsOf(
      FontFace.parse(
        _replaceTables(_fixture, {
          'vhea': _vhea(2).data,
          'vmtx': _bytes([..._u16(1000), ..._u16(20)]).data,
          'VORG': vorg.data,
        }),
      ),
    )!;
    expect(metrics.advanceOf(0), 1000);
    expect(metrics.advanceOf(1), isNull);
    expect(metrics.vorg!.origins.length, 1);
  });

  test(
    'VVAR applies unrounded deltas using normalized instance coordinates',
    () {
      final source = File(
        'test/fonts/scene_text_variations.ttf',
      ).readAsBytesSync();
      final glyphs = FontFace.parse(source).glyphCount;
      final face = FontFace.parse(
        _replaceTables(source, {
          'vhea': _vhea(1).data,
          'vmtx': _bytes([
            ..._u16(1000),
            ..._u16(20),
            for (var g = 1; g < glyphs; g++) ..._u16(20),
          ]).data,
          'VORG': _vorg().data,
          'VVAR': _vvar(glyphs).data,
        }),
      );
      final base = verticalMetricsOf(face)!;
      final metrics = verticalMetricsOf(face.instance({'wght': 650}))!;
      expect(base.advanceOf(2), 1000);
      expect(metrics.advanceOf(2), 1005.25);
      expect(metrics.topSideBearingOf(2), 23.75);
      expect(metrics.verticalOriginOf(2), 955.25);
      expect(identical(base.vvar, metrics.vvar), isTrue);
    },
  );

  test('bad VVAR nested offsets are absent without losing base metrics', () {
    final source = File(
      'test/fonts/scene_text_variations.ttf',
    ).readAsBytesSync();
    final glyphs = FontFace.parse(source).glyphCount;
    final data = _vvar(glyphs);
    data.data.setUint32(4, 0xffffffff);
    final metrics = verticalMetricsOf(
      FontFace.parse(_replaceTables(source, {'VVAR': data.data})),
    )!;
    expect(metrics.vvar, isNotNull);
    expect(metrics.vvar!.store, isNull);
    expect(metrics.advanceDelta(0), 0);
  });

  test('VVAR truncates delta map counts and item delta row counts', () {
    final source = File(
      'test/fonts/scene_text_variations.ttf',
    ).readAsBytesSync();
    final glyphs = FontFace.parse(source).glyphCount;
    final data = _vvar(glyphs);
    final originMap = data.u32(20);
    data.data.setUint16(originMap + 2, 65535);
    data.data.setUint16(24 + 28, 65535);
    final face = FontFace.parse(_replaceTables(source, {'VVAR': data.data}));
    final metrics = verticalMetricsOf(face.instance({'wght': 650}))!;
    expect(metrics.verticalOriginDelta(2), 5.25);
    expect(metrics.advanceDelta(2), 5.25);
  });

  test('corrupted name, UVS and vertical table access never throws', () {
    final random = Random(129);
    final source = FontFace.parse(_fixture);
    final tables = {
      'post': source.tableBytes('post')!,
      'cmap': _cmap().data,
      'vhea': _vhea(1).data,
      'vmtx': _bytes([
        ..._u16(1000),
        for (var i = 0; i < 11; i++) ..._u16(20),
      ]).data,
      'VORG': _vorg().data,
    };
    for (var trial = 0; trial < 300; trial++) {
      final tag = tables.keys.elementAt(trial % tables.length);
      final bytes = Uint8List.fromList(
        tables[tag]!.buffer.asUint8List(
          tables[tag]!.offsetInBytes,
          tables[tag]!.lengthInBytes,
        ),
      );
      bytes[random.nextInt(bytes.length)] = random.nextInt(256);
      if (tag == 'cmap') {
        VariationCharacterMap.parse(
          FontBytes(ByteData.sublistView(bytes)),
        )?.glyphOf(0x41, 0xfe0f, (_) => 2);
      } else if (tag == 'post') {
        final names = PostGlyphNames.parse(
          FontBytes(ByteData.sublistView(bytes)),
        );
        for (var g = 0; g < 11; g++) {
          names?.glyphName(g);
        }
      } else {
        final face = FontFace.parse(
          _replaceTables(_fixture, {
            for (final entry in tables.entries)
              if (entry.key != 'cmap') entry.key: entry.value,
            tag: ByteData.sublistView(bytes),
          }),
        );
        final metrics = verticalMetricsOf(face);
        for (var g = 0; g < face.glyphCount; g++) {
          metrics?.advanceOf(g);
          metrics?.topSideBearingOf(g);
          metrics?.verticalOriginOf(g);
        }
      }
    }
  });
}

List<int> _u16(int value) => [value >> 8 & 255, value & 255];
List<int> _u24(int value) => [value >> 16 & 255, ..._u16(value)];
List<int> _u32(int value) => [value ~/ 16777216 & 255, ..._u24(value)];
FontBytes _bytes(List<int> values) =>
    FontBytes(ByteData.sublistView(Uint8List.fromList(values)));
FontBytes _post(int version, [List<int> rest = const []]) =>
    _bytes([..._u32(version), ...List.filled(28, 0), ...rest]);

FontBytes _cmap() => _bytes([
  ..._u16(0),
  ..._u16(2),
  ..._u16(0),
  ..._u16(4),
  ..._u32(20),
  ..._u16(0),
  ..._u16(5),
  ..._u32(48),
  ..._u16(12),
  ..._u16(0),
  ..._u32(28),
  ..._u32(0),
  ..._u32(1),
  ..._u32(0x41),
  ..._u32(0x41),
  ..._u32(2),
  ..._u16(14),
  ..._u32(38),
  ..._u32(1),
  ..._u24(0xfe0f),
  ..._u32(21),
  ..._u32(29),
  ..._u32(1),
  ..._u24(0x41),
  1,
  ..._u32(1),
  ..._u24(0x43),
  ..._u16(7),
]);

FontBytes _vhea(int count) {
  final data = ByteData(36)
    ..setUint32(0, 0x11000)
    ..setInt16(4, 900)
    ..setInt16(6, -300)
    ..setInt16(8, 50)
    ..setUint16(34, count);
  return FontBytes(data);
}

FontBytes _vorg() => _bytes([
  ..._u32(0x10000),
  ..._u16(880),
  ..._u16(1),
  ..._u16(2),
  ..._u16(950),
]);

FontBytes _vvar(int glyphs) {
  final store = [
    ..._u16(1),
    ..._u32(12),
    ..._u16(1),
    ..._u32(28),
    ..._u16(2),
    ..._u16(1),
    ..._u16(0),
    ..._u16(16384),
    ..._u16(16384),
    ..._u16(0),
    ..._u16(0),
    ..._u16(0),
    ..._u16(glyphs),
    ..._u16(1),
    ..._u16(1),
    ..._u16(0),
    for (var g = 0; g < glyphs; g++) ..._u16(3 + g * 2),
  ];
  final mapAt = 24 + store.length;
  return _bytes([
    ..._u32(0x10000),
    ..._u32(24),
    ..._u32(0),
    ..._u32(mapAt),
    ..._u32(0),
    ..._u32(mapAt + 5),
    ...store,
    0,
    2,
    ..._u16(1),
    1,
    0,
    2,
    ..._u16(1),
    2,
  ]);
}

Uint8List _replaceTables(Uint8List source, Map<String, ByteData> replacements) {
  final data = FontBytes(ByteData.sublistView(source));
  final tables = <String, ByteData>{};
  for (var i = 0; i < data.u16(4); i++) {
    final at = 12 + i * 16;
    final tag = tagName(data.u32(at));
    tables[tag] = data.sub(data.u32(at + 8), data.u32(at + 12)).data;
  }
  tables.addAll(replacements);
  final length =
      12 +
      tables.length * 16 +
      tables.values.fold<int>(
        0,
        (sum, table) => sum + (table.lengthInBytes + 3) ~/ 4 * 4,
      );
  final output = Uint8List(length);
  final out = ByteData.sublistView(output)
    ..setUint32(0, data.u32(0))
    ..setUint16(4, tables.length);
  var record = 12;
  var offset = 12 + tables.length * 16;
  for (final entry in tables.entries) {
    out.setUint32(record, tagOf(entry.key));
    out.setUint32(record + 8, offset);
    out.setUint32(record + 12, entry.value.lengthInBytes);
    output.setRange(
      offset,
      offset + entry.value.lengthInBytes,
      entry.value.buffer.asUint8List(
        entry.value.offsetInBytes,
        entry.value.lengthInBytes,
      ),
    );
    offset += (entry.value.lengthInBytes + 3) ~/ 4 * 4;
    record += 16;
  }
  return output;
}
