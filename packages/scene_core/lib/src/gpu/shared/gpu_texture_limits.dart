/// The active context's texture size limits.
///
/// [maxArrayLayers] and [maxSize3D] are 0 where the context has no texture of
/// that kind. They are null where the backend cannot say, which is temporary
/// and the case on native platforms until Flutter GPU reports them.
/// {@category Rendering}
final class GpuTextureLimits {
  const GpuTextureLimits({
    required this.maxSize2D,
    required this.maxArrayLayers,
    required this.maxSize3D,
  });

  /// The longest side of a 2D texture, and of each layer of a 2D-array
  /// texture. A backend that has to find it by trying answers no more than
  /// 8192.
  final int maxSize2D;

  /// The most layers of a 2D-array texture.
  final int? maxArrayLayers;

  /// The longest side of a 3D texture.
  final int? maxSize3D;

  @override
  String toString() =>
      'GpuTextureLimits(size2D: $maxSize2D, arrayLayers: $maxArrayLayers, '
      'size3D: $maxSize3D)';
}
