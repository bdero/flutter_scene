import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

final class _Shader extends gpu.Shader {
  @override
  gpu.ShaderStage get stage => gpu.ShaderStage.vertex;

  @override
  gpu.UniformSlot getUniformSlot(String uniformName) =>
      _Slot(this, uniformName);
}

final class _Slot extends gpu.UniformSlot {
  _Slot(this.shader, this.uniformName);

  @override
  final gpu.Shader shader;
  @override
  final String uniformName;
  @override
  int? get sizeInBytes => uniformName == 'Params' ? 16 : null;
  @override
  int? getMemberOffsetInBytes(String memberName) => null;
}

final class _Buffer extends gpu.DeviceBuffer {
  @override
  int get sizeInBytes => 256;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

gpu.BufferView _view(int length) =>
    gpu.BufferView(_Buffer(), offsetInBytes: 0, lengthInBytes: length);

final class _Pass extends gpu.RenderPass implements TransientWriter {
  final blocks = <Float32List>[];
  final shaders = <gpu.Shader>[];
  final indexOffsets = <int>[];

  @override
  gpu.BufferView emplace(ByteData bytes) {
    blocks.add(Float32List.fromList(Float32List.sublistView(bytes)));
    return _view(bytes.lengthInBytes);
  }

  @override
  void bindVertexBuffer(gpu.BufferView bufferView, {int slot = 0}) {}

  @override
  void bindIndexBuffer(gpu.BufferView bufferView, gpu.IndexType indexType) {
    indexOffsets.add(bufferView.offsetInBytes);
  }

  @override
  void bindUniform(gpu.UniformSlot slot, gpu.BufferView bufferView) {
    shaders.add(slot.shader);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CustomGeometry _geometry(int stride) =>
    CustomGeometry(
        vertexShader: _Shader(),
        layout: VertexLayoutDescriptor(
          buffers: [
            VertexBufferDescriptor(
              strideInBytes: stride,
              attributes: const [
                VertexAttributeDescriptor(
                  name: 'packed',
                  format: gpu.VertexFormat.uint32x4,
                  offsetInBytes: 0,
                ),
              ],
            ),
          ],
        ),
      )
      ..setVertices(_view(4 * stride), 4)
      ..setIndices(_view(12), gpu.IndexType.int16);

void main() {
  for (final stride in [20, 24]) {
    test('a $stride-byte stream sees each index range and camera', () {
      final geometry = _geometry(stride);
      expect(geometry.emitsStandardVaryings, isFalse);
      expect(geometry.bindsModelTransformInstance, isFalse);
      expect(geometry.materialVertexVariant, isNull);
      final pass = _Pass();
      final scratch = Float32List(4);
      final model = Matrix4.identity();
      geometry.onBind = (draw) {
        expect(draw.modelTransform, same(model));
        scratch[0] = draw.firstIndex.toDouble();
        scratch[1] = draw.cameraPosition.y;
        scratch[2] = draw.cameraTransform.entry(0, 0);
        scratch[3] = draw.depthBias;
        draw.setUniformBlock('Params', ByteData.sublistView(scratch));
      };
      final alternate = _Shader();
      for (final first in [0, 3]) {
        geometry.setDrawWindow(first, 3);
        geometry.bind(
          pass,
          pass,
          model,
          Matrix4.identity()..setEntry(0, 0, first + 1.0),
          Vector3(0, first == 0 ? 2 : -2, 0),
          shaderOverride: first == 0 ? null : alternate,
          depthBias: 0.25,
        );
        geometry.clearDrawWindow();
      }
      expect(pass.indexOffsets, [0, 6]);
      expect(pass.shaders, [geometry.vertexShader, alternate]);
      expect(pass.blocks, [
        [0, 2, 1, 0.25],
        [3, -2, 4, 0.25],
      ]);
    });
  }

  test('a failed draw releases the writer and rejects invalid blocks', () {
    final geometry = _geometry(20);
    final pass = _Pass();
    late VertexUniforms retained;
    geometry.onBind = (draw) {
      retained = draw;
      expect(
        () => draw.setUniformBlock('Missing', ByteData(16)),
        throwsStateError,
      );
      draw.setUniformBlock('Params', ByteData(12));
    };
    expect(
      () => geometry.bind(
        pass,
        pass,
        Matrix4.identity(),
        Matrix4.identity(),
        Vector3.zero(),
      ),
      throwsArgumentError,
    );
    expect(
      () => retained.setUniformBlock('Params', ByteData(16)),
      throwsStateError,
    );
    expect(pass.blocks, isEmpty);
  });
}
