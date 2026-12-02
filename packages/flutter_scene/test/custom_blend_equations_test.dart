@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/preprocessed_material.dart'
    show resolveDeclaredBlendState;
import 'package:flutter_test/flutter_test.dart';

String? _findImpellerc() {
  final flutterWhich = Process.runSync('which', ['flutter']);
  if (flutterWhich.exitCode != 0) return null;
  final flutterBin = File(
    (flutterWhich.stdout as String).trim(),
  ).resolveSymbolicLinksSync();
  final sdkRoot = File(flutterBin).parent.parent.path;
  final candidates = [
    '$sdkRoot/bin/cache/artifacts/engine/darwin-x64/impellerc',
    '$sdkRoot/bin/cache/artifacts/engine/darwin-arm64/impellerc',
    '$sdkRoot/bin/cache/artifacts/engine/linux-x64/impellerc',
  ];
  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

void main() {
  group('MaterialBlendState presets and equality', () {
    test('presets carry expected operators and factors', () {
      expect(
        MaterialBlendState.premultiplied.colorOperation,
        MaterialBlendOperation.add,
      );
      expect(
        MaterialBlendState.premultiplied.sourceColorFactor,
        MaterialBlendFactor.one,
      );
      expect(
        MaterialBlendState.premultiplied.destinationColorFactor,
        MaterialBlendFactor.oneMinusSourceAlpha,
      );

      expect(
        MaterialBlendState.straightAlpha.sourceColorFactor,
        MaterialBlendFactor.sourceAlpha,
      );
      expect(
        MaterialBlendState.additive.destinationColorFactor,
        MaterialBlendFactor.one,
      );
      expect(
        MaterialBlendState.multiply.sourceColorFactor,
        MaterialBlendFactor.destinationColor,
      );
      expect(
        MaterialBlendState.multiply.destinationColorFactor,
        MaterialBlendFactor.oneMinusSourceAlpha,
      );
      expect(
        MaterialBlendState.subtract.colorOperation,
        MaterialBlendOperation.reverseSubtract,
      );
      expect(MaterialBlendState.min.colorOperation, MaterialBlendOperation.min);
      expect(MaterialBlendState.max.colorOperation, MaterialBlendOperation.max);

      const customA = MaterialBlendState(
        colorOperation: MaterialBlendOperation.subtract,
        sourceColorFactor: MaterialBlendFactor.sourceAlpha,
        destinationColorFactor: MaterialBlendFactor.one,
      );
      const customB = MaterialBlendState(
        colorOperation: MaterialBlendOperation.subtract,
        sourceColorFactor: MaterialBlendFactor.sourceAlpha,
        destinationColorFactor: MaterialBlendFactor.one,
      );
      expect(customA, equals(customB));
      expect(customA.hashCode, equals(customB.hashCode));
      expect(customA, isNot(equals(MaterialBlendState.subtract)));

      final mat = UnlitMaterial();
      expect(mat.blendState, isNull);
      mat.blendState = MaterialBlendState.multiply;
      expect(mat.blendState, MaterialBlendState.multiply);
    });
  });

  group('.fmat blending modes and blend_equation', () {
    test('parses multiply, subtract, min, max and resolves blend states', () {
      for (final mode in ['multiply', 'subtract', 'min', 'max']) {
        final src =
            '''
material {
  name: "Blend_$mode",
  shading_model: unlit,
  blending: $mode,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.5, 0.25, 0.75, 0.8);
  }
}
''';
        final compiled = compileFmat(src, fileName: 'blend_$mode.fmat');
        expect(compiled.sidecar['blending'], mode);
        expect(compiled.sidecar.containsKey('blend_equation'), isFalse);

        final resolved = resolveDeclaredBlendState(
          compiled.material.blending,
          compiled.sidecar['blend_equation'],
        );
        expect(resolved, isNotNull);
      }

      expect(resolveDeclaredBlendState(FmatBlending.opaque, null), isNull);
      expect(resolveDeclaredBlendState(FmatBlending.alpha, null), isNull);
      expect(resolveDeclaredBlendState(FmatBlending.additive, null), isNull);
      expect(
        resolveDeclaredBlendState(FmatBlending.multiply, null),
        MaterialBlendState.multiply,
      );
      expect(
        resolveDeclaredBlendState(FmatBlending.subtract, null),
        MaterialBlendState.subtract,
      );
      expect(
        resolveDeclaredBlendState(FmatBlending.min, null),
        MaterialBlendState.min,
      );
      expect(
        resolveDeclaredBlendState(FmatBlending.max, null),
        MaterialBlendState.max,
      );
    });

    test('parses explicit blend_equation and serializes into sidecar', () {
      const src = '''
material {
  name: "CustomBlendEq",
  shading_model: unlit,
  blending: alpha,
  blend_equation: {
    color_op: reverse_subtract,
    alpha_op: max,
    src_color: src_alpha,
    dst_color: one,
    src_alpha: one,
    dst_alpha: one,
  },
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.4, 0.6, 0.8, 0.5);
  }
}
''';
      final compiled = compileFmat(src, fileName: 'custom_blend.fmat');
      final eq = compiled.sidecar['blend_equation'] as Map<String, Object?>?;
      expect(eq, isNotNull);
      expect(eq!['color_op'], 'reverse_subtract');
      expect(eq['alpha_op'], 'max');
      expect(eq['src_color'], 'src_alpha');
      expect(eq['dst_color'], 'one');

      final resolved = resolveDeclaredBlendState(
        compiled.material.blending,
        eq,
      );
      expect(
        resolved,
        const MaterialBlendState(
          colorOperation: MaterialBlendOperation.reverseSubtract,
          alphaOperation: MaterialBlendOperation.max,
          sourceColorFactor: MaterialBlendFactor.sourceAlpha,
          destinationColorFactor: MaterialBlendFactor.one,
          sourceAlphaFactor: MaterialBlendFactor.one,
          destinationAlphaFactor: MaterialBlendFactor.one,
        ),
      );
    });

    test('rejects blend_equation on opaque materials and invalid tokens', () {
      const opaqueWithEq = '''
material {
  name: "InvalidOpaqueBlend",
  shading_model: unlit,
  blending: opaque,
  blend_equation: { color_op: min },
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
  }
}
''';
      expect(
        () => compileFmat(opaqueWithEq, fileName: 'bad_opaque.fmat'),
        throwsA(isA<FmatException>()),
      );

      const badOp = '''
material {
  name: "InvalidOp",
  shading_model: unlit,
  blending: alpha,
  blend_equation: { color_op: xor },
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
  }
}
''';
      expect(
        () => compileFmat(badOp, fileName: 'bad_op.fmat'),
        throwsA(isA<FmatException>()),
      );

      const badKey = '''
material {
  name: "InvalidKey",
  shading_model: unlit,
  blending: alpha,
  blend_equation: { bogus: add },
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
  }
}
''';
      expect(
        () => compileFmat(badKey, fileName: 'bad_key.fmat'),
        throwsA(isA<FmatException>()),
      );
    });

    test(
      'emitted GLSL for extended blend modes compiles across Metal, Vulkan, and GLES3',
      () {
        final impellerc = _findImpellerc();
        if (impellerc == null) {
          markTestSkipped('impellerc binary not found in Flutter SDK');
          return;
        }
        final tempDir = Directory.systemTemp.createTempSync('blend_fmat_test_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final shaderIncludeDir = Directory('shaders').absolute.path;
        final impellerShaderLib = '${File(impellerc).parent.path}/shader_lib';
        final includeArgs = [
          '--include=$shaderIncludeDir',
          if (Directory(impellerShaderLib).existsSync())
            '--include=$impellerShaderLib',
        ];
        final targets = [
          ['--metal-desktop'],
          ['--vulkan'],
          ['--opengl-es', '--gles-language-version=300'],
        ];

        for (final mode in ['multiply', 'subtract', 'min', 'max']) {
          final src =
              '''
material {
  name: "Compile_$mode",
  shading_model: unlit,
  blending: $mode,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.3, 0.6, 0.9, 0.75);
  }
}
''';
          final compiled = compileFmat(src, fileName: 'compile_$mode.fmat');
          final fragPath = '${tempDir.path}/compile_$mode.frag';
          File(fragPath).writeAsStringSync(compiled.glsl);
          for (final target in targets) {
            final result = Process.runSync(impellerc, [
              ...target,
              '--input=$fragPath',
              '--input-type=frag',
              '--sl=${tempDir.path}/${mode}_${target.first}.sl',
              '--spirv=${tempDir.path}/${mode}_${target.first}.spv',
              ...includeArgs,
            ]);
            expect(
              result.exitCode,
              0,
              reason:
                  'impellerc failed for $mode (${target.join(' ')}): ${result.stderr}',
            );
          }
        }
      },
    );
  });
}
