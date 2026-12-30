import 'dart:typed_data';

import 'package:scene_core/shader_bundle.dart' as bundle;
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:test/test.dart';

void main() {
  test('reads the selected target from a nonzero byte view', () {
    fb.BackendShaderObjectBuilder variant(int id) =>
        fb.BackendShaderObjectBuilder(
          stage: fb.ShaderStage.kFragment,
          entrypoint: 'main$id',
          shader: [id],
        );
    final bytes = fb.ShaderBundleObjectBuilder(
      shaders: [
        fb.ShaderObjectBuilder(
          name: 'lighting',
          metalIos: variant(1),
          metalDesktop: variant(2),
          openglEs: variant(3),
          vulkan: variant(4),
        ),
        fb.ShaderObjectBuilder(name: 'missing'),
        fb.ShaderObjectBuilder(openglEs: variant(5)),
      ],
    ).toBytes();
    final storage = Uint8List(bytes.length + 16)..setAll(8, bytes);
    final data = ByteData.sublistView(storage, 8, 8 + bytes.length);
    for (final (backend, id) in <(bundle.ShaderBundleBackend, int)>[
      (.metalIos, 1),
      (.metalDesktop, 2),
      (.openglEs, 3),
      (.vulkan, 4),
    ]) {
      final entries = bundle.readShaderBundle(data, backend: backend);
      expect(entries.keys, ['lighting']);
      final shader = entries['lighting']!;
      expect(shader.shader, [id]);
      expect(shader.entrypoint, 'main$id');
      expect(shader.stage, bundle.ShaderStage.kFragment);
    }
  });

  test('a bundle without shaders has no entries', () {
    final data = ByteData.sublistView(fb.ShaderBundleObjectBuilder().toBytes());
    expect(bundle.readShaderBundle(data, backend: .openglEs), isEmpty);
  });
}
