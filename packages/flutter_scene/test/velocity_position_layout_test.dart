import 'package:scene3d/src/geometry/geometry.dart'
    show kUnskinnedInstancedLayout;
import 'package:scene3d/src/material/instance_attributes.dart';
import 'package:scene3d/src/material/vertex_attributes.dart';
import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

const _instance = VertexBufferDescriptor(
  strideInBytes: 80,
  stepMode: gpu.VertexStepMode.instance,
  attributes: [
    VertexAttributeDescriptor(
      name: 'model_transform_0',
      format: gpu.VertexFormat.float32x4,
    ),
  ],
);

UnskinnedGeometry _declared(VertexBufferDescriptor first) =>
    UnskinnedGeometry()
      ..setVertexLayout(VertexLayoutDescriptor(buffers: [first, _instance]));

void main() {
  test('reads a declared float position stream', () {
    const first = VertexBufferDescriptor(
      strideInBytes: 12,
      attributes: [
        VertexAttributeDescriptor(
          name: 'position',
          format: gpu.VertexFormat.float32x3,
        ),
      ],
    );
    final layout = _declared(first).velocityPositionLayout;

    expect(layout, isNotNull);
    expect(layout!.buffers.first, first);
    expect(layout.buffers, hasLength(2));
  });

  test('skips a packed first stream', () {
    const first = VertexBufferDescriptor(
      strideInBytes: 8,
      attributes: [
        VertexAttributeDescriptor(
          name: 'packed',
          format: gpu.VertexFormat.uint32x2,
        ),
      ],
    );

    expect(_declared(first).velocityPositionLayout, isNull);
  });

  test('builds the layout once for an unchanged declaration', () {
    const first = VertexBufferDescriptor(
      strideInBytes: 12,
      attributes: [
        VertexAttributeDescriptor(
          name: 'position',
          format: gpu.VertexFormat.float32x3,
        ),
      ],
    );
    final geometry = _declared(first);

    expect(
      identical(
        geometry.velocityPositionLayout,
        geometry.velocityPositionLayout,
      ),
      isTrue,
    );
  });

  test('material velocity layout replaces the instance record slot', () {
    final geometry = UnskinnedGeometry();
    final layout = geometry.velocityVertexLayoutFor(
      null,
      VertexAttributeSchema.none,
    )!;
    expect(layout.buffers.length, kUnskinnedInstancedLayout.buffers.length);
    expect(layout.buffers.first, kUnskinnedInstancedLayout.buffers.first);
    final instance = layout.buffers.last;
    expect(instance.stepMode, gpu.VertexStepMode.instance);
    expect(instance.strideInBytes, 144);
    expect(instance.attributes.map((a) => (a.name, a.offsetInBytes)), [
      ('model_transform_0', 0),
      ('model_transform_1', 16),
      ('model_transform_2', 32),
      ('model_transform_3', 48),
      ('prev_model_transform_0', 64),
      ('prev_model_transform_1', 80),
      ('prev_model_transform_2', 96),
      ('prev_model_transform_3', 112),
      ('instance_color', 128),
    ]);
    expect(
      identical(
        geometry.velocityVertexLayoutFor(null, VertexAttributeSchema.none),
        layout,
      ),
      isTrue,
    );
  });

  test(
    'material velocity layout widens the record for instance attributes',
    () {
      final schema = InstanceAttributeSchema.fromMetadata({
        'instance_attributes': [
          {'name': 'wobble', 'type': 'float', 'offset': 80},
          {'name': 'tint', 'type': 'vec3', 'offset': 84},
        ],
      })!;
      final geometry = UnskinnedGeometry();
      final layout = geometry.velocityVertexLayoutFor(
        schema,
        VertexAttributeSchema.none,
      )!;
      final instance = layout.buffers.last;
      expect(instance.strideInBytes, 164);
      expect(
        instance.attributes.sublist(9).map((a) => (a.name, a.offsetInBytes)),
        [('instance_wobble', 144), ('instance_tint', 148)],
      );
      expect(instance.attributes[10].format, gpu.VertexFormat.float32x3);
    },
  );

  test('material velocity layout needs the engine instance-rate slot', () {
    const first = VertexBufferDescriptor(
      strideInBytes: 12,
      attributes: [
        VertexAttributeDescriptor(
          name: 'position',
          format: gpu.VertexFormat.float32x3,
        ),
      ],
    );
    final geometry = UnskinnedGeometry()
      ..setVertexLayout(
        VertexLayoutDescriptor(buffers: [first]),
        bindsModelTransform: false,
      );
    expect(
      geometry.velocityVertexLayoutFor(null, VertexAttributeSchema.none),
      isNull,
    );
  });
}
