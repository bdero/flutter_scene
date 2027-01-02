import 'dart:convert';
import 'dart:typed_data';

import 'package:scene/scene.dart'
    show AnimationClipResource, SceneDocument, sceneLog;
import 'package:scene_3d/export.dart';
import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_3d/scene.dart' show MeshData;

import 'zip_store.dart';

/// Settings for [writeUsdz].
/// {@category USDZ}
class UsdzWriteOptions {
  /// Creates USDZ settings.
  const UsdzWriteOptions({
    this.creator = 'Flutter Scene',
    this.metersPerUnit = 1.0,
    this.includeHidden = false,
  });

  /// The `creator` string in the layer's metadata.
  final String creator;

  /// How many meters one scene unit is. A viewer in augmented reality places
  /// the model at this scale.
  final double metersPerUnit;

  /// Whether hidden nodes are written.
  final bool includeHidden;
}

/// Writes [document] as a USDZ package and returns its bytes.
///
/// The package holds one text layer and the textures as PNG files, laid out
/// the way an augmented reality viewer on a phone reads them. Each drawn
/// primitive becomes a mesh with its world transform and a preview surface
/// material carrying base color, metalness, roughness, emission, opacity,
/// normal and occlusion, from factors and from textures.
///
/// The layer is text, which is several times the size of the binary form
/// for a dense mesh.
// TODO(usdz-crate): write the binary crate form of the layer, which viewers
// read faster and which is a fraction of the size.
///
/// The scene is written as it stands. Animations, skeletons, morph targets,
/// lights and cameras are not written, and a skinned mesh is written in the
/// pose its nodes hold. Vertex colors, a second texture coordinate set,
/// texture transforms and unlit shading have no place in the preview surface
/// and are left out. Each of these is reported through [onWarning] when the
/// scene uses it, which prints when absent.
/// {@category USDZ}
Uint8List writeUsdz(
  SceneDocument document, {
  UsdzWriteOptions options = const UsdzWriteOptions(),
  SceneExportWarningCallback? onWarning,
}) {
  final warn = onWarning ?? sceneLog;
  if (document.resources.values.any((r) => r is AnimationClipResource)) {
    // TODO(usdz-animation): write node animation as time samples and skins
    // as a skeleton with a skinning binding, so an animated model plays.
    warn(
      'USDZ export writes no animation, so the scene is written in the pose '
      'it holds.',
    );
  }
  return writeUsdzPrimitives(
    flattenSceneMeshes(
      document,
      includeHidden: options.includeHidden,
      onWarning: warn,
    ),
    options: options,
    onWarning: warn,
  );
}

/// Writes already flattened [primitives] as a USDZ package. See [writeUsdz].
/// {@category USDZ}
Uint8List writeUsdzPrimitives(
  List<FlatScenePrimitive> primitives, {
  UsdzWriteOptions options = const UsdzWriteOptions(),
  SceneExportWarningCallback? onWarning,
}) {
  final writer = _UsdaWriter(options, onWarning ?? sceneLog);
  final layer = writer.write(primitives);
  final zip = ZipStoreWriter()
    // The first file is the package's root layer.
    ..add('model.usda', utf8.encode(layer));
  for (var i = 0; i < writer.textures.length; i++) {
    zip.add('textures/texture_$i.png', writer.textures[i].toPng());
  }
  return zip.finish();
}

/// The USD text layer [writeUsdz] puts in the package, with texture paths
/// relative to it. Useful for inspecting what is written.
/// {@category USDZ}
String writeUsda(
  SceneDocument document, {
  UsdzWriteOptions options = const UsdzWriteOptions(),
  SceneExportWarningCallback? onWarning,
}) => _UsdaWriter(options, onWarning ?? sceneLog).write(
  flattenSceneMeshes(
    document,
    includeHidden: options.includeHidden,
    onWarning: onWarning ?? sceneLog,
  ),
);

class _UsdaWriter {
  _UsdaWriter(this.options, this.warn);

  final UsdzWriteOptions options;
  final SceneExportWarningCallback warn;

  /// Textures in the order their files are numbered.
  final List<FlatSceneTexture> textures = [];
  final Map<FlatSceneTexture, int> _textureIndex = Map.identity();
  final Map<FlatSceneMaterial, int> _materialIndex = Map.identity();
  final List<FlatSceneMaterial> _materials = [];
  final Set<String> _warned = {};

  void _warnOnce(String message) {
    if (_warned.add(message)) warn(message);
  }

