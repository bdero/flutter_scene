// A `.fmat` material made from a definition, which loads in the background.
//
// ignore_for_file: implementation_imports, invalid_use_of_internal_member
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_world_3d/src/fmat/fmat_ast.dart' show FmatType;
import 'package:scene_world_3d/src/material/fmat_material.dart';
import 'package:scene_world_3d/src/material/material_blending.dart';
import 'package:scene_world_3d/src/material/material_group.dart';
import 'package:scene_world_3d/src/material/material_parameters.dart';
import 'package:vector_math/vector_math.dart';

// The uniform block of the material below: a float then a vec4.
const Map<String, int> _offsets = {'gain': 0, 'tint': 16};

final class _FakeSlot extends gpu.UniformSlot {
  @override
  int? get sizeInBytes => 32;

  @override
  int? getMemberOffsetInBytes(String memberName) => _offsets[memberName];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeShader extends gpu.Shader {
  @override
  gpu.UniformSlot getUniformSlot(String uniformName) => _FakeSlot();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Holds nothing, so every load from it fails.
final class _NoAssets extends AssetSource {
  @override
  Future<ByteData> load(String key) async => throw AssetNotFoundException(key);
}

const Map<String, Object?> _metadata = {
  'shading_model': 'lit',
  'blending': 'opaque',
  'depth_layer': 1,
  'features': ['rim'],
  'parameters': [
    {'name': 'gain', 'type': 'float', 'default': 0.5},
    {
      'name': 'tint',
      'type': 'vec4',
      'default': [1.0, 1.0, 1.0, 1.0],
    },
  ],
};

const _source = FmatSource<FmatFeature>('shaders/glow.fmat');

FmatDefinition<FmatFeature> _definition([Set<String> features = const {}]) =>
    FmatDefinition.unrecorded(_source, {
      for (final feature in features) FmatFeature(feature),
    });

void main() {
  late List<(Object, String?)> reported;
  late EngineErrorReporter previous;

  setUp(() {
    reported = [];
    previous = engineErrorReporter;
    engineErrorReporter = (error, stack, context) {
      reported.add((error, context));
    };
  });

  tearDown(() => engineErrorReporter = previous);

  group('parameters with no layout yet', () {
    test('keep what is set and apply it when the layout arrives', () {
      final tint = Vector4(0.1, 0.2, 0.3, 1.0);
      final parameters = MaterialParameters.pending()
        ..setFloat('gain', 2.0)
        ..setVec4('tint', tint);
      // The value at the time of the set is the one kept.
      tint.x = 9.0;
      expect(parameters.isPending, isTrue);
      expect(() => parameters.getFloat('gain'), throwsStateError);
      expect(() => parameters.getTexture('detail'), throwsStateError);

      parameters.updateFromLayout(
        blockName: 'MaterialParams',
        blockSizeBytes: 32,
        parameters: const {
          'gain': (type: FmatType.float_, offset: 0, sourceColor: false),
          'tint': (type: FmatType.vec4, offset: 16, sourceColor: false),
          'other': (type: FmatType.float_, offset: 4, sourceColor: false),
        },
        defaults: const {'gain': 0.5, 'other': 0.25},
      );
      expect(parameters.isPending, isFalse);
      expect(parameters.getFloat('gain'), 2.0);
      expect(parameters.getVec4('tint').x, closeTo(0.1, 1e-6));
      expect(parameters.getFloat('other'), 0.25);
      expect(parameters.isParameterAssigned('gain'), isTrue);
      expect(parameters.isParameterAssigned('other'), isFalse);
      expect(reported, isEmpty);
    });

    test('keep a value set by name as it was when set', () {
      final tint = Vector4(0.1, 0.2, 0.3, 1.0);
      final parameters = MaterialParameters.pending()..['tint'] = tint;
      tint.setZero();
      parameters.updateFromLayout(
        blockName: 'MaterialParams',
        blockSizeBytes: 32,
        parameters: const {
          'tint': (type: FmatType.vec4, offset: 16, sourceColor: false),
        },
      );
      expect(parameters.getVec4('tint').x, closeTo(0.1, 1e-6));
    });

    test('run what asks about the layout once it is known', () {
      final parameters = MaterialParameters.pending();
      var ran = 0;
      parameters.whenLayoutKnown('gain', () {
        ran++;
        if (parameters.hasParameterOfType('gain', FmatType.float_)) {
          parameters.setFloat('gain', 3.0);
        }
      });
      expect(ran, 0);
      parameters.updateFromLayout(
        blockName: 'MaterialParams',
        blockSizeBytes: 32,
        parameters: const {
          'gain': (type: FmatType.float_, offset: 0, sourceColor: false),
        },
      );
      expect(ran, 1);
      expect(parameters.getFloat('gain'), 3.0);
      // With a layout it runs at once.
      parameters.whenLayoutKnown('gain', () => ran++);
      expect(ran, 2);
    });

    test('a set the layout rejects is reported and the rest still apply', () {
      final parameters = MaterialParameters.pending()
        ..setFloat('missing', 1.0)
        ..setVec4('gain', Vector4.zero())
        ..setFloat('other', 0.75);
      parameters.updateFromLayout(
        blockName: 'MaterialParams',
        blockSizeBytes: 32,
        parameters: const {
          'gain': (type: FmatType.float_, offset: 0, sourceColor: false),
          'other': (type: FmatType.float_, offset: 4, sourceColor: false),
        },
        defaults: const {'gain': 0.5},
      );
      expect(parameters.getFloat('gain'), 0.5);
      expect(parameters.getFloat('other'), 0.75);
      expect(reported, hasLength(2));
      expect(reported.first.$2, contains('before its material loaded'));
    });
  });

  group('a material made from a definition', () {
    test('waits for its shaders, then draws with what was set on it', () async {
      final material = FmatMaterial(_definition({'rim'}), bundle: _NoAssets())
        ..parameters.setFloat('gain', 2.0)
        ..blending = MaterialBlending.additive;
      expect(material.isLoaded, isFalse);
      expect(material.drawsNothing, isTrue);
      expect(material.awaitsDeferredResources, isTrue);
      expect(fmatMaterialLoadsPending, isTrue);

      // What the load would hand over.
      material.adoptLoaded(fragmentShader: _FakeShader(), metadata: _metadata);
      expect(material.isLoaded, isTrue);
      expect(material.drawsNothing, isFalse);
      expect(material.features, ['rim']);
      expect(material.parameters.getFloat('gain'), 2.0);
      expect(material.parameters.getVec4('tint'), Vector4(1, 1, 1, 1));
      // Set while loading, so it outranks the `.fmat`'s opaque.
      expect(material.blending, MaterialBlending.additive);
      // Never set, so the `.fmat`'s value applies.
      expect(material.depthLayer, 1);

      await material.whenLoaded.then<void>((_) {}, onError: (Object _) {});
    });

    test('keeps render state assigned while loading even at its default, '
        'and a group write to it', () async {
      final material = FmatMaterial(_definition(), bundle: _NoAssets())
        ..depthLayer = 0
        ..blending = MaterialBlending.normal;
      final tint = Vector4(0.5, 0.25, 0.0, 1.0);
      MaterialGroup([material])
        ..setFloat('gain', 4.0)
        ..setVec4('tint', tint)
        // No member declares this, which a group skips without a report.
        ..setFloat('missing', 1.0);
      tint.setZero();

      material.adoptLoaded(fragmentShader: _FakeShader(), metadata: _metadata);
      // The `.fmat` declares layer 1, and the explicit 0 stands.
      expect(material.depthLayer, 0);
      expect(material.blending, MaterialBlending.normal);
      expect(material.parameters.getFloat('gain'), 4.0);
      expect(material.parameters.getVec4('tint').x, closeTo(0.5, 1e-6));
      expect(reported, isEmpty);

      await material.whenLoaded.then<void>((_) {}, onError: (Object _) {});
    });

    test('a failed load is reported, completes whenLoaded with the error '
        'and leaves a material that draws nothing', () async {
      final material = FmatMaterial(_definition(), bundle: _NoAssets());
      final settled = fmatMaterialLoadsSettled;
      expect(settled, isNotNull);
      await expectLater(material.whenLoaded, throwsA(anything));
      await settled;
      expect(fmatMaterialLoadsPending, isFalse);
      expect(fmatMaterialLoadsSettled, isNull);
      expect(material.awaitsDeferredResources, isFalse);
      expect(material.isLoaded, isFalse);
      expect(material.drawsNothing, isTrue);
      expect(reported, hasLength(1));
      expect(reported.single.$2, contains('shaders/glow.fmat'));
    });

    test('a definition naming a feature the material lacks fails the '
        'load', () async {
      final material = FmatMaterial(
        _definition({'pulse'}),
        bundle: _NoAssets(),
      );
      expect(
        () => material.adoptLoaded(
          fragmentShader: _FakeShader(),
          metadata: _metadata,
        ),
        throwsArgumentError,
      );
      await material.whenLoaded.then<void>((_) {}, onError: (Object _) {});
    });

    test('a loaded material is loaded at once', () async {
      final material = FmatMaterial.loaded(
        fragmentShader: _FakeShader(),
        metadata: _metadata,
      );
      expect(material.isLoaded, isTrue);
      expect(material.awaitsDeferredResources, isFalse);
      await material.whenLoaded;
    });
  });
}
