// Covers the WGSL sidecar step the build hook runs, with a stand-in for the
// native translator: which shaders it is asked to translate, with which
// sampler mappings, and how its output is verified and recorded.
//
// ignore_for_file: implementation_imports
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene3d/src/generated_assets/shader_text.dart';
import 'package:scene3d/src/generated_assets/wgsl_sidecar.dart';
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:flutter_test/flutter_test.dart';

Uint8List _bundle({bool withVulkan = true}) {
  fb.BackendShaderObjectBuilder fragment() => fb.BackendShaderObjectBuilder(
    stage: fb.ShaderStage.kFragment,
    entrypoint: 'main',
    inputs: const [],
    uniformStructs: [
      fb.ShaderUniformStructObjectBuilder(
        name: 'FragInfo',
        $set: 0,
        binding: 64,
        sizeInBytes: 16,
        fields: const [],
      ),
    ],
    uniformTextures: [
      fb.ShaderUniformTextureObjectBuilder(
        name: 'albedo',
        $set: 0,
        binding: 65,
      ),
      fb.ShaderUniformTextureObjectBuilder(
        name: 'normals',
        $set: 0,
        binding: 66,
      ),
    ],
    shader: const [3, 2, 35, 7],
  );
  return fb.ShaderBundleObjectBuilder(
    shaders: [
      fb.ShaderObjectBuilder(
        name: 'Lit',
        openglEs: fragment(),
        vulkan: withVulkan ? fragment() : null,
      ),
    ],
    formatVersion: 2,
  ).toBytes();
}

const _goodWgsl = '''
@group(0u) @binding(64u) var<uniform> v : S;
@group(0u) @binding(65u) var v_1 : texture_2d<f32>;
@group(0u) @binding(193u) var v_2 : sampler;
@group(0u) @binding(66u) var v_3 : texture_2d<f32>;
@group(0u) @binding(194u) var v_4 : sampler;

@fragment
fn main() -> @location(0) vec4<f32> {
  return vec4<f32>();
}
''';

final class _FakeTranslator implements WgslBatchTranslator {
  _FakeTranslator(this.wgsl);

  final String wgsl;
  final List<WgslTranslationJob> jobs = [];

  @override
  String get revision => 'fake 1';

  @override
  Future<Map<String, String>> translateAll(
    List<WgslTranslationJob> jobs,
  ) async {
    this.jobs.addAll(jobs);
    return {for (final job in jobs) job.name: wgsl};
  }
}

