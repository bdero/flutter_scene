@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/build_engine_assets.dart'
    show wrapEngineManifest;
// ignore: implementation_imports
import 'package:scene_world_3d/src/geometry/geometry.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/debug_view.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/resolve_info.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

const _litFmat = '''
material {
  name: "Probe",
  shading_model: lit,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.roughness = 0.25;
    material.debug = vec3(GetUV0(), 0.0);
    PrepareMaterial(material);
  }
}
''';

const _unlitFmat = '''
material {
  name: "Flat",
  shading_model: unlit,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0, 0.5, 0.0, 1.0);
  }
}
''';

void main() {
  group('SurfaceDebugChannel', () {
    test('ids and shader ids are unique', () {
      final ids = SurfaceDebugChannel.values.map((c) => c.id).toSet();
      final shaderIds = SurfaceDebugChannel.values.map((c) => c.shaderId);
      expect(ids.length, SurfaceDebugChannel.values.length);
      expect(shaderIds.toSet().length, SurfaceDebugChannel.values.length);
      expect(
        SurfaceDebugChannel.byId('roughness'),
        SurfaceDebugChannel.roughness,
      );
      expect(SurfaceDebugChannel.byId('nope'), isNull);
    });

    test('shader ids match the GLSL defines', () {
      // The include is the source of truth for the shader; the enum must
      // agree with every DEBUG_CHANNEL_* it declares.
      final glsl = _readShader('material_debug.glsl');
      final defines = RegExp(r'#define DEBUG_CHANNEL_([A-Z0-9_]+) (\d+)\.0');
      final declared = <String, int>{
        for (final m in defines.allMatches(glsl))
          m.group(1)!: int.parse(m.group(2)!),
      };
      expect(declared, isNotEmpty);
      for (final channel in SurfaceDebugChannel.values) {
        if (channel == SurfaceDebugChannel.none) continue;
        final key = channel.id.toUpperCase();
        expect(
          declared[key],
          channel.shaderId,
          reason: '${channel.id} disagrees with material_debug.glsl',
        );
      }
      expect(declared.length, SurfaceDebugChannel.values.length - 1);
    });
  });

  group('DebugView', () {
    test('defaults the range to the channel and compares by value', () {
      const view = DebugView(channel: SurfaceDebugChannel.worldPosition);
      expect(view.rangeMin, -10.0);
      expect(view.rangeMax, 10.0);
      expect(view.isActive, isTrue);
      expect(DebugView.none.isActive, isFalse);
      expect(
        view.copyWith(gain: 2.0),
        const DebugView(channel: SurfaceDebugChannel.worldPosition, gain: 2.0),
      );
      expect(view.copyWith(rangeMax: 1.0).rangeMax, 1.0);
    });

    test('the registry lists every channel and accepts custom entries', () {
      final ids = DebugViewRegistry.entries.map((e) => e.id).toList();
      for (final channel in SurfaceDebugChannel.values) {
        expect(ids, contains(channel.id));
      }
      DebugViewRegistry.register(
        const DebugViewEntry(
          id: 'roughness_x4',
          label: 'Roughness x4',
          group: SurfaceDebugGroup.surface,
          view: DebugView(channel: SurfaceDebugChannel.roughness, gain: 4.0),
        ),
      );
      expect(DebugViewRegistry.byId('roughness_x4')?.view.gain, 4.0);
      expect(DebugViewRegistry.unregister('roughness_x4'), isTrue);
      expect(DebugViewRegistry.unregister('roughness'), isFalse);
      expect(DebugViewRegistry.byId('roughness_x4'), isNull);
    });
  });

  group('DebugViewFrame', () {
    test('splits against the lit image only when nothing is left of it', () {
      DebugViewFrame frame(double split, DebugView? left) => DebugViewFrame(
        sceneView: const DebugView(channel: SurfaceDebugChannel.worldNormal),
        splitPixels: split,
        splitView: left,
        hasNodeOverrides: false,
        overlays: const {},
        wireframeColor: Vector4(1, 1, 1, 1),
      );
      expect(frame(-1, null).splitsAgainstLit, isFalse);
      expect(frame(256, null).splitsAgainstLit, isTrue);
      expect(frame(256, DebugView.none).splitsAgainstLit, isTrue);
      expect(
        frame(
          256,
          const DebugView(channel: SurfaceDebugChannel.uv0),
        ).splitsAgainstLit,
        isFalse,
      );
    });

    test('packs the block the shader reads', () {
      final frame = DebugViewFrame(
        sceneView: const DebugView(
          channel: SurfaceDebugChannel.metallic,
          gain: 1.5,
          rangeMin: 0.2,
          rangeMax: 0.8,
          rangePolicy: DebugRangePolicy.cycle,
        ),
        splitPixels: 256.0,
        hasNodeOverrides: false,
        overlays: const {},
        wireframeColor: Vector4(1, 1, 1, 1),
      );
      final out = Float32List(DebugViewFrame.floatCount);
      frame.pack(out, frame.sceneView, objectSeed: 0x1234A, materialSeed: 7);
      expect(out[0], SurfaceDebugChannel.metallic.shaderId.toDouble());
      expect(out[1], 256.0);
      expect(out[2], 1.5);
      expect(out[3], DebugRangePolicy.cycle.index.toDouble());
      expect(out[4], closeTo(0.2, 1e-6));
      expect(out[5], closeTo(0.8, 1e-6));
      expect(out[6], (0x1234A & 0xFFFF).toDouble());
      expect(out[7], 7.0);
      // No split view: the left side is the lit result.
      expect(out[8], 0.0);
      expect(DebugViewFrame.inactive[0], 0.0);
    });

    test('packs the view left of a split between two views', () {
      DebugViewFrame frame(double split) => DebugViewFrame(
        sceneView: const DebugView(channel: SurfaceDebugChannel.baseColor),
        splitPixels: split,
        splitView: const DebugView(
          channel: SurfaceDebugChannel.roughness,
          gain: 2,
          rangeMin: 0.1,
          rangeMax: 0.9,
        ),
        hasNodeOverrides: false,
        overlays: const {},
        wireframeColor: Vector4(1, 1, 1, 1),
      );
      final out = Float32List(DebugViewFrame.floatCount);
      final split = frame(300);
      split.pack(out, split.sceneView, objectSeed: 0, materialSeed: 0);
      expect(out[0], SurfaceDebugChannel.baseColor.shaderId.toDouble());
      expect(out[8], SurfaceDebugChannel.roughness.shaderId.toDouble());
      expect(out[9], 2.0);
      expect(out[10], closeTo(0.1, 1e-6));
      expect(out[11], closeTo(0.9, 1e-6));
      // Without a split the second view has nowhere to show.
      final whole = frame(-1);
      whole.pack(out, whole.sceneView, objectSeed: 0, materialSeed: 0);
      expect(out[8], 0.0);
    });

    test('a node override wins over the scene view', () {
      final frame = DebugViewFrame(
        sceneView: const DebugView(channel: SurfaceDebugChannel.uv0),
        splitPixels: -1.0,
        hasNodeOverrides: true,
        overlays: const {},
        wireframeColor: Vector4(1, 1, 1, 1),
      );
      expect(frame.effectiveView(null).channel, SurfaceDebugChannel.uv0);
      expect(frame.effectiveView(DebugView.none).isActive, isFalse);
      expect(
        frame
            .effectiveView(
              const DebugView(channel: SurfaceDebugChannel.roughness),
            )
            .channel,
        SurfaceDebugChannel.roughness,
      );
    });
  });

  group('SceneDebugSettings', () {
    test('split overlays count only while a split is set', () {
      final debug = SceneDebugSettings()
        ..splitOverlays.add(DebugOverlay.wireframe);
      expect(debug.isActive, isFalse);
      debug.split = 0.5;
      expect(debug.isActive, isTrue);
    });
  });

  group('Node.debugView', () {
    test('counts overrides and resolves up the ancestry', () {
      final before = Node.debugViewOverrideCount;
      final root = Node();
      final middle = Node();
      final leaf = Node();
      root.add(middle);
      middle.add(leaf);
      expect(leaf.effectiveDebugView, isNull);

      root.debugView = const DebugView(channel: SurfaceDebugChannel.uv1);
      expect(Node.debugViewOverrideCount, before + 1);
      expect(leaf.effectiveDebugView?.channel, SurfaceDebugChannel.uv1);

      middle.debugView = DebugView.none;
      expect(Node.debugViewOverrideCount, before + 2);
      expect(leaf.effectiveDebugView, DebugView.none);

      // Replacing a set view keeps the count; clearing it drops it.
      middle.debugView = const DebugView(channel: SurfaceDebugChannel.tangent);
      expect(Node.debugViewOverrideCount, before + 2);
      middle.debugView = null;
      root.debugView = null;
      expect(Node.debugViewOverrideCount, before);
      expect(leaf.effectiveDebugView, isNull);
    });
  });

  group('debugEdgeIndices', () {
    test('deduplicates shared edges and skips degenerate triangles', () {
      // Two triangles sharing the edge 1-2, plus a degenerate one.
      final indices = Uint16List.fromList([0, 1, 2, 2, 1, 3, 3, 3, 0]);
      final edges = debugEdgeIndices(
        ByteData.sublistView(indices),
        gpu.IndexType.int16,
        indices.length,
        4,
      );
      expect(edges.type, gpu.IndexType.int16);
      expect(edges.count, 10);
      final pairs = <String>{};
      final view = Uint16List.sublistView(edges.bytes);
      for (var i = 0; i < view.length; i += 2) {
        pairs.add('${view[i]}-${view[i + 1]}');
      }
      expect(pairs, {'0-1', '1-2', '0-2', '2-3', '1-3'});
    });

    test('non-indexed lists and wide meshes', () {
      final edges = debugEdgeIndices(null, gpu.IndexType.int16, 0, 6);
      expect(edges.count, 12);
      final wide = debugEdgeIndices(
        ByteData.sublistView(Uint32List.fromList([0, 70000, 70001])),
        gpu.IndexType.int32,
        3,
        70002,
      );
      expect(wide.type, gpu.IndexType.int32);
      expect(wide.count, 6);
      expect(Uint32List.sublistView(wide.bytes), [
        0,
        70000,
        70000,
        70001,
        0,
        70001,
      ]);
    });
  });

  group('resolve info', () {
    test('carries the debug bypass and split', () {
      final info = packResolveInfo(
        exposure: 1.0,
        toneMappingMode: ToneMappingMode.pbrNeutral,
        flipY: false,
        time: 0.0,
        settings: PostProcessSettings()..bloom.enabled = true,
        debugViewActive: true,
        debugViewSplit: 0.5,
        bloomEnabled: false,
      );
      expect(info[36], 0.0);
      expect(info[38], 1.0);
      expect(info[39], 0.5);
    });
  });

  group('debug_views build option', () {
    test('both builds of material_debug.glsl define the same functions', () {
      final source = _readShader('material_debug.glsl');
      final split = source.indexOf('#else  // FLUTTER_SCENE_DEBUG_VIEWS');
      expect(split, greaterThan(0));
      final compiledIn = source.substring(0, split);
      final compiledOut = source.substring(split);
      for (final name in [
        'DebugViewMode',
        'DebugViewSplit',
        'DebugSurfaceOutput',
        'DebugSurfaceOutputLeft',
        'DebugViewNeedsShaded',
        'DebugViewOutput',
      ]) {
        final declaration = RegExp('\\b$name\\(');
        expect(compiledIn, contains(declaration), reason: name);
        expect(compiledOut, contains(declaration), reason: name);
      }
      expect(compiledOut, isNot(contains('DebugViewInfo {')));
    });

    test('a material compiles the views into its shaded entries only', () {
      final compiled = compileFmat(_litFmat, fileName: 'probe.fmat');
      final plain = emitFragmentShaderVariants(
        compiled,
        generateShadowVariant: true,
      );
      expect(
        plain.values.where(
          (glsl) => glsl.contains('FLUTTER_SCENE_DEBUG_VIEWS'),
        ),
        isEmpty,
      );
      final withViews = emitFragmentShaderVariants(
        compiled,
        generateShadowVariant: true,
        debugViews: true,
      );
      expect(withViews.keys, plain.keys);
      for (final MapEntry(:key, :value) in withViews.entries) {
        expect(
          value.contains('#define FLUTTER_SCENE_DEBUG_VIEWS'),
          !key.contains('Depth'),
          reason: key,
        );
      }
    });

    test('the engine bundle twins the entries that draw the views', () {
      final root = Directory.systemTemp.createTempSync('debug_views_wrap_');
      addTearDown(() => root.deleteSync(recursive: true));
      final shaders = Directory('${root.path}/shaders')..createSync();
      final wrappers = Directory('${root.path}/wrappers')..createSync();
      void source(String name, String text) =>
          File('${shaders.path}/$name').writeAsStringSync(text);
      // The hook reaches the standard shader through a nested include, and the
      // sky only mentions it in a comment.
      source('lit.frag', '#include "surface.glsl"\nvoid main() {}\n');
      source('surface.glsl', '#include <material_debug.glsl>\n');
      source('material_debug.glsl', '');
      source('sky.frag', '// No material_debug.glsl here.\nvoid main() {}\n');
      source('mesh.vert', '#include <material_debug.glsl>\nvoid main() {}\n');

      final wrapped = wrapEngineManifest(
        {
          'StandardFragment': {'type': 'fragment', 'file': 'shaders/lit.frag'},
          'SkyFragment': {'type': 'fragment', 'file': 'shaders/sky.frag'},
          'UnskinnedVertex': {'type': 'vertex', 'file': 'shaders/mesh.vert'},
        },
        wrappers.uri,
        shaders.uri,
        debugViews: true,
      );
      String file(String key) => (wrapped[key] as Map)['file'] as String;
      String wrapper(String key) =>
          File.fromUri(wrappers.uri.resolve(file(key))).readAsStringSync();

      expect(wrapped.keys, {
        'StandardFragment',
        'StandardFragmentDebugViews',
        'SkyFragment',
        'UnskinnedVertex',
      });
      // A wrapper named like its original would include itself.
      expect(file('StandardFragment'), isNot('lit.frag'));
      expect(wrapper('StandardFragment'), '#include <lit.frag>\n');
      expect(
        wrapper('StandardFragmentDebugViews'),
        '#define FLUTTER_SCENE_DEBUG_VIEWS\n#include <lit.frag>\n',
      );
      expect(wrapper('SkyFragment'), '#include <sky.frag>\n');
      expect(wrapper('UnskinnedVertex'), '#include <mesh.vert>\n');
    });
  });

  group('fmat emitter', () {
    test('every material selects between the view and its shaded output', () {
      for (final source in [_litFmat, _unlitFmat]) {
        final glsl = compileFmat(source, fileName: 'probe.fmat').glsl;
        expect(glsl, contains('#include <material_debug.glsl>'));
        expect(glsl, contains('vec4 MaterialOutput(MaterialInputs material)'));
        expect(glsl, contains('if (DebugViewNeedsShaded()) {'));
        expect(
          glsl,
          contains('frag_color = DebugViewOutput(material, shaded);'),
        );
        expect('MaterialOutput(material)'.allMatches(glsl), hasLength(1));
      }
    });

    // Each call inlines the whole lighting. A second copy crashed Apple's M3
    // and newer GPU compilers on the shadowed variants.
    // TODO(metal-fast-math): replace with an offline Metal compile for those
    // GPUs once CI can fetch the Metal toolchain.
    test('the lit output is evaluated at one call site', () {
      final glsl = compileFmat(_litFmat, fileName: 'probe.fmat').glsl;
      expect('MaterialOutput(material)'.allMatches(glsl), hasLength(1));
      final standard = _readShader('flutter_scene_standard.frag');
      expect('EvaluateLighting(material)'.allMatches(standard), hasLength(1));
    });

    // Each call also inlines the whole debug view. Four copies made the
    // standard shader's link take twice as long under ANGLE's D3D11 backend.
    test('the debug view is evaluated at one call site', () {
      for (final name in [
        'flutter_scene_standard.frag',
        'flutter_scene_unlit.frag',
      ]) {
        final source = _readShader(name);
        expect(source, isNot(contains('DebugSurfaceOutput(')), reason: name);
        expect(
          'DebugViewOutput('.allMatches(source),
          hasLength(1),
          reason: name,
        );
      }
      final glsl = compileFmat(_litFmat, fileName: 'probe.fmat').glsl;
      expect(glsl, isNot(contains('DebugSurfaceOutput(')));
      expect('DebugViewOutput('.allMatches(glsl), hasLength(1));
    });

    test('a material can write the custom channel', () {
      final glsl = compileFmat(_litFmat, fileName: 'probe.fmat').glsl;
      expect(glsl, contains('material.debug = vec3(GetUV0(), 0.0);'));
    });
  });
}

// Tests run with the package as the working directory.
String _readShader(String name) => File('shaders/$name').readAsStringSync();
