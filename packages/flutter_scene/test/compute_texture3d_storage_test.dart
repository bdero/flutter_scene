@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/shared/gpu_sample_types.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/shared/wgsl_bindings.dart';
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
  group('WGSL binding map for storage textures, atomics, and shared memory', () {
    test(
      'verifies storage buffers with atomics, workgroup vars, and storage textures',
      () {
        final map = WgslBindingMap.mapped([
          (name: 'Params', binding: 0, kind: WgslResourceKind.uniformBuffer),
          (name: 'Counters', binding: 1, kind: WgslResourceKind.storageBuffer),
          (name: 'OutTex2D', binding: 2, kind: WgslResourceKind.storageTexture),
          (name: 'OutTex3D', binding: 3, kind: WgslResourceKind.storageTexture),
          (
            name: 'InVolume',
            binding: 4,
            kind: WgslResourceKind.combinedTextureSampler,
          ),
        ]);

        const wgsl = '''
struct Params { dt: f32 };
@group(0) @binding(0) var<uniform> params : Params;
@group(0) @binding(1) var<storage, read_write> counters : array<atomic<u32>>;
@group(0) @binding(2) var out_tex_2d : texture_storage_2d<rgba16float, write>;
@group(0) @binding(3) var out_tex_3d : texture_storage_3d<rgba16float, write>;
@group(0) @binding(4) var in_volume : texture_3d<f32>;
@group(0) @binding(132) var in_volume_sampler : sampler;
var<workgroup> shared_scratch : array<u32, 64>;
@compute @workgroup_size(64, 1, 1)
fn main() {}
''';

        expect(
          () => map.verifyAgainstWgsl(wgsl, shaderName: 'AtomicStorageTest'),
          returnsNormally,
        );

        final decls = parseWgslDeclarations(wgsl);
        expect(
          decls
              .where((d) => d.kind == WgslDeclarationKind.storageTexture)
              .length,
          2,
        );
        expect(
          decls.where((d) => d.kind == WgslDeclarationKind.storage).length,
          1,
        );
        expect(
          wgslTextureShape('texture_3d<f32>')?.viewDimension,
          GpuTextureViewDimension.d3,
        );
      },
    );
  });

  group('Public compute and Texture3D API surface', () {
    test(
      'capability flags and ShaderMaterial storage buffer registry work without GPU',
      () {
        expect(gpu.supportsRenderStorageBuffers, isFalse);
        expect(gpu.supportsStorageTextures, isFalse);
        expect(Texture3D.isSupported, isA<bool>());
        expect(StorageTexture2D.isSupported, isFalse);

        final material = ShaderMaterial();
        expect(material.storageBufferNames, isEmpty);
        expect(material.vertexStorageBufferNames, isEmpty);
        expect(material.getStorageBuffer('Particles'), isNull);
      },
    );
  });

  group('.fmat sampler3D and volume3d.glsl compilation', () {
    test(
      'sampler3D .fmat and volume3d.glsl compile across Metal, Vulkan, and GLES3',
      () {
        const fmatSrc = '''
material {
  name: "VolumeSamplerTest",
  shading_model: unlit,
  parameters: [
    { name: "density_vol", type: sampler3D },
    { name: "atlas_vol", type: sampler2D },
    { name: "array_vol", type: sampler2DArray },
  ],
}

fragment {
  #include <volume3d.glsl>

  void Surface(inout MaterialInputs material) {
    vec3 uvw = vec3(GetUV0(), 0.5);
    vec4 a = texture(density_vol, uvw);
    vec4 b = SampleVolume2DArray(array_vol, uvw, 8.0);
    vec4 c = SampleVolumeAtlas(atlas_vol, uvw, 16.0, 4.0, 4.0);
    material.base_color = vec4((a.rgb + b.rgb + c.rgb) * 0.33, 1.0);
  }
}
''';
        final compiled = compileFmat(fmatSrc, fileName: 'volume_sampler.fmat');
        expect(
          compiled.material.parameters.any(
            (p) => p.name == 'density_vol' && p.type == FmatType.sampler3d,
          ),
          isTrue,
        );

        final impellerc = _findImpellerc();
        if (impellerc == null) {
          markTestSkipped('impellerc binary not found in Flutter SDK');
          return;
        }
        final tempDir = Directory.systemTemp.createTempSync('wave3_vol_test_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final shaderIncludeDir = Directory('shaders').absolute.path;
        final impellerShaderLib = '${File(impellerc).parent.path}/shader_lib';
        final includeArgs = [
          '--include=$shaderIncludeDir',
          if (Directory(impellerShaderLib).existsSync())
            '--include=$impellerShaderLib',
        ];
        final fragPath = '${tempDir.path}/volume_sampler.frag';
        File(fragPath).writeAsStringSync(compiled.glsl);

        final targets = [
          ['--metal-desktop'],
          ['--vulkan'],
          ['--opengl-es', '--gles-language-version=300'],
        ];
        for (final target in targets) {
          final result = Process.runSync(impellerc, [
            ...target,
            '--input=$fragPath',
            '--input-type=frag',
            '--sl=${tempDir.path}/vol_${target.first}.sl',
            '--spirv=${tempDir.path}/vol_${target.first}.spv',
            ...includeArgs,
          ]);
          expect(
            result.exitCode,
            0,
            reason: 'impellerc failed (${target.join(' ')}): ${result.stderr}',
          );
        }
      },
    );
  });
}
