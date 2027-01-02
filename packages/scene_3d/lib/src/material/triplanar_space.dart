/// The space a triplanar mapping is fixed in (see
/// `PhysicallyBasedMaterial.triplanarSpace`).
/// {@category Materials}
enum TriplanarSpace {
  /// The world. Textures line up across meshes that touch, which suits
  /// terrain and level geometry, and slide across a mesh that moves.
  world,

  /// The mesh's own space. The textures follow a mesh as it moves, each
  /// instance of an instanced mesh, and a skinned or morphed mesh from its
  /// rest pose. They stretch with a scale that differs along the axes.
  object,
}
