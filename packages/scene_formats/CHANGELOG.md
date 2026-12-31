## 0.1.0

- `obj.dart` reads Wavefront OBJ meshes with `readObj` and MTL material libraries with `readMtl`.
- `stl.dart` reads binary and ASCII STL with `readStl` and writes both with `writeStlBinary` and `writeStlAscii`.
- `ply.dart` reads ASCII and binary PLY into typed columns with `readPly`, and into a mesh or point list with `readPlyMesh`.
- `usdz.dart` writes a scene as a USDZ package with `writeUsdz`, meshes at their world transforms with preview surface materials and textures.
- `stl.dart` writes a whole scene as one solid with `writeSceneStl`.
