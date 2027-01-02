/// The `.fmat` source paths of the engine's own material types.
///
/// Apart from the materials so the build, which cannot import them, names the
/// same sources.
library;

// TODO(shader-variants-standard-fmat): these name the sources the standard,
// physical and unlit shaders are generated from once each comes from one.
const String physicallyBasedSourcePath =
    'packages/scene_3d/assets/materials/physically_based.fmat';
const String unlitSourcePath = 'packages/scene_3d/assets/materials/unlit.fmat';
const String shadowCatcherSourcePath =
    'packages/scene_3d/assets/materials/shadow_catcher.fmat';

/// The ground of a terrain, without and with painted holes.
const String terrainSourcePath =
    'packages/scene_3d/assets/materials/terrain.fmat';
const String terrainCutoutSourcePath =
    'packages/scene_3d/assets/materials/terrain_cutout.fmat';

/// The stylized materials, cel shading with its outline, material capture
/// and the two debug looks.
const String toonSourcePath = 'packages/scene_3d/assets/materials/toon.fmat';
const String toonOutlineSourcePath =
    'packages/scene_3d/assets/materials/toon_outline.fmat';
const String matcapSourcePath =
    'packages/scene_3d/assets/materials/matcap.fmat';
const String normalDebugSourcePath =
    'packages/scene_3d/assets/materials/debug_normal.fmat';
const String depthDebugSourcePath =
    'packages/scene_3d/assets/materials/debug_depth.fmat';

/// The sources the physical shaders are built from today.
const String physicalOpaqueSourcePath =
    'packages/scene_3d/assets/materials/physical_opaque.fmat';
const String physicalTransmissionSourcePath =
    'packages/scene_3d/assets/materials/physical_transmission.fmat';

/// The id of the material bundle the engine builds them into.
const String physicalMaterialBundleId = 'physical';

/// The id of the material bundle the engine builds the terrain shaders into.
const String terrainMaterialBundleId = 'terrain';

/// The id of the material bundle the engine builds the stylized materials
/// into.
const String stylizedMaterialBundleId = 'stylized';

/// Every stylized material source.
const List<String> stylizedSourcePaths = [
  toonSourcePath,
  toonOutlineSourcePath,
  matcapSourcePath,
  normalDebugSourcePath,
  depthDebugSourcePath,
];
