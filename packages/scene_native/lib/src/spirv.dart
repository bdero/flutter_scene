/// The little of SPIR-V the native backend has to read.
library;

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart';

const int _opTypeImage = 25;
const int _opTypeSampledImage = 27;
const int _opTypePointer = 32;
const int _opVariable = 59;
const int _opDecorate = 71;
const int _decorationBinding = 33;

/// The kind of texture each binding of a SPIR-V module samples.
///
/// A shader bundle's reflection names a texture's binding and not whether it
/// is 2D, a cube, an array or a volume, which a Vulkan pipeline layout does
/// not need but the texture bound by default does.
Map<int, TextureType> spirvSampledTypes(List<int> bytes) {
  final types = <int, TextureType>{};
  if (bytes.length < 20) return types;
  int word(int index) {
    final at = index * 4;
    return bytes[at] |
        (bytes[at + 1] << 8) |
        (bytes[at + 2] << 16) |
        (bytes[at + 3] << 24);
  }

  final count = bytes.length ~/ 4;
  final images = <int, TextureType>{};
  final aliases = <int, int>{};
  final variables = <int, int>{};
  final bindings = <int, int>{};
  // The header is five words.
  for (var at = 5; at < count;) {
    final head = word(at);
    final length = head >> 16;
    if (length == 0 || at + length > count) break;
    switch (head & 0xFFFF) {
      case _opTypeImage:
        final dimension = word(at + 3);
        final arrayed = word(at + 5) != 0;
        images[word(at + 1)] = switch (dimension) {
          3 => TextureType.textureCube,
          2 => TextureType.texture3D,
          _ => arrayed ? TextureType.texture2DArray : TextureType.texture2D,
        };
      case _opTypeSampledImage:
        aliases[word(at + 1)] = word(at + 2);
      case _opTypePointer:
        aliases[word(at + 1)] = word(at + 3);
      case _opVariable:
        variables[word(at + 2)] = word(at + 1);
      case _opDecorate when word(at + 2) == _decorationBinding:
        bindings[word(at + 1)] = word(at + 3);
    }
    at += length;
  }
  for (final MapEntry(key: variable, value: binding) in bindings.entries) {
    // A variable's type is a pointer to a sampled image of an image.
    var type = variables[variable];
    for (var hops = 0; type != null && hops < 4; hops++) {
      final image = images[type];
      if (image != null) {
        types[binding] = image;
        break;
      }
      type = aliases[type];
    }
  }
  return types;
}
