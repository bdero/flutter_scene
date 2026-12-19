// ignore_for_file: implementation_imports
import 'package:scene_core/src/gpu/shared/texture_size_search.dart';
import 'package:test/test.dart';

/// What the search answers on a device that takes [limit], and the sides it
/// was refused on the way.
(int, List<int>) _search(int limit) {
  final refused = <int>[];
  final found = searchMaxTextureSize((side) {
    if (side > limit) refused.add(side);
    return side <= limit;
  });
  return (found, refused);
}

void main() {
  group('searchMaxTextureSize', () {
    test('asks once where the maximum is accepted', () {
      for (final limit in [8192, 16384]) {
        var asked = 0;
        expect(
          searchMaxTextureSize((side) {
            asked++;
            return side <= limit;
          }),
          8192,
        );
        expect(asked, 1);
      }
    });

    test('finds a smaller limit', () {
      // A Raspberry Pi 5 takes 7680.
      final (found, refused) = _search(7680);
      expect(found, 7680);
      expect(refused, [8192, 7936]);
      expect(_search(4096).$1, 4096);
      expect(_search(2048).$1, 2048);
    });

    test('rounds down to a side that was accepted', () {
      expect(_search(5000).$1, 4864);
      expect(_search(8191).$1, 7936);
    });

    test('keeps the maximum where no size is accepted', () {
      expect(_search(0).$1, 8192);
    });
  });
}
