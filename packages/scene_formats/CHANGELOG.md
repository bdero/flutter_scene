## Unreleased

- `point_cloud.dart` reads PLY, PCD, XYZ and LAS point clouds with `readPointCloud`, under a point budget and recentered in double precision, and `loadPointCloud` readies one for a `PointsComponent`.

## 0.1.1

- Add an example.

## 0.1.0

- `stl.dart` writes binary and ASCII STL with `writeStlBinary` and `writeStlAscii`, and a whole scene as one solid with `writeSceneStl`.
- `ply.dart` reads a PLY file into a mesh or point list with `readPlyMesh`.
- `usdz.dart` writes a scene as a USDZ package with `writeUsdz`, meshes at their world transforms with preview surface materials and textures.

## 0.1.0-dev.1

- `obj.dart` reads Wavefront OBJ meshes with `readObj` and MTL material libraries with `readMtl`.
- `stl.dart` reads binary and ASCII STL with `readStl`.
- `ply.dart` reads ASCII and binary PLY into typed columns with `readPly`.
