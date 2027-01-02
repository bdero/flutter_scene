/// Bindings to the graphics shim. See `native/sn_abi.h` for the contract.
@DefaultAsset('package:scene_native/src/ffi.dart')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';

/// The ABI version these bindings were written against.
const int abiVersion = 5;

/// What [snApi] returns.
const int apiMetal = 1;
const int apiVulkan = 2;
const int apiD3D11 = 3;

typedef NativeCompletion = Void Function(Uint64 token, Int32 status);
typedef NativeReadback =
    Void Function(
      Uint64 token,
      Pointer<Uint8> bytes,
      Uint64 length,
      Int32 status,
    );

@Native<Uint32 Function()>(symbol: 'sn_abi_version', isLeaf: true)
external int snAbiVersion();

@Native<Uint32 Function()>(symbol: 'sn_api', isLeaf: true)
external int snApi();

@Native<Void Function(Pointer<Void>)>(symbol: 'sn_free', isLeaf: true)
external void snFree(Pointer<Void> memory);

@Native<Pointer<Void> Function()>(symbol: 'sn_device_create', isLeaf: true)
external Pointer<Void> snDeviceCreate();

@Native<Void Function(Pointer<Void>)>(symbol: 'sn_device_destroy', isLeaf: true)
external void snDeviceDestroy(Pointer<Void> device);

@Native<Void Function(Pointer<Void>, Pointer<Utf8>, Uint32)>(
  symbol: 'sn_device_name',
  isLeaf: true,
)
external void snDeviceName(
  Pointer<Void> device,
  Pointer<Utf8> out,
  int capacity,
);

@Native<Uint32 Function(Pointer<Void>, Uint64, Pointer<Pointer<Void>>)>(
  symbol: 'sn_buffer_create',
  isLeaf: true,
)
external int snBufferCreate(
  Pointer<Void> device,
  int size,
  Pointer<Pointer<Void>> contents,
);

@Native<Void Function(Pointer<Void>, Uint32)>(
  symbol: 'sn_buffer_release',
  isLeaf: true,
)
external void snBufferRelease(Pointer<Void> device, int buffer);

@Native<Void Function(Pointer<Void>, Pointer<Uint32>, Uint64)>(
  symbol: 'sn_buffer_sync',
  isLeaf: true,
)
external void snBufferSync(
  Pointer<Void> device,
  Pointer<Uint32> words,
  int count,
);

@Native<Uint32 Function(Pointer<Void>, Pointer<Uint32>)>(
  symbol: 'sn_texture_create',
  isLeaf: true,
)
external int snTextureCreate(Pointer<Void> device, Pointer<Uint32> words);

@Native<Void Function(Pointer<Void>, Uint32)>(
  symbol: 'sn_texture_release',
  isLeaf: true,
)
external void snTextureRelease(Pointer<Void> device, int texture);

@Native<
  Int32 Function(Pointer<Void>, Uint32, Uint32, Uint32, Pointer<Uint8>, Uint64)
>(symbol: 'sn_texture_write', isLeaf: true)
external int snTextureWrite(
  Pointer<Void> device,
  int texture,
  int mip,
  int slice,
  Pointer<Uint8> bytes,
  int length,
);

@Native<
  Int32 Function(
    Pointer<Void>,
    Uint32,
    Uint32,
    Uint32,
    Pointer<NativeFunction<NativeReadback>>,
    Uint64,
  )
>(symbol: 'sn_texture_read', isLeaf: true)
external int snTextureRead(
  Pointer<Void> device,
  int texture,
  int mip,
  int slice,
  Pointer<NativeFunction<NativeReadback>> callback,
  int token,
);

@Native<
  Uint32 Function(
    Pointer<Void>,
    Pointer<Uint8>,
    Uint64,
    Uint32,
    Pointer<Utf8>,
    Pointer<Utf8>,
    Uint32,
  )
>(symbol: 'sn_shader_create', isLeaf: true)
external int snShaderCreate(
  Pointer<Void> device,
  Pointer<Uint8> source,
  int length,
  int stage,
  Pointer<Utf8> entrypoint,
  Pointer<Utf8> error,
  int errorCapacity,
);

@Native<Void Function(Pointer<Void>, Uint32)>(
  symbol: 'sn_shader_release',
  isLeaf: true,
)
external void snShaderRelease(Pointer<Void> device, int shader);

@Native<Uint32 Function(Pointer<Void>, Pointer<Uint32>, Pointer<Utf8>, Uint32)>(
  symbol: 'sn_render_pipeline_create',
  isLeaf: true,
)
external int snRenderPipelineCreate(
  Pointer<Void> device,
  Pointer<Uint32> words,
  Pointer<Utf8> error,
  int errorCapacity,
);

@Native<Void Function(Pointer<Void>, Uint32)>(
  symbol: 'sn_render_pipeline_release',
  isLeaf: true,
)
external void snRenderPipelineRelease(Pointer<Void> device, int pipeline);

@Native<
  Int32 Function(
    Pointer<Void>,
    Pointer<Uint32>,
    Uint64,
    Pointer<NativeFunction<NativeCompletion>>,
    Uint64,
    Pointer<Utf8>,
    Uint32,
  )
>(symbol: 'sn_submit', isLeaf: true)
external int snSubmit(
  Pointer<Void> device,
  Pointer<Uint32> words,
  int count,
  Pointer<NativeFunction<NativeCompletion>> callback,
  int token,
  Pointer<Utf8> error,
  int errorCapacity,
);

@Native<
  Uint32 Function(
    Pointer<Void>,
    Pointer<Utf8>,
    Uint32,
    Uint32,
    Pointer<Utf8>,
    Uint32,
  )
>(symbol: 'sn_window_create', isLeaf: true)
external int snWindowCreate(
  Pointer<Void> device,
  Pointer<Utf8> title,
  int width,
  int height,
  Pointer<Utf8> error,
  int errorCapacity,
);

@Native<Void Function(Pointer<Void>, Uint32)>(
  symbol: 'sn_window_destroy',
  isLeaf: true,
)
external void snWindowDestroy(Pointer<Void> device, int window);

@Native<Void Function(Pointer<Void>, Uint32, Pointer<Uint32>)>(
  symbol: 'sn_window_metrics',
  isLeaf: true,
)
external void snWindowMetrics(
  Pointer<Void> device,
  int window,
  Pointer<Uint32> out,
);

@Native<Uint32 Function(Pointer<Void>, Uint32, Pointer<Uint32>, Uint32)>(
  symbol: 'sn_window_poll',
  isLeaf: true,
)
external int snWindowPoll(
  Pointer<Void> device,
  int window,
  Pointer<Uint32> out,
  int capacity,
);

@Native<
  Void Function(
    Pointer<Void>,
    Uint32,
    Pointer<NativeFunction<NativeCompletion>>,
    Uint64,
  )
>(symbol: 'sn_window_wait', isLeaf: true)
external void snWindowWait(
  Pointer<Void> device,
  int window,
  Pointer<NativeFunction<NativeCompletion>> callback,
  int token,
);
