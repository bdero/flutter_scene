// A shader bundle split into the part every app loads and chunks fetched on
// first use.
@TestOn('vm')
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/fmat/target_shader_bundle.dart';
import 'package:scene_3d/src/shader_chunks.dart';
import 'package:scene_core/src/gpu/shared/sidecar_hash.dart';
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;

fb.ShaderObjectBuilder _shader(String name, int byte) => fb.ShaderObjectBuilder(
  name: name,
  openglEs: fb.BackendShaderObjectBuilder(
    stage: fb.ShaderStage.kFragment,
    entrypoint: 'main',
    shader: List<int>.filled(32, byte),
  ),
);

List<String> _names(List<int> bytes) => [
  for (final shader in fb.ShaderBundle(bytes).shaders!) shader.name!,
];

void main() {
  final bundle = fb.ShaderBundleObjectBuilder(
    formatVersion: fb.ShaderBundleFormatVersion.kVersion.value,
    shaders: [
      _shader('UnskinnedVertex', 1),
      _shader('StandardCubeFragment', 2),
      _shader('StandardLeanCubeFragment', 3),
      _shader('FxaaFragment', 4),
      _shader('SmaaEdgesFragment', 5),
      _shader('SmaaBlendFragment', 6),
      _shader('ResolvePlainFragment', 7),
      _shader('ResolveFragment', 8),
    ],
  ).toBytes('IPSB');
  final sidecar = jsonEncode({
    'format': 2,
    'translator': 'test',
    'bundle': sidecarBundleHash(bundle),
    'shaders': {
      for (final name in _names(bundle)) name: {'wgsl': '// $name'},
    },
  });

  test('every entry lands in exactly one part', () {
    final split = splitShaderBundle(
      bundle,
      null,
      (entry) => engineShaderChunkOf('base', entry),
    );
    expect(_names(split.core), ['UnskinnedVertex', 'ResolvePlainFragment']);
    expect(split.coreWgsl, isNull);
    expect(split.chunks.keys, {
      'StandardCubeFragment',
      'StandardLeanCubeFragment',
      ShaderChunk.fxaa,
      ShaderChunk.smaa,
      ShaderChunk.resolveEffects,
    });
    expect(_names(split.chunks[ShaderChunk.smaa]!.bundle), [
      'SmaaEdgesFragment',
      'SmaaBlendFragment',
    ]);
    // The source survives the copy.
    final lean = fb.ShaderBundle(
      split.chunks['StandardLeanCubeFragment']!.bundle,
    ).shaders!.single;
    expect(lean.openglEs!.shader, everyElement(3));
  });

  test('a sidecar is split the same way and names its own bundle', () {
    final split = splitShaderBundle(
      bundle,
      sidecar,
      (entry) => engineShaderChunkOf('base', entry),
    );
    final core = jsonDecode(split.coreWgsl!) as Map;
    expect((core['shaders'] as Map).keys, [
      'UnskinnedVertex',
      'ResolvePlainFragment',
    ]);
    expect(core['bundle'], sidecarBundleHash(split.core));
    expect(core['translator'], 'test');
    final smaa = split.chunks[ShaderChunk.smaa]!;
    final smaaSidecar = jsonDecode(smaa.wgsl!) as Map;
    expect((smaaSidecar['shaders'] as Map).keys, [
      'SmaaEdgesFragment',
      'SmaaBlendFragment',
    ]);
    expect(smaaSidecar['bundle'], sidecarBundleHash(smaa.bundle));
  });

  test('a physical variant shares a chunk with its twins', () {
    for (final entry in [
      'PhysicalOpaque',
      'PhysicalOpaqueShadow',
      'PhysicalOpaqueCube',
      'PhysicalOpaqueShadowCube',
      'PhysicalOpaqueShadowCubeDebugViews',
    ]) {
      expect(engineShaderChunkOf('physical', entry), 'PhysicalOpaque');
    }
    expect(
      engineShaderChunkOf('physical', 'PhysicalOpaqueLightmapShadow'),
      'PhysicalOpaqueLightmap',
    );
    expect(
      engineShaderChunkOf('physical', 'PhysicalTransmissionCube'),
      'PhysicalTransmission',
    );
    // The shadow catcher loads with the bundle.
    expect(engineShaderChunkOf('physical', 'ShadowCatcherShadow'), isNull);
  });

  test('other bundles are not split', () {
    expect(isChunkedEngineBundle('canvas'), isFalse);
    expect(engineShaderChunkOf('canvas', 'StandardTextFragment'), isNull);
  });
}
