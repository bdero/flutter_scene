// Material fragment sources default to mediump and opt the world-space,
// coordinate, and depth data back into highp (shaders/PRECISION.md). These
// checks keep the header and the highp declarations from regressing, since
// no CI backend runs fp16 and a lost qualifier only shows on a phone.

@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_3d/src/fmat/fmat.dart';
import 'package:flutter_test/flutter_test.dart';

String _shader(String name) => File('shaders/$name').readAsStringSync();

// The direction a light profile is read along. fp16 steps its cosine with
// the axis by 1/2048, which is degrees of polar angle inside a narrow beam.
const _profileDirection =
    'highp vec3 to_receiver = -to_light * inversesqrt(max(dist_sq, 1e-8));';

// The channel test's operands, declared by both loops that walk froxel
// records.
const _nodeChannelMask =
    'highp uint node_channel_mask = uint(round(frag_info.model_scale.w));';
const _punctualRecord = 'highp vec2 punctual_record = FetchPunctualRecord(';

void main() {
  test('lit and unlit fragment sources open with the mediump default', () {
    for (final name in [
      'flutter_scene_standard.frag',
      'flutter_scene_unlit.frag',
    ]) {
      final source = _shader(name);
      final precision = source.indexOf('precision mediump float;');
      expect(precision, greaterThanOrEqualTo(0), reason: name);
      expect(source.indexOf('precision highp int;'), greaterThan(precision));
      expect(source.indexOf('#include'), greaterThan(precision), reason: name);
    }
  });

  test('emitted material sources put the default before the includes', () {
    final material = parseFmat('''
material {
  name: "Precision",
  shading_model: physical,
}

fragment {
  void Surface(inout MaterialInputs material) {}
}
''');
    final glsl = emitFragmentGlsl(material);
    final precision = glsl.indexOf('precision mediump float;');
    expect(precision, greaterThanOrEqualTo(0));
    expect(glsl.indexOf('#include'), greaterThan(precision));
  });

  test('the noise library runs in highp and restores the default', () {
    final noise = _shader('noise.glsl');
    final highp = noise.indexOf('precision highp float;');
    expect(highp, greaterThanOrEqualTo(0));
    expect(noise.indexOf('int noise_hash2('), greaterThan(highp));
    expect(
      noise.trimRight(),
      endsWith(
        '#ifdef FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION\n'
        'precision FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION float;\n'
        '#endif',
      ),
    );
    // Every mediump source names its default before declaring it.
    const define = '#define FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION mediump';
    for (final source in [
      _shader('flutter_scene_standard.frag'),
      _shader('flutter_scene_unlit.frag'),
      emitFragmentGlsl(
        parseFmat('''
material {
  name: "Precision",
  shading_model: unlit,
}

fragment {
  void Surface(inout MaterialInputs material) {}
}
'''),
      ),
    ]) {
      final defined = source.indexOf(define);
      expect(defined, greaterThanOrEqualTo(0));
      expect(source.indexOf('precision mediump float;'), greaterThan(defined));
    }
  });

  test('a block shared with the vertex stage keeps highp members', () {
    final material = parseFmat('''
material {
  name: "Shared",
  shading_model: unlit,
  parameters: [
    { type: vec4, name: tint, default: [1.0, 1.0, 1.0, 1.0] },
    { type: float, name: lift, default: 0.0 },
  ],
}

vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.y += material_params.lift;
  }
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = material_params.tint;
  }
}
''');
    final glsl = emitFragmentGlsl(material);
    expect(glsl, contains('  highp vec4 tint;'));
    expect(glsl, contains('  highp float lift;'));
  });

  test('world space, coordinates, and depth stay highp', () {
    final varyings = _shader('material_varyings.glsl');
    for (final decl in [
      'in highp vec3 v_position;',
      'in highp vec3 v_viewvector;',
      'in highp vec2 v_texture_coords;',
      'in highp vec2 v_texture_coords_1;',
      'highp vec3 GetWorldPosition()',
      'highp vec2 GetUV0()',
    ]) {
      expect(varyings, contains(decl));
    }
    final inputs = _shader('material_scene_inputs.glsl');
    for (final decl in [
      'highp mat4 light_space_matrix[4];',
      'highp vec4 ssao_params;',
      'highp vec4 froxel_grid;',
      // w carries the draw's 24-bit light channel mask.
      'highp vec4 model_scale;',
      'highp vec2 GetScreenUv()',
      'highp float GetFragmentViewDepth()',
    ]) {
      expect(inputs, contains(decl));
    }
    // A texture read takes its sampler's precision, so data samplers must be
    // highp too or the highp arithmetic above reads fp16 values.
    final engine = _shader('material_engine_lighting.glsl');
    for (final decl in [
      'uniform highp sampler2D shadow_map;',
      'uniform highp sampler2D punctual_lights;',
      'uniform highp sampler2D punctual_index;',
      'uniform highp sampler2D ssao_texture;',
      'uniform highp sampler2D irradiance_field;',
    ]) {
      expect(engine, contains(decl));
    }
    final shadows = _shader('material_shadow_sampling.glsl');
    for (final decl in [
      'highp float receiver_depth = proj.z',
      'highp vec4 FetchPunctualTexel(int light_index, int col)',
      'highp float FetchPunctualIndex(int j)',
      'highp vec2 FetchPunctualRecord(int j)',
      'highp vec2 PunctualLightSlice()',
    ]) {
      expect(shadows, contains(decl));
    }
    final lighting = _shader('material_lighting.glsl');
    for (final decl in [
      // Past the froxel table's 2304 entries, where fp16 skips odd integers.
      'highp vec2 punctual_slice = PunctualLightSlice();',
      // 24-bit channel masks, which fp16 cannot hold past 11 bits.
      _nodeChannelMask,
      _punctualRecord,
      _profileDirection,
      'highp vec3 direct = vec3(0.0);',
      'highp vec3 ambient =',
      'highp vec3 out_color = ambient',
    ]) {
      expect(lighting, contains(decl));
    }
    final catcher = File(
      'assets/materials/shadow_catcher.fmat',
    ).readAsStringSync();
    for (final decl in [
      'highp vec2 slice = PunctualLightSlice();',
      _nodeChannelMask,
      _punctualRecord,
      _profileDirection,
    ]) {
      expect(catcher, contains(decl));
    }
    // The profile's own angles and samples are highp end to end.
    final profile = _shader('light_profile.glsl');
    for (final decl in [
      'highp float LightProfileIntensity(int first, highp vec3 axis, '
          'highp vec3 front,',
      'highp vec3 to_receiver) {',
      'highp float polar = acos(clamp(dot(axis, to_receiver), -1.0, 1.0));',
      'highp float LightProfileSample(int first, int i)',
    ]) {
      expect(profile, contains(decl));
    }
    // The BRDF terms that can exceed fp16 clamp to its range.
    expect(_shader('pbr.glsl'), contains('kMediumpFloatMax'));
  });

  test('the specular BRDF stays finite in half precision', () {
    // Inf from these terms meets a zero radiance channel as NaN, which the
    // post passes turn into screen-filling bloom.
    expect(
      _shader('pbr.glsl'),
      contains('highp float VisibilitySmithGGXCorrelated('),
    );
    final lighting = _shader('material_lighting.glsl');
    expect(
      lighting,
      contains('min(distribution * visibility, kMediumpFloatMax)'),
    );
    expect(
      lighting,
      contains('out_color = min(out_color, vec3(kMediumpFloatMax));'),
    );
  });
}
