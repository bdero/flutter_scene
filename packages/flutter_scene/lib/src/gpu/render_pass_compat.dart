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

gpu.BlendOperation _toGpuBlendOp(MaterialBlendOperation op) => switch (op) {
  MaterialBlendOperation.add => gpu.BlendOperation.add,
  MaterialBlendOperation.subtract => gpu.BlendOperation.subtract,
  MaterialBlendOperation.reverseSubtract => gpu.BlendOperation.reverseSubtract,
  // TODO(flutter-gpu-blend-minmax): wire native min/max directly once
  // flutter_gpu exposes BlendOperation.min and BlendOperation.max.
  MaterialBlendOperation.min =>
    _nativeBlendOpByName('min') ?? gpu.BlendOperation.add,
  MaterialBlendOperation.max =>
    _nativeBlendOpByName('max') ?? gpu.BlendOperation.add,
};

/// Applies [state] to [pass] for [colorAttachmentIndex].
///
/// Uses standard `setColorBlendEquation` for add/subtract/reverseSubtract, and
/// routes min/max through the WebGL2/WebGPU shim extension (falling back to a
/// dynamic native enum probe on Impeller).
void applyMaterialBlendState(
  gpu.RenderPass pass,
  MaterialBlendState state, {
  int colorAttachmentIndex = 0,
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
      return;
    } on NoSuchMethodError {
      // Native Impeller render pass falls through to standard equation probe.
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
