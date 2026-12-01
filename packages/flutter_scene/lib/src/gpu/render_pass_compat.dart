import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/material/blend_state.dart';
import 'package:flutter_scene/src/render/draw_recorder.dart';
import 'package:flutter_scene/src/render/render_stats.dart';

void bindVertexBufferCompat(
  gpu.RenderPass pass,
  gpu.BufferView bufferView,
  int vertexCount, {
  int slot = 0,
}) {
  try {
    (pass as dynamic).bindVertexBuffer(bufferView, slot: slot);
  } on NoSuchMethodError {
    (pass as dynamic).bindVertexBuffer(bufferView, vertexCount);
  }
}

void bindIndexBufferCompat(
  gpu.RenderPass pass,
  gpu.BufferView bufferView,
  gpu.IndexType indexType,
  int indexCount,
) {
  try {
    (pass as dynamic).bindIndexBuffer(bufferView, indexType);
  } on NoSuchMethodError {
    (pass as dynamic).bindIndexBuffer(bufferView, indexType, indexCount);
  }
}

// Every engine draw funnels through these two, so the frame counters are
// kept here rather than in each encoder.
void _countDraw(int vertexCount, int instanceCount, {required bool indexed}) {
  activeRenderCounters.draws++;
  activeRenderCounters.instances += instanceCount;
  activeRenderCounters.vertices += vertexCount * instanceCount;
  activeDrawRecorder?.onDraw(vertexCount, instanceCount, indexed: indexed);
}

void drawCompat(gpu.RenderPass pass, int vertexCount, {int instanceCount = 1}) {
  _countDraw(vertexCount, instanceCount, indexed: false);
  if (instanceCount != 1) {
    (pass as dynamic).draw(vertexCount, instanceCount: instanceCount);
    return;
  }
  try {
    (pass as dynamic).draw(vertexCount);
  } on NoSuchMethodError {
    (pass as dynamic).draw();
  }
}

void drawIndexedCompat(
  gpu.RenderPass pass,
  int indexCount, {
  int instanceCount = 1,
}) {
  _countDraw(indexCount, instanceCount, indexed: true);
  if (instanceCount != 1) {
    (pass as dynamic).drawIndexed(indexCount, instanceCount: instanceCount);
    return;
  }
  try {
    (pass as dynamic).drawIndexed(indexCount);
  } on NoSuchMethodError {
    (pass as dynamic).draw();
  }
}

gpu.BlendOperation? _nativeBlendOpByName(String name) {
  for (final op in gpu.BlendOperation.values) {
    if (op.name == name) return op;
  }
  return null;
}

final gpu.BlendOperation? _nativeMinBlendOp = _nativeBlendOpByName('min');
final gpu.BlendOperation? _nativeMaxBlendOp = _nativeBlendOpByName('max');

/// Whether the active backend natively supports hardware `min`/`max` blend
/// operations (WebGL2/WebGPU shims, or Flutter GPU once it exposes them).
///
/// When false, `.fmat` `blending: min|max` materials emulate the operation
/// against the scene-color snapshot in the shader with replace blending so
/// output matches across every backend.
// TODO(flutter-gpu-blend-minmax): once flutter_gpu exposes BlendOperation.min
// and BlendOperation.max, this automatically becomes true on native and skips
// the scene-color snapshot emulation path.
bool get supportsNativeMinMaxBlend =>
    kIsWeb || (_nativeMinBlendOp != null && _nativeMaxBlendOp != null);

bool? _supportsExtendedColorBlendEquation;
bool _warnedUnsupportedNativeMinMax = false;

gpu.BlendOperation _toGpuBlendOp(MaterialBlendOperation op) => switch (op) {
  MaterialBlendOperation.add => gpu.BlendOperation.add,
  MaterialBlendOperation.subtract => gpu.BlendOperation.subtract,
  MaterialBlendOperation.reverseSubtract => gpu.BlendOperation.reverseSubtract,
  MaterialBlendOperation.min => _nativeMinBlendOp ?? gpu.BlendOperation.add,
  MaterialBlendOperation.max => _nativeMaxBlendOp ?? gpu.BlendOperation.add,
};

