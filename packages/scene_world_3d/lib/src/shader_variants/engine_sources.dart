/// The `.fmat` source paths of the engine's own material types.
///
/// Apart from the materials so the build, which cannot import them, names the
/// same sources.
library;

// TODO(shader-variants-standard-fmat): these name the sources the standard,
// physical and unlit shaders are generated from once each comes from one.
const String physicallyBasedSourcePath =
    'packages/scene_world_3d/assets/materials/physically_based.fmat';
const String unlitSourcePath =
    'packages/scene_world_3d/assets/materials/unlit.fmat';
const String shadowCatcherSourcePath =
    'packages/scene_world_3d/assets/materials/shadow_catcher.fmat';

/// The sources the physical shaders are built from today.
const String physicalOpaqueSourcePath =
    'packages/scene_world_3d/assets/materials/physical_opaque.fmat';
const String physicalTransmissionSourcePath =
    'packages/scene_world_3d/assets/materials/physical_transmission.fmat';

/// The id of the material bundle the engine builds them into.
const String physicalMaterialBundleId = 'physical';