  String write(List<FlatScenePrimitive> primitives) {
    final out = StringBuffer()
      ..writeln('#usda 1.0')
      ..writeln('(')
      ..writeln('    customLayerData = {')
      ..writeln('        string creator = ${_string(options.creator)}')
      ..writeln('    }')
      ..writeln('    defaultPrim = "Root"')
      ..writeln('    metersPerUnit = ${_number(options.metersPerUnit)}')
      ..writeln('    upAxis = "Y"')
      ..writeln(')')
      ..writeln()
      ..writeln('def Xform "Root"')
      ..writeln('{')
      ..writeln('    def Scope "Geometry"')
      ..writeln('    {');
    var written = 0;
    for (final primitive in primitives) {
      if (primitive.mesh.primitiveType != PrimitiveType.triangle) {
        _warnOnce(
          'USDZ export writes triangle lists only, so "${primitive.nodeName}" '
          'is left out.',
        );
        continue;
      }
      _mesh(out, primitive, written++);
    }
    out
      ..writeln('    }')
      ..writeln()
      ..writeln('    def Scope "Materials"')
      ..writeln('    {');
    for (var i = 0; i < _materials.length; i++) {
      _material(out, _materials[i], i);
    }
    out
      ..writeln('    }')
      ..writeln('}');
    return out.toString();
  }