/// Applies [state] to [pass] for [colorAttachmentIndex].
///
/// Uses standard `setColorBlendEquation` for add/subtract/reverseSubtract,
/// routes min/max through the WebGL2/WebGPU shim extension (cached once),
/// switches to replace color blending (preserving alpha) when
/// [emulateMinMaxInShader] is true on backends without native min/max, and
/// leaves the destination untouched when [noSnapshotDestinationPreserving] is
/// true (an emulated min/max pass with no scene snapshot, such as a mirror).
void applyMaterialBlendState(
  gpu.RenderPass pass,
  MaterialBlendState state, {
  int colorAttachmentIndex = 0,
  bool emulateMinMaxInShader = false,
  bool noSnapshotDestinationPreserving = false,
}) {
  final srcColor = state.sourceColorFactor.toGpuBlendFactor();
  final dstColor = state.destinationColorFactor.toGpuBlendFactor();
  final srcAlpha = state.sourceAlphaFactor.toGpuBlendFactor();
  final dstAlpha = state.destinationAlphaFactor.toGpuBlendFactor();
  final needsExtended =
      state.colorOperation == MaterialBlendOperation.min ||
      state.colorOperation == MaterialBlendOperation.max ||
      state.alphaOperation == MaterialBlendOperation.min ||
      state.alphaOperation == MaterialBlendOperation.max;
  if (needsExtended) {
    final canExtend = _supportsExtendedColorBlendEquation;
    if (canExtend != false) {
      try {
        (pass as dynamic).setExtendedColorBlendEquation(
          colorOp: state.colorOperation.index,
          alphaOp: state.alphaOperation.index,
          srcColor: srcColor,
          dstColor: dstColor,
          srcAlpha: srcAlpha,
          dstAlpha: dstAlpha,
          colorAttachmentIndex: colorAttachmentIndex,
        );
        _supportsExtendedColorBlendEquation = true;
        return;
      } on NoSuchMethodError {
        _supportsExtendedColorBlendEquation = false;
      }
    }
    if (!supportsNativeMinMaxBlend) {
      if (emulateMinMaxInShader) {
        // The shader already computed min/max against scene_opaque_color; write
        // the combined RGB directly while preserving destination alpha.
        pass.setColorBlendEquation(
          gpu.ColorBlendEquation(
            colorBlendOperation: gpu.BlendOperation.add,
            sourceColorBlendFactor: gpu.BlendFactor.one,
            destinationColorBlendFactor: gpu.BlendFactor.zero,
            alphaBlendOperation: gpu.BlendOperation.add,
            sourceAlphaBlendFactor: gpu.BlendFactor.zero,
            destinationAlphaBlendFactor: gpu.BlendFactor.one,
          ),
          colorAttachmentIndex: colorAttachmentIndex,
        );
        return;
      }
      if (noSnapshotDestinationPreserving) {
        // No scene snapshot is bound (e.g. planar reflection or sub-scene);
        // leave destination pixels untouched rather than additive white boxes.
        pass.setColorBlendEquation(
          gpu.ColorBlendEquation(
            colorBlendOperation: gpu.BlendOperation.add,
            sourceColorBlendFactor: gpu.BlendFactor.zero,
            destinationColorBlendFactor: gpu.BlendFactor.one,
            alphaBlendOperation: gpu.BlendOperation.add,
            sourceAlphaBlendFactor: gpu.BlendFactor.zero,
            destinationAlphaBlendFactor: gpu.BlendFactor.one,
          ),
          colorAttachmentIndex: colorAttachmentIndex,
        );
        return;
      }
      if (!_warnedUnsupportedNativeMinMax) {
        _warnedUnsupportedNativeMinMax = true;
        debugPrint(
          'flutter_scene: native backend does not expose hardware min/max '
          'blend operations; falling back to add for non-.fmat MaterialBlendState. '
          'Use `.fmat` `blending: min` or `blending: max` for cross-backend '
          'emulation.',
        );
      }
    }
  }
  pass.setColorBlendEquation(
    gpu.ColorBlendEquation(
      colorBlendOperation: _toGpuBlendOp(state.colorOperation),
      sourceColorBlendFactor: srcColor,
      destinationColorBlendFactor: dstColor,
      alphaBlendOperation: _toGpuBlendOp(state.alphaOperation),
      sourceAlphaBlendFactor: srcAlpha,
      destinationAlphaBlendFactor: dstAlpha,
    ),
    colorAttachmentIndex: colorAttachmentIndex,
  );
}
