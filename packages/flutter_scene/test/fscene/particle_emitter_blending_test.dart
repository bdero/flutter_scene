// ignore_for_file: implementation_imports
import 'package:flutter_scene/scene.dart' show Component, MaterialBlending;
import 'package:scene_world_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_world_3d/src/fscene/realize/declarative_codec.dart';
import 'package:scene_world_3d/src/fscene/realize/realize.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';

class _Holder extends Component {
  MaterialBlending blending = MaterialBlending.normal;
}

void main() {
  test('an enum field reads renamed values through formerValues', () {
    final field = ComponentField.enumString<_Holder, MaterialBlending>(
      'blending',
      values: MaterialBlending.values,
      defaultValue: MaterialBlending.normal,
      formerValues: const {'alpha': MaterialBlending.normal},
      get: (c) => c.blending,
      set: (c, v) => c.blending = v,
    );
    final holder = _Holder()..blending = MaterialBlending.screen;
    final context = RealizeContext(SceneDocument());
    field.write!(holder, const StringValue('alpha'), context);
    expect(holder.blending, MaterialBlending.normal);
    field.write!(holder, const StringValue('multiply'), context);
    expect(holder.blending, MaterialBlending.multiply);
  });

  test('particle emitters save blending and read the old blendMode', () {
    final codec = defaultComponentRegistry().codecFor('particleEmitter')!;
    final def = codec.propertySchema.singleWhere((d) => d.name == 'blending');
    expect(def.formerNames, contains('blendMode'));
    expect(def.options, [for (final m in MaterialBlending.values) m.name]);
    expect((def.defaultValue! as StringValue).value, 'normal');
    expect(codec.propertySchema.where((d) => d.name == 'blendMode'), isEmpty);
  });
}