  void _mesh(StringBuffer out, FlatScenePrimitive primitive, int index) {
    final mesh = primitive.mesh;
    final material = _materialIndex.putIfAbsent(primitive.material, () {
      _materials.add(primitive.material);
      return _materials.length - 1;
    });
    if (mesh.colors != null) {
      _warnOnce('USDZ export leaves vertex colors out.');
    }
    if (mesh.texCoords1 != null) {
      _warnOnce('USDZ export leaves the second texture coordinate set out.');
    }
    final indices = mesh.indices;
    final corners = indices?.length ?? mesh.vertexCount;
    final triangles = corners ~/ 3;
    final m = primitive.transform.storage;
    out
      ..writeln('        def Xform "Object_$index"')
      ..writeln('        {')
      // USD multiplies row vectors, so the rows written here are the
      // columns of the engine's matrix.
      ..writeln(
        '            matrix4d xformOp:transform = ( '
        '${[
          for (var r = 0; r < 4; r++) _tuple([for (var c = 0; c < 4; c++) m[r * 4 + c]]),
        ].join(', ')} )',
      )
      ..writeln(
        '            uniform token[] xformOpOrder = ["xformOp:transform"]',
      )
      ..writeln()
      ..writeln('            def Mesh "Mesh" (')
      ..writeln('                prepend apiSchemas = ["MaterialBindingAPI"]')
      ..writeln('            )')
      ..writeln('            {');
    final bounds = _extent(mesh);
    if (bounds != null) {
      out.writeln('                float3[] extent = [$bounds]');
    }
    out
      ..writeln(
        '                int[] faceVertexCounts = '
        '[${List.filled(triangles, '3').join(', ')}]',
      )
      ..writeln(
        '                int[] faceVertexIndices = '
        '[${indices == null ? [for (var i = 0; i < triangles * 3; i++) i].join(', ') : indices.take(triangles * 3).join(', ')}]',
      )
      ..writeln(
        '                rel material:binding = '
        '</Root/Materials/Material_$material>',
      );
    final normals = mesh.normals;
    if (normals != null) {
      out
        ..writeln(
          '                normal3f[] normals = [${_tuples(normals, 3)}] (',
        )
        ..writeln('                    interpolation = "vertex"')
        ..writeln('                )');
    }
    out.writeln(
      '                point3f[] points = [${_tuples(mesh.positions, 3)}]',
    );
    final uvs = mesh.texCoords;
    if (uvs != null) {
      // The engine's v grows downward and USD's grows upward.
      final flipped = Float32List(uvs.length);
      for (var i = 0; i + 1 < uvs.length; i += 2) {
        flipped[i] = uvs[i];
        flipped[i + 1] = 1 - uvs[i + 1];
      }
      out
        ..writeln(
          '                texCoord2f[] primvars:st = '
          '[${_tuples(flipped, 2)}] (',
        )
        ..writeln('                    interpolation = "vertex"')
        ..writeln('                )');
    }
    if (primitive.material.doubleSided) {
      out.writeln('                uniform bool doubleSided = 1');
    }
    out
      ..writeln('                uniform token subdivisionScheme = "none"')
      ..writeln('            }')
      ..writeln('        }')
      ..writeln();
  }

  String? _extent(MeshData mesh) {
    final p = mesh.positions;
    if (p.length < 3) return null;
    final min = [p[0], p[1], p[2]];
    final max = [p[0], p[1], p[2]];
    for (var i = 3; i + 2 < p.length; i += 3) {
      for (var c = 0; c < 3; c++) {
        if (p[i + c] < min[c]) min[c] = p[i + c];
        if (p[i + c] > max[c]) max[c] = p[i + c];
      }
    }
    return '${_tuple(min)}, ${_tuple(max)}';
  }

  void _material(StringBuffer out, FlatSceneMaterial material, int index) {
    final path = '/Root/Materials/Material_$index';
    const pad = '            ';
    out
      ..writeln('        def Material "Material_$index"')
      ..writeln('        {');
    if (material.name.isNotEmpty) {
      out.writeln('$pad# ${material.name.replaceAll('\n', ' ')}');
    }
    out
      ..writeln(
        '${pad}token outputs:surface.connect = '
        '<$path/PreviewSurface.outputs:surface>',
      )
      ..writeln()
      ..writeln('${pad}def Shader "PreviewSurface"')
      ..writeln('$pad{')
      ..writeln('$pad    uniform token info:id = "UsdPreviewSurface"');
    if (material.unlit) {
      _warnOnce(
        'USDZ export has no unlit surface, so unlit materials are written '
        'lit.',
      );
    }

    final shaders = StringBuffer();
    var usesTexture = false;
    // Declares a texture reader and returns its path.
    String texture(
      String name,
      FlatSceneTexture source, {
      required bool color,
      List<double>? scale,
      List<double>? bias,
    }) {
      usesTexture = true;
      final file = _textureIndex.putIfAbsent(source, () {
        textures.add(source);
        return textures.length - 1;
      });
      shaders
        ..writeln()
        ..writeln('${pad}def Shader "Texture_$name"')
        ..writeln('$pad{')
        ..writeln('$pad    uniform token info:id = "UsdUVTexture"')
        ..writeln('$pad    asset inputs:file = @textures/texture_$file.png@')
        ..writeln(
          '$pad    float2 inputs:st.connect = '
          '<$path/TexCoordReader.outputs:result>',
        )
        ..writeln(
          '$pad    token inputs:sourceColorSpace = '
          '"${color ? 'sRGB' : 'raw'}"',
        );
      if (scale != null) {
        shaders.writeln('$pad    float4 inputs:scale = ${_tuple(scale)}');
      }
      if (bias != null) {
        shaders.writeln('$pad    float4 inputs:bias = ${_tuple(bias)}');
      }
      shaders
        ..writeln('$pad    token inputs:wrapS = "repeat"')
        ..writeln('$pad    token inputs:wrapT = "repeat"')
        ..writeln('$pad    float outputs:r')
        ..writeln('$pad    float outputs:g')
        ..writeln('$pad    float outputs:b')
        ..writeln('$pad    float outputs:a')
        ..writeln('$pad    float3 outputs:rgb')
        ..writeln('$pad}');
      return '$path/Texture_$name';
    }

    final base = material.baseColor;
    final blend = material.alphaMode == 'blend';
    final mask = material.alphaMode == 'mask';
    final baseTexture = material.baseColorTexture;
    if (baseTexture != null) {
      final reader = texture(
        'diffuse',
        baseTexture,
        color: true,
        scale: [base.x, base.y, base.z, base.w],
      );
      out.writeln(
        '$pad    color3f inputs:diffuseColor.connect = <$reader.outputs:rgb>',
      );
      if (blend || mask) {
        out.writeln(
          '$pad    float inputs:opacity.connect = <$reader.outputs:a>',
        );
      }
    } else {
      out.writeln(
        '$pad    color3f inputs:diffuseColor = '
        '${_tuple([base.x, base.y, base.z])}',
      );
      if (blend || mask) {
        out.writeln('$pad    float inputs:opacity = ${_number(base.w)}');
      }
    }
    if (mask) {
      out.writeln(
        '$pad    float inputs:opacityThreshold = '
        '${_number(material.alphaCutoff)}',
      );
    }

    final surface = material.metallicRoughnessTexture;
    if (surface != null) {
      // One file, read for roughness in green and metalness in blue.
      final reader = texture(
        'surface',
        surface,
        color: false,
        scale: [1, material.roughness, material.metallic, 1],
      );
      out
        ..writeln(
          '$pad    float inputs:roughness.connect = <$reader.outputs:g>',
        )
        ..writeln(
          '$pad    float inputs:metallic.connect = <$reader.outputs:b>',
        );
    } else {
      out
        ..writeln(
          '$pad    float inputs:roughness = ${_number(material.roughness)}',
        )
        ..writeln(
          '$pad    float inputs:metallic = ${_number(material.metallic)}',
        );
    }

    final emissive = material.emissive;
    final emissiveTexture = material.emissiveTexture;
    if (emissiveTexture != null) {
      final reader = texture(
        'emissive',
        emissiveTexture,
        color: true,
        scale: [emissive.x, emissive.y, emissive.z, 1],
      );
      out.writeln(
        '$pad    color3f inputs:emissiveColor.connect = <$reader.outputs:rgb>',
      );
    } else if (emissive.x != 0 || emissive.y != 0 || emissive.z != 0) {
      out.writeln(
        '$pad    color3f inputs:emissiveColor = '
        '${_tuple([emissive.x, emissive.y, emissive.z])}',
      );
    }

    final normal = material.normalTexture;
    if (normal != null) {
      // Unpacks 0..1 texels to -1..1 vectors.
      final reader = texture(
        'normal',
        normal,
        color: false,
        scale: [2, 2, 2, 1],
        bias: [-1, -1, -1, 0],
      );
      out.writeln(
        '$pad    normal3f inputs:normal.connect = <$reader.outputs:rgb>',
      );
    }
    final occlusion = material.occlusionTexture;
    if (occlusion != null) {
      final reader = texture('occlusion', occlusion, color: false);
      out.writeln(
        '$pad    float inputs:occlusion.connect = <$reader.outputs:r>',
      );
    }
    if (material.ior != 1.5) {
      out.writeln('$pad    float inputs:ior = ${_number(material.ior)}');
    }
    if (material.clearcoat != 0) {
      out
        ..writeln(
          '$pad    float inputs:clearcoat = ${_number(material.clearcoat)}',
        )
        ..writeln(
          '$pad    float inputs:clearcoatRoughness = '
          '${_number(material.clearcoatRoughness)}',
        );
    }
    out
      ..writeln('$pad    token outputs:surface')
      ..writeln('$pad}');
    if (usesTexture) {
      out
        ..writeln()
        ..writeln('${pad}def Shader "TexCoordReader"')
        ..writeln('$pad{')
        ..writeln('$pad    uniform token info:id = "UsdPrimvarReader_float2"')
        ..writeln('$pad    string inputs:varname = "st"')
        ..writeln('$pad    float2 outputs:result')
        ..writeln('$pad}')
        ..write(shaders);
    }
    out
      ..writeln('        }')
      ..writeln();
  }

  static String _string(String value) =>
      '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\n', ' ')}"';

  // The shortest text that reads back as the same double. A value that is
  // not finite has no USD text form and is written as zero.
  static String _number(double value) {
    if (!value.isFinite) return '0';
    final whole = value.truncateToDouble();
    if (whole == value && value.abs() < 1e15) return whole.toInt().toString();
    return value.toString();
  }

  static String _tuple(List<double> values) =>
      '(${values.map(_number).join(', ')})';

  static final Float32List _single = Float32List(1);

  // The shortest text that reads back as the same 32-bit float, which is
  // about half the length of the double's own text.
  static String _float(double value) {
    if (!value.isFinite) return '0';
    final whole = value.truncateToDouble();
    if (whole == value && value.abs() < 1e15) return whole.toInt().toString();
    for (var digits = 6; digits < 9; digits++) {
      final text = value.toStringAsPrecision(digits);
      _single[0] = double.parse(text);
      if (_single[0] == value) return _trim(text);
    }
    return _trim(value.toStringAsPrecision(9));
  }

  // Drops the zeros toStringAsPrecision pads a mantissa with.
  static String _trim(String text) {
    final exponent = text.indexOf('e');
    final mantissa = exponent < 0 ? text : text.substring(0, exponent);
    if (!mantissa.contains('.')) return text;
    var end = mantissa.length;
    while (mantissa.codeUnitAt(end - 1) == 0x30) {
      end--;
    }
    if (mantissa.codeUnitAt(end - 1) == 0x2E) end--;
    return mantissa.substring(0, end) +
        (exponent < 0 ? '' : text.substring(exponent));
  }

  static String _tuples(Float32List values, int width) {
    final out = StringBuffer();
    for (var i = 0; i + width <= values.length; i += width) {
      if (i != 0) out.write(', ');
      out.write('(');
      for (var c = 0; c < width; c++) {
        if (c != 0) out.write(', ');
        out.write(_float(values[i + c]));
      }
      out.write(')');
    }
    return out.toString();
  }
}
