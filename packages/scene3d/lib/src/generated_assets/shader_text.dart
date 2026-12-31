/// Shrinking shader source text for a target that fetches it.
library;

/// [source] (GLSL or WGSL) without its indentation, blank lines and comment
/// lines.
///
/// Every remaining line is kept whole and on its own line, so a preprocessor
/// directive still ends where it did and nothing that reads the text by
/// pattern sees a token change.
String stripShaderText(String source) {
  final out = StringBuffer();
  for (final line in source.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('//')) continue;
    out
      ..write(trimmed)
      ..write('\n');
  }
  return out.toString();
}
