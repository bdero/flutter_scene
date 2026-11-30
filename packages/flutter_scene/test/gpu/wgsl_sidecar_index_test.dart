import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene/src/gpu/shared/wgsl_sidecar_index.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WgslSidecarIndex', () {
    test('indexes shader entries without decoding unused entries', () {
      final json = jsonEncode({
        'format': 2,
        'extra': {
          'nested': [1, 2, '{not a shader}'],
        },
        'shaders': {
          'VertexA': {
            'stage': 'vertex',
            'wgsl':
                'fn main() -> @builtin(position) vec4f { return vec4f(0.0); } // "escaped \\" { } [ ]"',
            'inputs': [
              {'name': 'position', 'location': 0},
            ],
          },
          'FragmentB': {
            'stage': 'fragment',
            'wgsl':
                '@fragment fn main() -> @location(0) vec4f { return vec4f(1.0); }',
          },
        },
      });

      final index = WgslSidecarIndex.fromUtf8(
        Uint8List.fromList(utf8.encode(json)),
        source: 'test.shaderbundle',
      );
      expect(index.length, 2);
      expect(index.hasBytes, isTrue);

      final vertex = index.decodeEntry('VertexA', evict: true);
      expect(vertex, isNotNull);
      expect(vertex!['stage'], 'vertex');
      expect(vertex['wgsl'], contains('escaped \\" { } [ ]'));
      expect(index.length, 1);
      expect(index.hasBytes, isTrue);
      // Evicted entry is no longer present.
      expect(index.decodeEntry('VertexA'), isNull);

      final fragment = index.decodeEntry('FragmentB', evict: true);
      expect(fragment, isNotNull);
      expect(fragment!['stage'], 'fragment');
      expect(index.length, 0);
      // Raw UTF-8 buffer is dropped once all entries have been evicted.
      expect(index.hasBytes, isFalse);
    });

    test('handles shaders appearing before format key', () {
      const json =
          '{"shaders":{"S":{"stage":"compute","wgsl":"fn main(){}"}},"format":2}';
      final index = WgslSidecarIndex.fromJsonString(json, source: 'reordered');
      expect(index.decodeEntry('S')?['stage'], 'compute');
    });

    test('rejects unsupported sidecar format', () {
      const json = '{"format":1,"shaders":{}}';
      expect(
        () => WgslSidecarIndex.fromJsonString(json, source: 'old'),
        throwsStateError,
      );
    });

    test('replaceWith updates entries in place for hot reload', () {
      final index = WgslSidecarIndex.fromJsonString(
        '{"format":2,"shaders":{"A":{"stage":"vertex","wgsl":"v1"}}}',
        source: 'reload',
      );
      final next = WgslSidecarIndex.fromJsonString(
        '{"format":2,"shaders":{"A":{"stage":"vertex","wgsl":"v2"},"B":{"stage":"fragment","wgsl":"f2"}}}',
        source: 'reload',
      );
      index.replaceWith(next);
      expect(index.decodeEntry('A')?['wgsl'], 'v2');
      expect(index.decodeEntry('B')?['wgsl'], 'f2');
    });
  });
}
