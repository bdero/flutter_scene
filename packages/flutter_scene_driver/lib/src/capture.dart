import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';

import 'frames.dart';

/// A PNG capture of one view.
class ViewCapture {
  /// Creates a capture.
  const ViewCapture({
    required this.viewId,
    required this.pngBytes,
    required this.width,
    required this.height,
  });

  /// The captured view.
  final int viewId;

  /// PNG-encoded pixels.
  final Uint8List pngBytes;

  /// Width in physical pixels.
  final int width;

  /// Height in physical pixels.
  final int height;
}

/// The render views of every open view, keyed by view id.
Map<int, RenderView> renderViews() => {
  for (final view in RendererBinding.instance.renderViews)
    view.flutterView.viewId: view,
};

/// Captures [viewId] at physical resolution after forcing a fresh frame, so
/// input sent just before is in the image. Works while the window is hidden.
Future<ViewCapture> captureView(int viewId) async {
  await pumpFrame();
  final view = renderViews()[viewId];
  if (view == null) throw ArgumentError('No view with id $viewId');
  // The root layer applies the device pixel ratio, so capturing the
  // physical bounds at ratio 1 yields a 1:1 image.
  // ignore: invalid_use_of_protected_member
  final layer = view.layer as OffsetLayer?;
  if (layer == null) throw StateError('View $viewId has not painted');
  final size = view.flutterView.physicalSize;
  final image = await layer.toImage(Offset.zero & size);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG encoding failed');
    return ViewCapture(
      viewId: viewId,
      pngBytes: data.buffer.asUint8List(),
      width: image.width,
      height: image.height,
    );
  } finally {
    image.dispose();
  }
}
