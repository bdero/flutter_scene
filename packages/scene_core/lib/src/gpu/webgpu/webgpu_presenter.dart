/// Getting a WebGPU frame into Flutter as a `HostImage`, synchronously.
///
/// The same handoff the WebGL2 backend uses (`snapshotTextureSync` in
/// `web/gpu_context.dart`), because `Scene.render` draws the frame inside a
/// synchronous paint callback. The canvas's current texture is rendered,
/// submitted, and transferred out with `transferToImageBitmap`, which takes the
/// submitted contents and gives the canvas a fresh texture for the next frame.
library;

import 'dart:js_interop';

import 'package:web/web.dart' as web;
import '../api/_gpu.dart' show HostImage;
import '../web/host_images.dart';

import 'webgpu_device.dart';
import 'webgpu_interop.dart';

/// Owns the `OffscreenCanvas` frames are handed to Flutter through.
final class WebGpuPresenter {
  WebGpuPresenter(
    this.device, {
    void Function(GPUCommandBuffer)? submitBuffer,
    web.OffscreenCanvas? canvas,
  }) : _submitBuffer = submitBuffer,
       _canvas = canvas ?? web.OffscreenCanvas(1, 1) {
    final context = _canvas.getContext('webgpu');
    if (context == null) {
      throw StateError('OffscreenCanvas has no webgpu context.');
    }
    _context = context as GPUCanvasContext;
  }

  final WebGpuDevice device;
  final void Function(GPUCommandBuffer)? _submitBuffer;
  final web.OffscreenCanvas _canvas;
  late final GPUCanvasContext _context;
  bool _configured = false;
  bool _transferredSinceConfigure = false;
  bool _reconfigureAfterTransfer = false;

  GPURenderPassColorAttachment? _blitAttachment;
  GPURenderPassDescriptor? _blitDescriptor;

  void _submit(GPUCommandBuffer commandBuffer) {
    final custom = _submitBuffer;
    if (custom != null) {
      custom(commandBuffer);
    } else {
      device.device.queue.submit([commandBuffer].toJS);
    }
  }

  /// The canvas texture format frames are rendered in.
  String get format => device.preferredCanvasFormat;

  void _configure() {
    // Premultiplied, matching the linear-premultiplied contract the resolve
    // pass hands to Flutter.
    _context.configure(
      GPUCanvasConfiguration(
        device: device.device,
        format: format,
        alphaMode: 'premultiplied',
        viewFormats: ['$format-srgb'.toJS].toJS,
      ),
    );
    _configured = true;
    _transferredSinceConfigure = false;
  }

  void _resize(int width, int height) {
    if (_canvas.width != width || _canvas.height != height) {
      _canvas.width = width;
      _canvas.height = height;
      _configured = false;
    }
    if (!_configured) {
      _configure();
    }
  }

  static bool _isInvalidStateError(Object error) =>
      error.isA<web.DOMException>() &&
      (error as web.DOMException).name == 'InvalidStateError';

  GPUTexture _acquireCurrentTexture() {
    try {
      return _context.getCurrentTexture();
    } catch (error) {
      if (!_transferredSinceConfigure || !_isInvalidStateError(error)) {
        rethrow;
      }
      // Firefox (Gecko) clears a GPUCanvasContext's configuration on
      // OffscreenCanvas.transferToImageBitmap(). Detect that once and
      // reconfigure before subsequent frames instead of throwing each frame.
      // TODO(webgpu-firefox-transfer): the spec keeps the configuration across
      // a transfer; drop this once Firefox does.
      _configure();
      final texture = _context.getCurrentTexture();
      _reconfigureAfterTransfer = true;
      return texture;
    }
  }

