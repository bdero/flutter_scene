import 'dart:convert';
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' show Vector3;

/// One material from an MTL library, as plain data.
///
/// A field is null when the library does not set it. Colors are the file's
/// RGB values with no transfer function applied, and texture fields hold the
/// file name as written, with any map options removed.
/// {@category OBJ}
class ObjMaterial {
  ObjMaterial({
    required this.name,
    this.diffuseColor,
    this.emissiveColor,
    this.specularColor,
    this.shininess,
    this.opacity,
    this.roughness,
    this.metallic,
    this.diffuseTexture,
    this.normalTexture,
    this.emissiveTexture,
    this.roughnessTexture,
    this.metallicTexture,
  });

  /// The name from `newmtl`, matched by `usemtl` in the OBJ file.
  final String name;

  /// `Kd`, the diffuse color.
  final Vector3? diffuseColor;

  /// `Ke`, the emissive color.
  final Vector3? emissiveColor;

  /// `Ks`, the specular color.
  final Vector3? specularColor;

  /// `Ns`, the specular exponent.
  final double? shininess;

  /// `d`, or one minus `Tr`. One is opaque.
  final double? opacity;

  /// `Pr`, the roughness of the physically based extension.
  final double? roughness;

  /// `Pm`, the metallic factor of the physically based extension.
  final double? metallic;

  /// `map_Kd`, the diffuse color texture.
  final String? diffuseTexture;

  /// `map_Bump`, `bump` or `norm`, the bump or normal texture.
  final String? normalTexture;

  /// `map_Ke`, the emissive texture.
  final String? emissiveTexture;

  /// `map_Pr`, the roughness texture.
  final String? roughnessTexture;

  /// `map_Pm`, the metallic texture.
  final String? metallicTexture;
}

/// Reads an MTL material library into materials keyed by name, in file
/// order.
///
/// Unknown statements are skipped, as are colors given as a spectral file
/// or in CIE XYZ.
/// {@category OBJ}
Map<String, ObjMaterial> readMtl(Uint8List bytes) {
  final text = utf8.decode(bytes, allowMalformed: true);
  final materials = <String, ObjMaterial>{};
  _MaterialBuilder? current;
  var lineStart = 0;
  while (lineStart < text.length) {
    var lineEnd = text.indexOf('\n', lineStart);
    if (lineEnd < 0) lineEnd = text.length;
    final line = text.substring(lineStart, lineEnd).trim();
    lineStart = lineEnd + 1;
    if (line.isEmpty || line.startsWith('#')) continue;

    final split = _firstBlank(line, 0);
    final keyword = line.substring(0, split).toLowerCase();
    final value = line.substring(split).trim();
    if (keyword == 'newmtl') {
      if (current != null) materials[current.name] = current.build();
      current = _MaterialBuilder(value);
      continue;
    }
    if (current == null) continue;
    switch (keyword) {
      case 'kd':
        current.diffuseColor = _readColor(value) ?? current.diffuseColor;
      case 'ke':
        current.emissiveColor = _readColor(value) ?? current.emissiveColor;
      case 'ks':
        current.specularColor = _readColor(value) ?? current.specularColor;
      case 'ns':
        current.shininess = _readScalar(value) ?? current.shininess;
      case 'd':
        current.opacity = _readScalar(value) ?? current.opacity;
      case 'tr':
        final transparency = _readScalar(value);
        if (transparency != null) current.opacity = 1.0 - transparency;
      case 'pr':
        current.roughness = _readScalar(value) ?? current.roughness;
      case 'pm':
        current.metallic = _readScalar(value) ?? current.metallic;
      case 'map_kd':
        current.diffuseTexture = _readTexture(value);
      case 'map_bump' || 'bump' || 'norm':
        current.normalTexture = _readTexture(value);
      case 'map_ke':
        current.emissiveTexture = _readTexture(value);
      case 'map_pr':
        current.roughnessTexture = _readTexture(value);
      case 'map_pm':
        current.metallicTexture = _readTexture(value);
    }
  }
  if (current != null) materials[current.name] = current.build();
  return materials;
}

