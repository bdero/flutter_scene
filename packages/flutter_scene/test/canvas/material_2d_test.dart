import 'dart:typed_data';

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector2, Vector4;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_3d/src/canvas/quad_records.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/material/material.dart'
    show
        MaterialMutationListener,
        addMaterialMutationListener,
        removeMaterialMutationListener;
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/material/material_parameters.dart' as parameters;

const _dissolve = '''
material {
  name: "Dissolve",
  blending: additive,
  features: [outline],
  parameters: [
    { name: "noise_map", type: sampler2D },
    { name: "amount", type: float, default: 0.25 },
  ],
}

canvas {
  void Canvas(inout CanvasInputs canvas) {
    float n = texture(noise_map, canvas.uv).r;
    canvas.color *= step(material_params.amount, n);
    if (feature_outline) canvas.color.rgb *= 0.5;
  }
}
''';

const _quadEntries = {
  'color': 'Dissolve',
  'scene': 'DissolveScene',
  'cutout': 'DissolveCutout',
  'sceneCutout': 'DissolveSceneCutout',
  'depth': 'DissolveDepth',
  'shadow': 'DissolveShadow',
  'velocity': 'DissolveVelocity',
};

final class _FakeSlot extends gpu.UniformSlot {
  @override
  int? get sizeInBytes => 16;

