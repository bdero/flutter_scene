import 'dart:io';

/// Makes the engine package the working directory. Tests read its shaders,
/// assets and build hook by path, and those live beside its library.
void enterEngineRoot() {
  for (final candidate in ['../scene_world_3d', 'packages/scene_world_3d']) {
    final engine = Directory(candidate);
    if (!engine.existsSync()) continue;
    Directory.current = engine;
    return;
  }
}