class _MaterialBuilder {
  _MaterialBuilder(this.name);

  final String name;
  Vector3? diffuseColor;
  Vector3? emissiveColor;
  Vector3? specularColor;
  double? shininess;
  double? opacity;
  double? roughness;
  double? metallic;
  String? diffuseTexture;
  String? normalTexture;
  String? emissiveTexture;
  String? roughnessTexture;
  String? metallicTexture;

  ObjMaterial build() => ObjMaterial(
    name: name,
    diffuseColor: diffuseColor,
    emissiveColor: emissiveColor,
    specularColor: specularColor,
    shininess: shininess,
    opacity: opacity,
    roughness: roughness,
    metallic: metallic,
    diffuseTexture: diffuseTexture,
    normalTexture: normalTexture,
    emissiveTexture: emissiveTexture,
    roughnessTexture: roughnessTexture,
    metallicTexture: metallicTexture,
  );
}

// The number of arguments each texture map option takes at most. The
// vector options accept one to three numbers.
const Map<String, int> _mapOptionArguments = {
  '-blendu': 1,
  '-blendv': 1,
  '-boost': 1,
  '-bm': 1,
  '-cc': 1,
  '-clamp': 1,
  '-imfchan': 1,
  '-texres': 1,
  '-type': 1,
  '-mm': 2,
  '-o': 3,
  '-s': 3,
  '-t': 3,
};

int _firstBlank(String text, int from) {
  var i = from;
  while (i < text.length && text.codeUnitAt(i) > 0x20) {
    i++;
  }
  return i;
}

int _firstNonBlank(String text, int from) {
  var i = from;
  while (i < text.length && text.codeUnitAt(i) <= 0x20) {
    i++;
  }
  return i;
}

List<String> _words(String text) {
  final words = <String>[];
  var i = _firstNonBlank(text, 0);
  while (i < text.length) {
    final wordEnd = _firstBlank(text, i);
    words.add(text.substring(i, wordEnd));
    i = _firstNonBlank(text, wordEnd);
  }
  return words;
}

// One value sets all three channels. A leading non-number, such as the
// spectral and xyz forms, yields null.
Vector3? _readColor(String value) {
  final words = _words(value);
  if (words.isEmpty) return null;
  final r = double.tryParse(words[0]);
  if (r == null) return null;
  final g = words.length > 1 ? double.tryParse(words[1]) : null;
  final b = words.length > 2 ? double.tryParse(words[2]) : null;
  return Vector3(r, g ?? r, b ?? g ?? r);
}

// The last word, which skips flags such as the halo in `d -halo 0.5`.
double? _readScalar(String value) {
  final words = _words(value);
  if (words.isEmpty) return null;
  return double.tryParse(words.last);
}

// The file name after any leading map options, kept whole so a name with
// spaces survives.
String? _readTexture(String value) {
  var i = 0;
  while (i < value.length) {
    final wordEnd = _firstBlank(value, i);
    final arguments = _mapOptionArguments[value.substring(i, wordEnd)];
    if (arguments == null) break;
    i = _firstNonBlank(value, wordEnd);
    final vector = arguments == 3;
    for (var taken = 0; taken < arguments && i < value.length; taken++) {
      final argumentEnd = _firstBlank(value, i);
      final afterArgument = _firstNonBlank(value, argumentEnd);
      // A vector option stops early at the first non-number, and never
      // takes the last word, which is the file name.
      if (vector && taken > 0) {
        final isNumber =
            double.tryParse(value.substring(i, argumentEnd)) != null;
        if (!isNumber || afterArgument >= value.length) break;
      }
      i = afterArgument;
    }
  }
  final name = value.substring(i).trim();
  return name.isEmpty ? null : name;
}
