import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene3d/src/material/material_parameters.dart';

String _material(String materialBody, {String vertex = ''}) =>
    '''
material {
  name: "Glow",
  shading_model: unlit,
$materialBody
}
$vertex
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(feature_rim ? 1.0 : 0.0);
    PrepareMaterial(material);
  }
}
''';

void main() {
  test('each feature adds a hidden parameter after the declared ones', () {
    final compiled = compileFmat(
      _material('''
  features: [rim, pulse],
  parameters: [
    { name: "tint", type: vec4 },
  ],'''),
    );
    expect(compiled.material.features, ['rim', 'pulse']);
    expect(
      [for (final p in compiled.material.uniformParameters) p.name],
      ['tint', 'fmat_feature_rim', 'fmat_feature_pulse'],
    );
    expect(compiled.sidecar['features'], ['rim', 'pulse']);
    expect(compileFmat(_material('')).sidecar.containsKey('features'), isFalse);
  });

  test('the shared shader reads a feature from its parameter, and a variant '
      'built for a definition fixes it', () {
    final compiled = compileFmat(_material('  features: [rim, pulse],'));
    expect(
      compiled.glsl,
      contains('#define feature_rim (material_params.fmat_feature_rim > 0.5)'),
    );
    expect(
      compiled.glsl,
      contains(
        '#define feature_pulse (material_params.fmat_feature_pulse > 0.5)',
      ),
    );
    // Read after the block that declares it.
    expect(
      compiled.glsl.indexOf('#define feature_rim'),
      greaterThan(compiled.glsl.indexOf('uniform MaterialParams')),
    );

    final fixed = emitFragmentGlsl(compiled.material, fixedFeatures: {'rim'});
    expect(fixed, contains('#define feature_rim true'));
    expect(fixed, contains('#define feature_pulse false'));
    expect(fixed, isNot(contains('fmat_feature_rim > 0.5')));
  });

  test('the vertex stage reads features too', () {
    final compiled = compileFmat(
      _material(
        '  features: [rim],',
        vertex: '''
vertex {
  void Vertex(inout VertexInputs vertex) {
    if (feature_rim) vertex.world_position.y += 1.0;
  }
}
''',
      ),
    );
    expect(compiled.vertexGlsl, isNotEmpty);
    for (final MapEntry(:key, :value) in compiled.vertexGlsl.entries) {
      // The velocity variant evaluates the hook at both poses, so its feature
      // symbols read the velocity parameter block rather than material_params.
      final define = key.endsWith('VelocityVertex')
          ? '#define feature_rim '
                '(FLUTTER_SCENE_VELOCITY_fmat_feature_rim > 0.5)'
          : '#define feature_rim (material_params.fmat_feature_rim > 0.5)';
      expect(value, contains(define), reason: key);
    }
  });

  test('a malformed feature list is rejected', () {
    for (final body in [
      '  features: rim,',
      '  features: [rim, rim],',
      '  features: ["rim"],',
      '  features: [${[for (var i = 0; i < 17; i++) 'f$i'].join(', ')}],',
      '  parameters: [ { name: "fmat_feature_x", type: float } ],',
    ]) {
      expect(
        () => compileFmat(_material(body)),
        throwsA(isA<FmatException>()),
        reason: body,
      );
    }
  });

  test('a definition switches features through hidden parameters', () {
    final parameters = MaterialParameters.withLayout(
      blockName: 'MaterialParams',
      blockSizeBytes: 32,
      parameters: {
        'tint': (type: FmatType.vec4, offset: 0, sourceColor: false),
        'fmat_feature_rim': (
          type: FmatType.float_,
          offset: 16,
          sourceColor: false,
        ),
        'fmat_feature_pulse': (
          type: FmatType.float_,
          offset: 20,
          sourceColor: false,
        ),
      },
    );
    // Not parameters an app sets, lists or saves.
    expect(parameters.parameterNames, ['tint']);
    double at(int offset) =>
        parameters.rawBlock.getFloat32(offset, Endian.host);

    parameters.setFeature('rim', true);
    expect(at(16), 1.0);
    expect(at(20), 0.0);
    expect(parameters.assignedValues, isEmpty);
    parameters
      ..setFeature('rim', false)
      ..setFeature('pulse', true)
      // Not a feature of this material.
      ..setFeature('sparkle', true);
    expect(at(16), 0.0);
    expect(at(20), 1.0);
  });
}