  /// Clears a [width] by [height] frame to the given color and returns it as
  /// a `HostImage` without awaiting anything.
  HostImage clearToImageSync(
    int width,
    int height, {
    required double r,
    required double g,
    required double b,
    required double a,
  }) {
    _resize(width, height);
    final target = _acquireCurrentTexture();
    final encoder = device.device.createCommandEncoder();
    encoder
        .beginRenderPass(
          GPURenderPassDescriptor(
            colorAttachments: [
              GPURenderPassColorAttachment(
                view: target.createView(),
                clearValue: GPUColorDict(r: r, g: g, b: b, a: a),
                loadOp: 'clear',
                storeOp: 'store',
              ),
            ].toJS,
          ),
        )
        .end();
    _submit(encoder.finish());
    return _transferSync();
  }

  static const String _blitSource = r'''
@group(0) @binding(0) var source: texture_2d<f32>;

@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
  let p = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
  return vec4f(p * 2.0 - 1.0, 0.0, 1.0);
}

@fragment
fn fs(@builtin(position) position: vec4f) -> @location(0) vec4f {
  return textureLoad(source, vec2i(position.xy), 0);
}
''';

  late final GPUBindGroupLayout _blitLayout = device.device
      .createBindGroupLayout(
        _o({
          'entries': [
            {
              'binding': 0,
              'visibility': GPUShaderStage.fragment,
              // Accepts every float format, filterable or not.
              'texture': {'sampleType': 'unfilterable-float'},
            },
          ],
        }),
      );

  late final GPUShaderModule _blitModule = device.device.createShaderModule(
    _o({'code': _blitSource, 'label': 'flutter_scene present blit'}),
  );

  final Map<String, GPURenderPipeline> _blitPipelines = {};
  GPUTextureView? _cachedBlitSource;
  GPUBindGroup? _cachedBlitGroup;
  static final GPUColorDict _clearBlack = GPUColorDict(r: 0, g: 0, b: 0, a: 0);
  final Map<String, GPUTextureViewDescriptor> _viewDescriptors = {};

  GPUTextureViewDescriptor _viewDescriptor(String targetFormat) =>
      _viewDescriptors[targetFormat] ??= GPUTextureViewDescriptor(
        format: targetFormat,
      );

  GPUBindGroup _blitGroupFor(GPUTextureView source) {
    if (identical(_cachedBlitSource, source)) return _cachedBlitGroup!;
    final group = device.device.createBindGroup(
      GPUBindGroupDescriptor(
        layout: _blitLayout,
        entries: [GPUBindGroupEntry(binding: 0, resource: source)].toJS,
      ),
    );
    _cachedBlitSource = source;
    _cachedBlitGroup = group;
    return group;
  }

  GPURenderPipeline _blitPipeline(String targetFormat) =>
      _blitPipelines[targetFormat] ??= device.device.createRenderPipeline(
        _o({
          'layout': device.device.createPipelineLayout(
            _o({
              'bindGroupLayouts': [_blitLayout],
            }),
          ),
          'vertex': {'module': _blitModule, 'entryPoint': 'vs'},
          'fragment': {
            'module': _blitModule,
            'entryPoint': 'fs',
            'targets': [
              {'format': targetFormat},
            ],
          },
          'primitive': {'topology': 'triangle-list'},
        }),
      );

  /// Copies [source], a single-level 2D view of a [width] by [height] color
  /// texture, to a frame and returns it as a `HostImage` without awaiting
  /// anything.
  ///
  /// The bytes cross unchanged, rows top-down: an sRGB [source] is drawn
  /// through an sRGB view of the canvas so the decode on load is undone on
  /// store, and the canvas format's channel order is the canvas's concern.
  HostImage blitToImageSync(
    GPUTextureView source,
    int width,
    int height, {
    required bool srgb,
  }) => _wrapSync(blitToBitmapSync(source, width, height, srgb: srgb));

