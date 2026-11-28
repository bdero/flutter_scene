part of '_gpu.dart';

/// Whether the active context creates 2D-array textures.
bool get supportsTextureArrays => _stub();

/// A [width] x [height] 2D-array texture of [layerCount] layers.
Texture createTexture2DArray(
  StorageMode storageMode,
  int width,
  int height,
  int layerCount, {
  PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
}) => _stub();

/// Whether [texture] is a 2D-array texture.
bool isTexture2DArray(Texture texture) => _stub();

/// The layers of a 2D-array [texture], or 1 for every other kind.
int textureLayerCount(Texture texture) => _stub();

/// Whether the active context creates 3D volumetric textures.
bool get supportsTexture3D => _stub();

/// Creates a [width] x [height] x [depth] 3D volumetric texture.
Texture createTexture3D(
  StorageMode storageMode,
  int width,
  int height,
  int depth, {
  PixelFormat format = PixelFormat.r8g8b8a8UNormInt,
  bool enableShaderWriteUsage = false,
}) => _stub();

/// Whether [texture] is a 3D volumetric texture.
bool isTexture3D(Texture texture) => _stub();

/// The depth slices of a 3D [texture], or 1 for every other kind.
int textureDepth(Texture texture) => _stub();
