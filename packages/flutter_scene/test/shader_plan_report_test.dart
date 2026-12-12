import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/plan_report.dart';

void main() {
  const plan = <String, Object?>{
    'app': 'my_game',
    'target': 'opengl_es',
    'definitions': [
      {
        'source': 'packages/scene_world_3d/assets/materials/pbr.fmat',
        'features': ['normal_map', 'clearcoat'],
      },
      {'source': 'shaders/hologram.fmat', 'features': <String>[]},
      {'source': 'shaders/dynamic.fmat', 'features': null},
    ],
    'entry_points': ['ambient_occlusion', 'directional_light'],
    'scene_features': ['ambientOcclusion', 'shadows'],
    'loads': [
      {'function': 'loadScene', 'path': 'assets/level.glb', 'read': true},
      {'function': 'loadScene', 'path': null, 'read': false},
    ],
    'variants': [
      {
        'entry': 'Standard_00000420',
        'family': 'Standard',
        'features': ['shadows', 'ambientOcclusion'],
      },
    ],
    'notes': ['loadScene is called with a path that is not a constant.'],
  };

  test('a plan reads as what the build found and built', () {
    final text = describeShaderPlan(plan);
    expect(text, startsWith('Shader plan for my_game (opengl_es)\n'));
    expect(text, contains('Material definitions (3)'));
    expect(text, contains('pbr.fmat  normal_map, clearcoat'));
    expect(text, contains('shaders/hologram.fmat  no features'));
    expect(text, contains('shaders/dynamic.fmat  features not constant'));
    expect(text, contains('Scene features the app can turn on (2)'));
    expect(text, contains('  ambientOcclusion, shadows'));
    expect(text, contains('loadScene  assets/level.glb\n'));
    expect(text, contains('loadScene  path not constant  (not read)'));
    expect(text, contains('Variants built (1)'));
    expect(text, contains('Standard_00000420  shadows, ambientOcclusion'));
    expect(text, contains('Not seen by the build (1)'));
    expect(shaderPlanNotes(plan), hasLength(1));
  });

  test('a variant the build left out is listed with why, not as built', () {
    final withLeftOut = {
      ...plan,
      'variants': [
        ...plan['variants']! as List,
        {
          'entry': 'Hologram_d0_00000420',
          'family': 'my_game/shaders/hologram[]',
          'features': ['shadows', 'ambientOcclusion'],
        },
      ],
      'left_out': [
        {
          'entry': 'Hologram_d0_00000420',
          'problems': ['takes a derivative after an early return'],
        },
      ],
    };
    final text = describeShaderPlan(withLeftOut);
    expect(text, contains('Variants built (1)'));
    expect(
      text,
      contains(
        'Variants left out (1), whose draws use the generic shaders\n'
        '  Hologram_d0_00000420  takes a derivative after an early return',
      ),
    );
    expect(shaderPlanLeftOut(withLeftOut), {
      'Hologram_d0_00000420': ['takes a derivative after an early return'],
    });
    expect(shaderPlanLeftOut(plan), isEmpty);
    expect(describeShaderPlan(plan), isNot(contains('Variants left out')));
  });

  test('a plan with nothing to build says the generic variants fit', () {
    final text = describeShaderPlan(const {
      'definitions': <Object?>[],
      'scene_features': <Object?>[],
      'loads': <Object?>[],
      'variants': <Object?>[],
      'notes': <Object?>[],
    });
    expect(text, startsWith('Shader plan\n'));
    expect(text, contains('No variants built.'));
    expect(text, isNot(contains('Content loads')));
    expect(text, isNot(contains('Not seen by the build')));
    expect(shaderPlanNotes(const {}), isEmpty);
  });
  test('the sets of scene features an app declared are listed', () {
    expect(
      describeShaderPlan(plan),
      isNot(contains('Scene feature sets the app declared')),
    );
    final text = describeShaderPlan({
      ...plan,
      'declared_scene_features': [
        ['shadows', 'ambientOcclusion'],
        <String>[],
      ],
    });
    expect(text, contains('Scene feature sets the app declared (2)'));
    expect(text, contains('  shadows, ambientOcclusion\n'));
    expect(text, contains('  none\n'));
  });
}
