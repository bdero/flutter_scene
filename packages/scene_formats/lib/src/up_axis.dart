import 'dart:typed_data';

/// The axis a mesh file treats as up.
///
/// Meshes in memory are Y-up. A reader given [z] rotates the file's
/// `(x, y, z)` to `(x, z, -y)`, and a writer given [z] applies the inverse.
/// Both are proper rotations, so triangle winding is preserved.
/// {@category Mesh formats}
enum UpAxis {
  /// +Y is up. No conversion.
  y,

  /// +Z is up, common in CAD and 3D printing files.
  z,
}

/// Rotates packed vec3s from Z-up to Y-up in place.
void rotateZUpToYUp(Float32List vectors) {
  for (var i = 0; i + 2 < vectors.length; i += 3) {
    final y = vectors[i + 1];
    vectors[i + 1] = vectors[i + 2];
    vectors[i + 2] = -y;
  }
}

/// Rotates packed vec3s from Y-up to Z-up in place.
void rotateYUpToZUp(Float32List vectors) {
  for (var i = 0; i + 2 < vectors.length; i += 3) {
    final y = vectors[i + 1];
    vectors[i + 1] = -vectors[i + 2];
    vectors[i + 2] = y;
  }
}
