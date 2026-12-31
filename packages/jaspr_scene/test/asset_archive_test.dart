@TestOn('vm')
library;

import 'dart:convert';

import 'package:jaspr_scene/src/builder/asset_archive.dart';
import 'package:test/test.dart';

void main() {
  test('an archive unpacks to the files it was packed from', () {
    final files = {
      'a.txt': utf8.encode('one'),
      'dir/b.bin': [0, 255, 7],
      'empty': <int>[],
    };
    expect(unpackAssetArchive(packAssetArchive(files)), files);
  });

  test('the layout is a header length, the header, then the bytes', () {
    final archive = packAssetArchive({
      'a': [1, 2],
    });
    const header = '[["a",2]]';
    expect(archive, [0, 0, 0, header.length, ...utf8.encode(header), 1, 2]);
  });
}