  /// [blitToImageSync]'s frame as an `ImageBitmap`, for a consumer outside
  /// Flutter.
  web.ImageBitmap blitToBitmapSync(
    GPUTextureView source,
    int width,
    int height, {
    required bool srgb,
  }) {
    _resize(width, height);
    final targetFormat = srgb ? '$format-srgb' : format;
    final target = _acquireCurrentTexture().createView(
      _viewDescriptor(targetFormat),
    );
    final group = _blitGroupFor(source);
    final attachment = _blitAttachment;
    final GPURenderPassDescriptor descriptor;
    if (attachment == null) {
      final created = GPURenderPassColorAttachment(
        view: target,
        loadOp: 'clear',
        storeOp: 'store',
        clearValue: _clearBlack,
      );
      _blitAttachment = created;
      descriptor = _blitDescriptor = GPURenderPassDescriptor(
        colorAttachments: [created].toJS,
      );
    } else {
      attachment.view = target;
      descriptor = _blitDescriptor!;
    }
    final encoder = device.device.createCommandEncoder();
    encoder.beginRenderPass(descriptor)
      ..setPipeline(_blitPipeline(targetFormat))
      ..setBindGroup(0, group)
      ..draw(3)
      ..end();
    _submit(encoder.finish());
    return _transferBitmapSync();
  }

  // The contexts of page canvases that show frames directly, in extended
  // range.
  final Expando<GPUCanvasContext> _pageContexts = Expando('page canvas');

  /// Whether [canvas] shows its frames through [blitToPageCanvas].
  bool showsDirectly(web.HTMLCanvasElement canvas) =>
      _pageContexts[canvas] != null;

  /// Draws [source], a single-level 2D view of a [width] by [height] color
  /// texture, straight onto [canvas] as a half-float frame in extended
  /// range, so values above 1 come out brighter than display white.
  ///
  /// Returns false, having drawn nothing, when [canvas] already shows frames
  /// through another kind of context, which it cannot change.
  bool blitToPageCanvas(
    GPUTextureView source,
    int width,
    int height,
    web.HTMLCanvasElement canvas,
  ) {
    if (canvas.width != width) canvas.width = width;
    if (canvas.height != height) canvas.height = height;
    var context = _pageContexts[canvas];
    if (context == null) {
      final created = canvas.getContext('webgpu');
      if (created == null) return false;
      context = _pageContexts[canvas] = created as GPUCanvasContext;
      context.configure(
        GPUCanvasConfiguration(
          device: device.device,
          format: _extendedRangeFormat,
          alphaMode: 'premultiplied',
          // Without it the canvas clips at display white.
          toneMapping: _o({'mode': 'extended'}),
        ),
      );
    }
    final encoder = device.device.createCommandEncoder();
    encoder.beginRenderPass(
        GPURenderPassDescriptor(
          colorAttachments: [
            GPURenderPassColorAttachment(
              view: context.getCurrentTexture().createView(),
              loadOp: 'clear',
              storeOp: 'store',
              clearValue: _clearBlack,
            ),
          ].toJS,
        ),
      )
      ..setPipeline(_blitPipeline(_extendedRangeFormat))
      ..setBindGroup(0, _blitGroupFor(source))
      ..draw(3)
      ..end();
    _submit(encoder.finish());
    return true;
  }

  static const String _extendedRangeFormat = 'rgba16float';

  web.ImageBitmap _transferBitmapSync() {
    final bitmap = _canvas.transferToImageBitmap();
    _transferredSinceConfigure = true;
    if (_reconfigureAfterTransfer) {
      _configured = false;
    }
    return bitmap;
  }

  HostImage _transferSync() => _wrapSync(_transferBitmapSync());

  HostImage _wrapSync(web.ImageBitmap bitmap) =>
      webHostImages.fromImageBitmap(bitmap);

  static JSObject _o(Map<String, Object?> fields) =>
      fields.jsify()! as JSObject;

  void dispose() {
    if (_configured) {
      _context.unconfigure();
      _configured = false;
    }
    _transferredSinceConfigure = false;
    _cachedBlitSource = null;
    _cachedBlitGroup = null;
    _blitAttachment = null;
    _blitDescriptor = null;
  }
}
