# The settings the shader tools' WebAssembly modules share (scenec and
# flutter_scene_tint).
#
# A module is an ES module whose default export makes an instance. Its `main`
# runs once per callMain, reading and writing the instance's own files.
add_compile_options(-Oz -DNDEBUG)
set(SCENE_WASM_LINK_OPTIONS
  -Oz
  -sMODULARIZE=1
  -sEXPORT_ES6=1
  -sENVIRONMENT=web,worker,node
  # A strict content security policy forbids eval.
  -sDYNAMIC_EXECUTION=0
  -sALLOW_MEMORY_GROWTH=1
  # A resizable buffer, which TextDecoder refuses to read.
  -sGROWABLE_ARRAYBUFFERS=0
  -sINITIAL_MEMORY=33554432
  # Both tools recurse deeply on a large shader.
  -sSTACK_SIZE=8388608
  -sINVOKE_RUN=0
  -sEXIT_RUNTIME=0
  -sEXPORTED_RUNTIME_METHODS=callMain,FS
  -sFORCE_FILESYSTEM=1)
