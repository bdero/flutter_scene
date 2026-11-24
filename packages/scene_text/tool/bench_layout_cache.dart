// Measures repeated class-pair decoding against cached matrix records.
//   dart compile exe tool/bench_layout_cache.dart -o /tmp/bench_layout_cache
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_text/src/font/font_data.dart';
import 'package:scene_text/src/opentype/gpos.dart';
import 'package:scene_text/src/opentype/layout_common.dart';

void main() {
  final data = ByteData(16 + 32 * 32 * 2);
  final words = [2, 0, 4, 0, 0, 0, 32, 32];
  for (var i = 0; i < words.length; i++) {
    data.setUint16(i * 2, words[i]);
  }
  for (var i = 0; i < 32 * 32; i++) {
    data.setInt16(16 + i * 2, i % 127 - 63);
  }
  final bytes = FontBytes(data);
  final table = PairPositioning2.parse(bytes);
  int cached(int first, int second) {
    final record = table.record(first, second)!;
    return record.value1.xAdvance + record.value2.xAdvance;
  }

  int decoded(int first, int second) {
    final record = _decode(table, bytes, first, second)!;
    return record.$1.xAdvance + record.$2.xAdvance;
  }

  for (var i = 0; i < 32 * 32; i++) {
    cached(i >> 5, i & 31);
    decoded(i >> 5, i & 31);
  }
  final uncached = _time(decoded);
  final reuse = _time(cached);
  stdout.writeln(
    'decoded ${uncached.$1.toStringAsFixed(2)} ns  checksum ${uncached.$2}',
  );
  stdout.writeln(
    'cached ${reuse.$1.toStringAsFixed(2)} ns  checksum ${reuse.$2}',
  );
  if (uncached.$2 != reuse.$2) exitCode = 1;
}

(double, int) _time(int Function(int, int) read) {
  const count = 1000000;
  var best = double.infinity;
  var checksum = 0;
  final watch = Stopwatch();
  for (var batch = 0; batch < 5; batch++) {
    checksum = 0;
    watch
      ..reset()
      ..start();
    for (var i = 0; i < count; i++) {
      checksum = (checksum + read((i >> 5) & 31, i & 31)) & 0x3fffffff;
    }
    watch.stop();
    final nanos = watch.elapsedMicroseconds * 1000 / count;
    if (nanos < best) best = nanos;
  }
  return (best, checksum);
}

(ValueRecord, ValueRecord)? _decode(
  PairPositioning2 table,
  FontBytes bytes,
  int class1,
  int class2,
) {
  if (class1 < 0 ||
      class1 >= table.class1Count ||
      class2 < 0 ||
      class2 >= table.class2Count) {
    return null;
  }
  final size1 = ValueRecord.sizeOf(table.valueFormat1);
  final size = size1 + ValueRecord.sizeOf(table.valueFormat2);
  final index = class1 * table.class2Count + class2;
  if (size != 0 && index >= table.recordCount) return null;
  final offset = 16 + index * size;
  return layoutGuard(
    () => (
      ValueRecord.parse(bytes, offset, table.valueFormat1),
      ValueRecord.parse(bytes, offset + size1, table.valueFormat2),
    ),
  );
}