void main() {
  test('translates the Vulkan entry with samplers mapped 128 up', () async {
    final translator = _FakeTranslator(_goodWgsl);
    final json = await buildWgslSidecar(
      _bundle(),
      translator,
      shippedBundleHash: 'abc',
    );
    final job = translator.jobs.single;
    expect(job.name, 'Lit');
    expect(job.spirv, [3, 2, 35, 7]);
    expect(job.samplerBindings, {65: 193, 66: 194});

    final sidecar = jsonDecode(json) as Map<String, Object?>;
    expect(sidecar['format'], kWgslSidecarFormat);
    expect(sidecar['bundle'], 'abc');
    expect(sidecar['translator'], 'fake 1, $kSpirvPreprocessing');
    final lit = (sidecar['shaders'] as Map)['Lit'] as Map;
    expect(lit['stage'], 'fragment');
    // Shipped without its blank lines and indentation.
    expect(lit['wgsl'], stripShaderText(_goodWgsl));
    expect(lit['entryPoint'], 'main');
    expect(lit['uniforms'], [
      {
        'name': 'FragInfo',
        'group': 0,
        'binding': 64,
        'size': 16,
        'fields': <Object?>[],
      },
    ]);
    expect(lit['textures'], [
      {'name': 'albedo', 'group': 0, 'binding': 65, 'sampler': 193},
      {'name': 'normals', 'group': 0, 'binding': 66, 'sampler': 194},
    ]);
    expect(lit['inputs'], <Object?>[]);
  });

  test('records a compute shader\'s storage buffers and workgroup', () async {
    const wgsl = '''
@group(0u) @binding(2u) var<uniform> v : Params;
@group(0u) @binding(1u) var<storage, read_write> v_1 : Output;
@group(0u) @binding(0u) var<storage, read> v_2 : Input;

@compute @workgroup_size(4u, 1u, 1u)
fn main() {}
''';
    fb.BackendShaderObjectBuilder compute() => fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kCompute,
      entrypoint: 'main',
      uniformStructs: [
        fb.ShaderUniformStructObjectBuilder(
          name: 'Params',
          $set: 0,
          binding: 2,
          sizeInBytes: 8,
          fields: const [],
        ),
      ],
      storageBuffers: [
        fb.ShaderStorageBufferObjectBuilder(
          name: 'Input',
          binding: 0,
          access: fb.ShaderResourceAccess.kReadOnly,
          sizeInBytes: 0,
          runtimeArrayStride: 4,
        ),
        fb.ShaderStorageBufferObjectBuilder(
          name: 'Output',
          binding: 1,
          access: fb.ShaderResourceAccess.kWriteOnly,
          sizeInBytes: 16,
          runtimeArrayStride: 0,
        ),
      ],
      workgroupSize: fb.WorkgroupSizeObjectBuilder(x: 4, y: 1, z: 1),
      shader: const [3, 2, 35, 7],
    );
    final bundle = fb.ShaderBundleObjectBuilder(
      shaders: [fb.ShaderObjectBuilder(name: 'Scale', vulkan: compute())],
      formatVersion: 3,
    ).toBytes();
    final json = await buildWgslSidecar(
      bundle,
      _FakeTranslator(wgsl),
      shippedBundleHash: 'abc',
    );
    final scale = ((jsonDecode(json) as Map)['shaders'] as Map)['Scale'] as Map;
    expect(scale['stage'], 'compute');
    expect(scale['workgroupSize'], [4, 1, 1]);
    expect(scale['storageBuffers'], [
      {
        'name': 'Input',
        'group': 0,
        'binding': 0,
        'size': 0,
        'stride': 4,
        'access': 'read',
      },
      {
        'name': 'Output',
        'group': 0,
        'binding': 1,
        'size': 16,
        'stride': 0,
        'access': 'read_write',
      },
    ]);
  });

  test('records storage buffers declared by render-stage shaders', () async {
    const wgsl = '''
@group(0u) @binding(5u) var<storage, read> v : Particles;

@vertex
fn main() -> @builtin(position) vec4<f32> { return vec4<f32>(0.0); }
''';
    final vertex = fb.BackendShaderObjectBuilder(
      stage: fb.ShaderStage.kVertex,
      entrypoint: 'main',
      storageBuffers: [
        fb.ShaderStorageBufferObjectBuilder(
          name: 'Particles',
          binding: 5,
          access: fb.ShaderResourceAccess.kReadOnly,
          sizeInBytes: 0,
          runtimeArrayStride: 16,
        ),
      ],
      shader: const [3, 2, 35, 7],
    );
    final bundle = fb.ShaderBundleObjectBuilder(
      shaders: [fb.ShaderObjectBuilder(name: 'DustVertex', vulkan: vertex)],
      formatVersion: 3,
    ).toBytes();
    final json = await buildWgslSidecar(
      bundle,
      _FakeTranslator(wgsl),
      shippedBundleHash: 'abc',
    );
    final dust =
        ((jsonDecode(json) as Map)['shaders'] as Map)['DustVertex'] as Map;
    expect(dust['stage'], 'vertex');
    expect(dust.containsKey('workgroupSize'), isFalse);
    expect(dust['storageBuffers'], [
      {
        'name': 'Particles',
        'group': 0,
        'binding': 5,
        'size': 0,
        'stride': 16,
        'access': 'read',
      },
    ]);
  });

  test('fails naming the shader when Tint moves a binding', () async {
    final moved = _goodWgsl.replaceFirst('194u', '67u');
    expect(
      buildWgslSidecar(
        _bundle(),
        _FakeTranslator(moved),
        shippedBundleHash: 'abc',
      ),
      throwsA(
        isA<WgslSidecarException>().having(
          (e) => e.message,
          'message',
          contains('Lit'),
        ),
      ),
    );
  });

  test('records the entry point the WGSL names', () async {
    final json = await buildWgslSidecar(
      _bundle(),
      _FakeTranslator(_goodWgsl.replaceFirst('fn main', 'fn custom')),
      shippedBundleHash: 'abc',
    );
    final shaders = (jsonDecode(json) as Map<String, Object?>)['shaders'];
    expect(((shaders as Map)['Lit'] as Map)['entryPoint'], 'custom');
  });

  test('fails naming the shader when the WGSL has no entry point', () async {
    expect(
      buildWgslSidecar(
        _bundle(),
        _FakeTranslator(_goodWgsl.replaceFirst('@fragment', '@vertex')),
        shippedBundleHash: 'abc',
      ),
      throwsA(
        isA<WgslSidecarException>().having(
          (e) => e.message,
          'message',
          allOf(contains('Lit'), contains('@fragment')),
        ),
      ),
    );
  });

  test('reads entry points across attributes and line breaks', () {
    expect(wgslEntryPoint('@vertex\nfn vs_main(', 'vertex'), 'vs_main');
    expect(
      wgslEntryPoint('@compute @workgroup_size(8, 8)\nfn c(', 'compute'),
      'c',
    );
    expect(wgslEntryPoint('@fragment\nfn f(', 'vertex'), isNull);
  });

  test('refuses a bundle already trimmed of its SPIR-V', () async {
    expect(
      buildWgslSidecar(
        _bundle(withVulkan: false),
        _FakeTranslator(_goodWgsl),
        shippedBundleHash: 'abc',
      ),
      throwsA(isA<WgslSidecarException>()),
    );
  });

  group('a bundle older than storage reflection', () {
    // A compute shader using a storage buffer, as impellerc reflects it before
    // and after format 3. [trimmed] keeps only the GLES entry, as a web build
    // ships it.
    Uint8List computeBundle(int format, {bool trimmed = false}) {
      fb.BackendShaderObjectBuilder compute() => fb.BackendShaderObjectBuilder(
        stage: fb.ShaderStage.kCompute,
        entrypoint: 'main',
        storageBuffers: format < 3
            ? null
            : [
                fb.ShaderStorageBufferObjectBuilder(
                  name: 'Output',
                  binding: 0,
                  access: fb.ShaderResourceAccess.kWriteOnly,
                  sizeInBytes: 0,
                  runtimeArrayStride: 4,
                ),
              ],
        shader: const [3, 2, 35, 7],
      );
      return fb.ShaderBundleObjectBuilder(
        shaders: [
          fb.ShaderObjectBuilder(
            name: 'Fill',
            openglEs: compute(),
            vulkan: trimmed ? null : compute(),
          ),
        ],
        formatVersion: format,
      ).toBytes();
    }

    test('has compute shaders it cannot describe', () {
      expect(bundleComputeUnreflected(computeBundle(2)), isTrue);
      expect(bundleComputeUnreflected(computeBundle(2, trimmed: true)), isTrue);
      expect(bundleComputeUnreflected(computeBundle(3)), isFalse);
      expect(
        bundleComputeUnreflected(_bundle()),
        isFalse,
        reason: 'a bundle without compute shaders needs no storage reflection',
      );
    });

    test('still fails a sidecar built from it', () async {
      const wgsl = '''
@group(0u) @binding(0u) var<storage, read_write> v : Output;

@compute @workgroup_size(4u, 1u, 1u)
fn main() {}
''';
      expect(
        buildWgslSidecar(
          computeBundle(2),
          _FakeTranslator(wgsl),
          shippedBundleHash: 'abc',
        ),
        throwsA(
          isA<WgslSidecarException>().having(
            (e) => e.message,
            'message',
            allOf(contains('Fill'), contains('not reflected')),
          ),
        ),
      );
      final json = await buildWgslSidecar(
        computeBundle(3),
        _FakeTranslator(wgsl),
        shippedBundleHash: 'abc',
      );
      expect(((jsonDecode(json) as Map)['shaders'] as Map).keys, ['Fill']);
    });
  });

  test('the sidecar sits next to its bundle', () {
    expect(
      wgslSidecarPathFor('/out/base.shaderbundle'),
      '/out/base.shaderbundle.wgsl.json',
    );
  });
}