  @override
  int? getMemberOffsetInBytes(String memberName) => 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeShader extends gpu.Shader {
  _FakeShader(this.entry);

  final String entry;

  @override
  gpu.UniformSlot getUniformSlot(String uniformName) => _FakeSlot();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CountingListener implements MaterialMutationListener {
  int count = 0;

  @override
  void onMaterialMutated() => count++;
}

Material2D _material({List<String> features = const []}) =>
    Material2D.withParameters(
      parameters.MaterialParameters.withLayout(
        blockName: 'MaterialParams',
        blockSizeBytes: 16,
        parameters: {
          'amount': (type: FmatType.float_, offset: 0, sourceColor: false),
          for (final (i, feature) in features.indexed)
            'fmat_feature_$feature': (
              type: FmatType.float_,
              offset: 4 + 4 * i,
              sourceColor: false,
            ),
        },
      ),
      features: features,
    );

void _quad(QuadRecordList records, {int flags = 0}) => records.add(
  texture: null,
  filter: CanvasFilter.linear,
  blendMode: BlendMode2D.srcOver,
  hasScissor: false,
  axX: 1,
  axY: 0,
  ayX: 0,
  ayY: 1,
  originX: 0,
  originY: 0,
  u0: 0,
  v0: 0,
  u1: 1,
  v1: 1,
  r: 1,
  g: 1,
  b: 1,
  a: 1,
  flags: flags,
);

void main() {
  group('a canvas .fmat', () {
    test('compiles to entries for quads alone unless it lists more', () {
      final compiled = compileFmat(_dissolve);
      expect(compiled.material.domain, FmatDomain.canvas);
      expect(compiled.vertexGlsl, isEmpty);
      expect(compiled.sidecar['domain'], 'canvas');
      expect(compiled.sidecar['canvas'], {'quad': _quadEntries});
      expect(compiled.sidecar['features'], ['outline']);
      expect(compiled.sidecar['blending'], 'additive');
    });

    test('compiles to a color entry for each kind of draw it lists', () {
      Object? entries(String keys) => compileFmat(
        _dissolve.replaceFirst('{', '{\n$keys'),
      ).sidecar['canvas'];
      expect(entries('draws: [],'), {'quad': _quadEntries});
      expect(entries('draws: [text],'), {
        'quad': _quadEntries,
        'glyph': {'color': 'DissolveGlyph'},
        'textAtlas': {'color': 'DissolveTextAtlas'},
      });
      expect(entries('draws: [shapes, color_glyphs],'), {
        'quad': _quadEntries,
        'shape': {'color': 'DissolveShape'},
        'colorGlyph': {'color': 'DissolveColorGlyph'},
      });
      // The depth, shadow and motion entries of what it lists.
      expect(entries('draws: [shapes, text], world_passes: true,'), {
        'quad': _quadEntries,
        for (final kind in ['Shape', 'Glyph', 'TextAtlas'])
          '${kind[0].toLowerCase()}${kind.substring(1)}': {
            'color': 'Dissolve$kind',
            'depth': 'Dissolve${kind}Depth',
            'shadow': 'Dissolve${kind}Shadow',
            'velocity': 'Dissolve${kind}Velocity',
          },
      });
    });

    test('builds only the entries its metadata lists', () {
      FmatDocument document(String keys) =>
          parseFmat(_dissolve.replaceFirst('{', '{\n$keys'));
      int count(FmatDocument material) => [
        for (final kind in CanvasMaterialKind.values)
          ...canvasMaterialOutputs(material, kind),
      ].length;
      expect(count(parseFmat(_dissolve)), 7);
      expect(count(document('world_passes: true,')), 7);
      expect(count(document('draws: [text],')), 9);
      expect(count(document('draws: [shapes, text],')), 10);
      expect(
        count(
          document('draws: [shapes, text, color_glyphs], world_passes: true,'),
        ),
        23,
      );
    });

    test('runs the author\'s Canvas() between the engine\'s sampling and its '
        'output', () {
      final document = parseFmat(_dissolve);
      final color = emitCanvasGlsl(document, CanvasMaterialOutput.color);
      expect(color, contains('#define CANVAS_MATERIAL\n'));
      expect(color, contains('#define CANVAS_MATERIAL_QUAD'));
      expect(color, isNot(contains('#define CANVAS_QUAD_CUTOUT')));
      expect(color, contains('#include <canvas_quad.glsl>'));
      expect(color, contains('#include <canvas_material.glsl>'));
      expect(color, contains('CanvasInputs canvas = CanvasMaterialInputs();'));
      expect(color, contains('frag_color = CanvasMaterialColor();'));
      // Everything it declares is kept alive under the zero-bound block.
      expect(color, contains('CanvasMaterialKeepAlive()'));
      expect(color, contains('texture(noise_map, vec2(0.0)).x'));
      expect(
        color,
        contains(
          '#define feature_outline '
          '(material_params.fmat_feature_outline > 0.5)',
        ),
      );

      expect(
        emitCanvasGlsl(document, CanvasMaterialOutput.scene),
        contains('frag_color = CanvasLinear(CanvasMaterialColor());'),
      );
      for (final output in [
        CanvasMaterialOutput.cutout,
        CanvasMaterialOutput.sceneCutout,
        CanvasMaterialOutput.depth,
        CanvasMaterialOutput.shadow,
        CanvasMaterialOutput.velocity,
      ]) {
        final glsl = emitCanvasGlsl(document, output);
        expect(glsl, contains('#define CANVAS_QUAD_CUTOUT'), reason: '$output');
        expect(glsl, contains('CanvasQuadCutout(CanvasMaterialColor())'));
      }
      expect(
        emitCanvasGlsl(document, CanvasMaterialOutput.velocity),
        contains('in vec4 v_previous_clip;'),
      );
      expect(
        emitCanvasGlsl(
          document,
          CanvasMaterialOutput.color,
          fixedFeatures: const {},
        ),
        contains('#define feature_outline false'),
      );
    });

    test('draws the other kinds of record from the same body', () {
      final document = parseFmat(_dissolve);
      for (final (kind, include) in [
        (CanvasMaterialKind.shape, 'canvas_shape.glsl'),
        (CanvasMaterialKind.glyph, 'canvas_glyph.glsl'),
        (CanvasMaterialKind.textAtlas, 'canvas_text_atlas.glsl'),
        (CanvasMaterialKind.colorGlyph, 'canvas_color_glyph.glsl'),
      ]) {
        expect(kind.outputs, [
          CanvasMaterialOutput.color,
          CanvasMaterialOutput.depth,
          CanvasMaterialOutput.shadow,
          CanvasMaterialOutput.velocity,
        ]);
        // A scene-referred or cut out layer's color is the color entry.
        expect(
          canvasMaterialEntryName(
            document,
            CanvasMaterialOutput.sceneCutout,
            kind,
          ),
          canvasMaterialEntryName(document, CanvasMaterialOutput.color, kind),
        );
        final color = emitCanvasGlsl(
          document,
          CanvasMaterialOutput.color,
          kind: kind,
        );
        expect(color, contains('#include <$include>'), reason: '$kind');
        expect(color, contains('CanvasLinearIf('));
        expect(color, contains('float n = texture(noise_map, canvas.uv).r;'));
        final shadow = emitCanvasGlsl(
          document,
          CanvasMaterialOutput.shadow,
          kind: kind,
        );
        expect(
          shadow,
          contains('#define CANVAS_KIND_COLOR CanvasMaterialColor'),
        );
        expect(shadow, contains('#define CANVAS_OUTPUT_SHADOW'));
        expect(shadow, isNot(contains('out vec4 frag_color;')));
      }
    });

    test('rejects what a 2D draw has no use for', () {
      String material(String keys, {String blocks = ''}) =>
          '''
material {
  name: "M",
$keys
}
$blocks
canvas {
  void Canvas(inout CanvasInputs canvas) {}
}
''';
      for (final source in [
        material('  shading_model: unlit,'),
        material('  culling: none,'),
        material('  engine_inputs: [scene_color],'),
        // A matrix has no place in an item's values.
        material('  instance_attributes: [ { name: "a", type: mat4 } ],'),
        material('  draws: text,'),
        material('  draws: [text, text],'),
        material('  draws: [sprites],'),
        material('  world_passes: 1,'),
        material(
          '',
          blocks: 'vertex { void Vertex(inout VertexInputs vertex) {} }',
        ),
        material('''
  parameters: [
    { name: "a", type: sampler2D }, { name: "b", type: sampler2D },
    { name: "c", type: sampler2D }, { name: "d", type: sampler2D },
    { name: "e", type: sampler2D },
  ],'''),
        '''
material { name: "M" }
canvas { void NotCanvas() {} }
''',
        '''
material { name: "M", draws: [text] }
fragment { void Surface(inout MaterialInputs material) {} }
''',
        '''
material { name: "M", world_passes: true }
fragment { void Surface(inout MaterialInputs material) {} }
''',
        '''
material { name: "M" }
canvas { void Canvas(inout CanvasInputs canvas) {} }
fragment { void Surface(inout MaterialInputs material) {} }
''',
      ]) {
        expect(
          () => parseFmat(source),
          throwsA(isA<FmatException>()),
          reason: source,
        );
      }
    });
  });

  group('a material on quad records', () {
    test('keeps its quads in one run and apart from the others', () {
      final a = _material();
      final b = _material();
      final records = QuadRecordList();
      _quad(records);
      records.material = a;
      _quad(records);
      _quad(records);
      records.material = b;
      _quad(records);
      records.material = null;
      _quad(records);
      expect(
        [for (var i = 0; i < records.runCount; i++) records.run(i).material],
        [null, a, b, null],
      );
      expect(
        [for (var i = 0; i < records.runCount; i++) records.run(i).count],
        [1, 2, 1, 1],
      );

      records.reset();
      expect(records.material, isNull);
      _quad(records);
      expect(records.run(0).material, isNull);
    });

    test('never draws a clip', () {
      final records = QuadRecordList()
        ..material = _material()
        ..clipWrite = 1;
      _quad(records);
      expect(records.run(0).material, isNull);
    });
  });

  test('a draw list saves and restores its material, and a layer starts '
      'without one', () {
    final material = _material();
    final list = DrawList2D()..material = material;
    list.save();
    list.material = null;
    list.restore();
    expect(list.material, same(material));

    list.reset();
    expect(list.material, isNull);
  });

  test('a definition switches a 2D material\'s features', () {
    void define(Material2D material, Set<String> on) {
      material.definition = on.isEmpty
          ? null
          : Material2D.define(
              const FmatSource<FmatFeature>('shaders/dissolve.fmat'),
              features: {for (final name in on) FmatFeature(name)},
            );
    }

    final material = _material(features: ['outline', 'glow']);
    define(material, {'glow'});
    expect(material.definition!.features, {const FmatFeature('glow')});
    expect(material.parameters.rawBlock.getFloat32(4, Endian.host), 0.0);
    expect(material.parameters.rawBlock.getFloat32(8, Endian.host), 1.0);
    define(material, {});
    expect(material.parameters.rawBlock.getFloat32(8, Endian.host), 0.0);
    expect(() => define(material, {'sparkle'}), throwsArgumentError);
  });
  test('a hot reload reads again the shaders the edited .fmat lists', () {
    // The bundle after the edit, which a reload recompiles in place.
    final bundle = {
      for (final entry in ['Dissolve', 'DissolveShape', 'DissolveShapeDepth'])
        entry: _FakeShader(entry),
    };
    Map<String, Object?> sidecar(Map<String, Map<String, String>> canvas) => {
      'name': 'Dissolve',
      'domain': 'canvas',
      'canvas': canvas,
      'parameters': [
        {'name': 'amount', 'type': 'float', 'default': 0.25},
      ],
    };

    final before = sidecar({
      'quad': {'color': 'Dissolve'},
    });
    final material = Material2D(
      shaders: Material2D.shadersFromMetadata(
        before,
        (entry) => bundle[entry],
        source: 'shaders/dissolve.fmat',
      ),
      metadata: before,
    )..followShaderBundle((entry) => bundle[entry]);
    material.parameters.setFloat('amount', 0.75);
    expect(
      material.shaderFor(CanvasMaterialOutput.color, CanvasMaterialKind.shape),
      isNull,
    );
    expect(material.reloadedShaders, [bundle['Dissolve']]);

    final listener = _CountingListener();
    addMaterialMutationListener(listener);
    addTearDown(() => removeMaterialMutationListener(listener));
    // The edit added `draws: [shapes]` and `world_passes: true`.
    material.updateFromMetadata(
      material.fragmentShader,
      sidecar({
        'quad': {'color': 'Dissolve'},
        'shape': {'color': 'DissolveShape', 'depth': 'DissolveShapeDepth'},
      }),
    );
    expect(
      material.shaderFor(CanvasMaterialOutput.color, CanvasMaterialKind.shape),
      same(bundle['DissolveShape']),
    );
    expect(
      material.shaderFor(CanvasMaterialOutput.depth, CanvasMaterialKind.shape),
      same(bundle['DissolveShapeDepth']),
    );
    expect(material.reloadedShaders, hasLength(3));
    expect(material.parameters.getFloat('amount'), 0.75);
    expect(listener.count, greaterThan(0));

    // A sidecar ahead of its bundle leaves the material as it was.
    expect(
      () => material.updateFromMetadata(
        material.fragmentShader,
        sidecar({
          'quad': {'color': 'Dissolve'},
          'glyph': {'color': 'DissolveGlyph'},
        }),
      ),
      throwsStateError,
    );
    expect(material.reloadedShaders, hasLength(3));
  });
  group('per-item values', () {
    String source(String attributes) =>
        '''
material {
  name: "Flash",
  instance_attributes: [
$attributes
  ],
}

canvas {
  void Canvas(inout CanvasInputs canvas) {
    canvas.color = mix(canvas.color, GetInstanceFlash(), GetInstanceAmount());
  }
}
''';
    const fitting = '''
    { type: float, name: amount },
    { type: vec2, name: offset },
    { type: vec4, name: flash },''';

    Material2D material() => Material2D(
      shaders: {
        CanvasMaterialKind.quad: {
          CanvasMaterialOutput.color: _FakeShader('Flash'),
        },
      },
      metadata: compileFmat(source(fitting)).sidecar,
    );

    test('pack into two vec4s, each within one, and read through '
        'accessors', () {
      final compiled = compileFmat(source(fitting));
      expect(compiled.sidecar['instance_attributes'], [
        {'name': 'amount', 'type': 'float', 'offset': 0},
        {'name': 'offset', 'type': 'vec2', 'offset': 4},
        // It does not fit beside the other two, so it starts the second.
        {'name': 'flash', 'type': 'vec4', 'offset': 16},
      ]);
      expect(compiled.glsl, contains('#define CANVAS_MATERIAL_ITEM'));
      expect(
        compiled.glsl,
        contains('float GetInstanceAmount() { return v_item0.x; }'),
      );
      expect(
        compiled.glsl,
        contains('vec2 GetInstanceOffset() { return v_item0.yz; }'),
      );
      expect(
        compiled.glsl,
        contains('vec4 GetInstanceFlash() { return v_item1.xyzw; }'),
      );
      // A material with none draws through the plain material stages.
      expect(
        compileFmat(_dissolve).glsl,
        isNot(contains('CANVAS_MATERIAL_ITEM')),
      );
    });

    test('a value that does not fit is rejected with what to do', () {
      expect(
        () => compileFmat(
          source('''
    { type: float, name: amount },
    { type: vec4, name: flash },
    { type: vec2, name: offset },'''),
        ),
        throwsA(
          isA<FmatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('`offset` does not fit'), contains('8 floats')),
          ),
        ),
      );
    });

    test('a record keeps the values its draw carried, and the ones before '
        'the first such draw read zero', () {
      final flash = material();
      final values = Float32List(8);
      flash
        ..writeInstanceAttribute(values, 'amount', 0.5)
        ..writeInstanceAttribute(values, 'flash', Vector4(1, 2, 3, 4));
      expect(values, [0.5, 0, 0, 0, 1, 2, 3, 4]);
      expect(
        () => flash.writeInstanceAttribute(values, 'amount', Vector2.zero()),
        throwsArgumentError,
      );
      expect(
        () => flash.writeInstanceAttribute(values, 'glow', 1.0),
        throwsArgumentError,
      );

      final records = QuadRecordList();
      _quad(records);
      expect(records.hasItems, isFalse);
      records
        ..material = flash
        ..itemValues = values;
      _quad(records);
      values[0] = 0.75;
      _quad(records);
      records.itemValues = null;
      _quad(records);
      expect(records.hasItems, isTrue);
      // The sprites differ only in their values, so they share a run.
      expect(records.runCount, 2);
      expect(records.run(1).count, 3);
      expect(Float32List.sublistView(records.items, 0, 32), [
        ...List.filled(8, 0.0),
        0.5,
        0,
        0,
        0,
        1,
        2,
        3,
        4,
        0.75,
        0,
        0,
        0,
        1,
        2,
        3,
        4,
        ...List.filled(8, 0.0),
      ]);

      // Appended into another list, each record's values go with it.
      final layer = QuadRecordList();
      _quad(layer);
      layer.appendTransformed(records, a: 1, b: 0, c: 0, d: 1, tx: 5, ty: 0);
      expect(layer.hasItems, isTrue);
      expect(layer.slotCount, 5);
      expect(Float32List.sublistView(layer.items, 16, 24), [
        0.5,
        0,
        0,
        0,
        1,
        2,
        3,
        4,
      ]);

      // A reused list starts with none.
      records.reset();
      _quad(records);
      expect(records.hasItems, isFalse);
    });

    test('a draw list saves and restores them with its material', () {
      final flash = material();
      final list = DrawList2D();
      expect(() => list.setInstanceAttribute('amount', 1.0), throwsStateError);
      list
        ..material = flash
        ..setInstanceAttribute('amount', 0.25)
        ..drawRect(const Rect2D.fromLTRB(0, 0, 1, 1), const Rgba(1, 1, 1))
        ..save()
        ..setInstanceAttribute('amount', 0.5)
        ..drawRect(const Rect2D.fromLTRB(0, 0, 1, 1), const Rgba(1, 1, 1))
        ..restore()
        ..drawRect(const Rect2D.fromLTRB(0, 0, 1, 1), const Rgba(1, 1, 1));
      final records = list.records;
      expect(records.runCount, 1);
      final amounts = [
        for (var slot = 0; slot < records.slotCount; slot++)
          records.items[slot * 8],
      ];
      expect(amounts.toSet(), {0.25, 0.5});
      expect(amounts.first, 0.25);
      expect(amounts.last, 0.25);
      // Another material starts from zeros.
      list.material = material();
      list.drawRect(const Rect2D.fromLTRB(0, 0, 1, 1), const Rgba(1, 1, 1));
      expect(records.items[(records.slotCount - 1) * 8], 0);
    });
  });
}
