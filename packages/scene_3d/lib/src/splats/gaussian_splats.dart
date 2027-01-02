import 'dart:math' as math;
import 'dart:typed_data';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/frame_transients.dart'
    show markUpload, uploadHasLanded;
import 'package:scene_3d/src/splats/splat_codec.dart';
import 'package:scene_3d/src/splats/splat_container_formats.dart'
    deferred as containers
    show containerSplatDecodeTask;
import 'package:scene_3d/src/splats/splat_data.dart';
import 'package:scene_3d/src/splats/splat_decode_task.dart';
import 'package:scene_3d/src/splats/splat_sog.dart' show sogImageNames;
import 'package:scene_3d/src/workers/decode_task.dart';

/// A loaded Gaussian splat set, the decoded arrays plus the GPU textures the
/// splat shaders fetch from.
///
/// Load one with [fromAsset] or [fromBytes] (decoded and packed on a
/// background isolate), or build one procedurally with [fromData], then
/// attach it through a `SplatComponent`.
///
/// The GPU textures are created lazily on first draw, so a `GaussianSplats`
/// can be constructed before `Scene.initializeStaticResources` completes.
/// {@category Gaussian splatting}
class GaussianSplats {
  GaussianSplats._(PackedSplats packed, SplatColorSpace? colorSpace)
    : colorSpace =
          colorSpace ??
          packed.fileColorSpace ??
          SplatColorSpace.displayReferred,
      data = packed.data,
      isOrderedByImportance = packed.orderedByImportance,
      stride = packed.stride,
      paramsWidth = packed.paramsWidth,
      paramsHeight = packed.paramsHeight,
      shWidth = packed.shWidth,
      shHeight = packed.shHeight,
      shStride = packed.shStride,
      _paramsTexels = packed.paramsTexels,
      _shTexels = packed.shTexels {
    bounds = data.computeBounds();
  }

  /// Wraps an already-decoded-and-packed splat set. Takes the internal
  /// packer output, so it is not application API.
  @internal
  factory GaussianSplats.fromPacked(
    PackedSplats packed, {
    SplatColorSpace colorSpace = SplatColorSpace.displayReferred,
  }) => GaussianSplats._(packed, colorSpace);

  /// Packs [data] (procedurally constructed splats) synchronously on the
  /// calling thread.
  ///
  /// Procedural colors are usually already linear, so [colorSpace] defaults
  /// to [SplatColorSpace.linear]. For large captured sets prefer [fromBytes],
  /// which decodes and packs off-thread.
  ///
  /// The splats keep the order given unless [orderByImportance] is set,
  /// which a set needs for `SplatComponent.maxSplats` and
  /// `SplatComponent.lodPixelSize` to thin it.
  factory GaussianSplats.fromData(
    SplatData data, {
    SplatColorSpace colorSpace = SplatColorSpace.linear,
    bool orderByImportance = false,
  }) => GaussianSplats._(
    packSplats(
      orderByImportance ? orderSplatsByImportance(data) : data,
      orderedByImportance: orderByImportance,
    ),
    colorSpace,
  );

  /// Loads and decodes a splat file from the asset bundle.
  ///
  /// The format is sniffed from the file's leading bytes, falling back to
  /// the asset's extension; pass [format] to override. See [SplatFormat] for
  /// what loads. A SOG may be its `.sog` bundle or its loose `meta.json`,
  /// whose images are then loaded from beside it. Decoding and packing run
  /// on a background isolate.
  ///
  /// [colorSpace] says how the colors map into the linear pipeline. Left
  /// null, it is what the file states (a glTF does), else display-referred,
  /// the convention of trained captures.
  static Future<GaussianSplats> fromAsset(
    String assetPath, {
    SplatFormat? format,
    double alphaCullThreshold = 1.0 / 255.0,
    int maxShDegree = 2,
    SplatColorSpace? colorSpace,
  }) => _loadAsset(
    assetPath,
    format: format,
    alphaCullThreshold: alphaCullThreshold,
    maxShDegree: maxShDegree,
    colorSpace: colorSpace,
    mirrorZ: false,
  );

  /// Like [fromAsset], reflecting the set across its local `z = 0` plane on
  /// decode. Loads splat files referenced by legacy left-handed `.fscene`
  /// documents; not application API.
  @internal
  static Future<GaussianSplats> fromLegacyLeftHandedAsset(String assetPath) =>
      _loadAsset(
        assetPath,
        alphaCullThreshold: 1.0 / 255.0,
        maxShDegree: 2,
        colorSpace: SplatColorSpace.displayReferred,
        mirrorZ: true,
      );

  static Future<GaussianSplats> _loadAsset(
    String assetPath, {
    SplatFormat? format,
    required double alphaCullThreshold,
    required int maxShDegree,
    required SplatColorSpace? colorSpace,
    required bool mirrorZ,
    int stride = 1,
  }) async {
    final data = await defaultAssetSource.load(assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    // A loose SOG is its meta.json, which names the images beside it.
    Map<String, Uint8List>? files;
    if (assetPath.toLowerCase().endsWith('.json')) {
      final directory = assetPath.substring(0, assetPath.lastIndexOf('/') + 1);
      files = {'meta.json': bytes};
      await Future.wait([
        for (final name in sogImageNames(bytes))
          defaultAssetSource.load('$directory$name').then((image) {
            files![name.split('/').last] = image.buffer.asUint8List(
              image.offsetInBytes,
              image.lengthInBytes,
            );
          }),
      ]);
    }
    return _decode(
      bytes,
      format: format ?? splatFormatOfPath(assetPath),
      files: files,
      stride: stride,
      alphaCullThreshold: alphaCullThreshold,
      maxShDegree: maxShDegree,
      colorSpace: colorSpace,
      mirrorZ: mirrorZ,
    );
  }

  /// Loads a splat file from the asset bundle in two passes, a coarse one
  /// that arrives early and then the whole set. See [passesFromBytes].
  static Stream<GaussianSplats> passesFromAsset(
    String assetPath, {
    SplatFormat? format,
    int coarseStride = 16,
    double alphaCullThreshold = 1.0 / 255.0,
    int maxShDegree = 2,
    SplatColorSpace? colorSpace,
  }) async* {
    final passes = [
      for (final stride in [coarseStride, 1])
        _loadAsset(
          assetPath,
          format: format,
          alphaCullThreshold: alphaCullThreshold,
          maxShDegree: maxShDegree,
          colorSpace: colorSpace,
          mirrorZ: false,
          stride: stride,
        ),
    ];
    yield* _inOrder(passes);
  }

  /// Decodes splat file [bytes] in two passes, so a large capture shows
  /// something long before it has finished loading.
  ///
  /// The first set holds one splat in every [coarseStride], drawn larger to
  /// cover for the rest ([coverageScale]), and the second holds them all.
  /// Both decode at once on background isolates. In the uncompressed
  /// layouts the coarse pass skips the splats it drops without reading them,
  /// so it takes about a [coarseStride]th of the time. When the whole set is
  /// ready first, it is the only one.
  ///
  /// `SplatComponent.fromPasses` draws each pass as it arrives.
  static Stream<GaussianSplats> passesFromBytes(
    Uint8List bytes, {
    SplatFormat? format,
    int coarseStride = 16,
    double alphaCullThreshold = 1.0 / 255.0,
    int maxShDegree = 2,
    SplatColorSpace? colorSpace,
  }) => _inOrder([
    for (final stride in [coarseStride, 1])
      _decode(
        bytes,
        format: format,
        alphaCullThreshold: alphaCullThreshold,
        maxShDegree: maxShDegree,
        colorSpace: colorSpace,
        mirrorZ: false,
        stride: stride,
      ),
  ]);

  // Yields the coarse pass and then the whole set, or the whole set alone
  // when it lands first.
  static Stream<GaussianSplats> _inOrder(
    List<Future<GaussianSplats>> passes,
  ) async* {
    final whole = passes.last;
    var wholeLanded = false;
    // A failure surfaces from the await below, not as an unhandled error.
    whole.then<void>((_) => wholeLanded = true, onError: (Object _) {});
    final coarse = await passes.first;
    if (!wholeLanded) yield coarse;
    yield await whole;
  }

  /// Decodes splat file [bytes] on a background isolate.
  ///
  /// The format is sniffed from the leading bytes; [format] names it for
  /// the headerless `.splat` layout or to override. [colorSpace] is as in
  /// [fromAsset].
  static Future<GaussianSplats> fromBytes(
    Uint8List bytes, {
    SplatFormat? format,
    double alphaCullThreshold = 1.0 / 255.0,
    int maxShDegree = 2,
    SplatColorSpace? colorSpace,
  }) => _decode(
    bytes,
    format: format,
    alphaCullThreshold: alphaCullThreshold,
    maxShDegree: maxShDegree,
    colorSpace: colorSpace,
    mirrorZ: false,
  );

  static Future<GaussianSplats> _decode(
    Uint8List bytes, {
    SplatFormat? format,
    required double alphaCullThreshold,
    required int maxShDegree,
    required SplatColorSpace? colorSpace,
    required bool mirrorZ,
    Map<String, Uint8List>? files,
    int stride = 1,
  }) async {
    final sniffed = files != null
        ? SplatFormat.sog
        : sniffSplatFormat(bytes, fallback: format);
    // The container formats' decoders are a deferred library, so a web page
    // fetches them the first time it opens one. The isolate or worker that
    // runs the task reaches them directly.
    var task = const SplatDecodeTask();
    if (sniffed != SplatFormat.ply && sniffed != SplatFormat.splat) {
      await containers.loadLibrary();
      task = containers.containerSplatDecodeTask();
    }
    final packed = await runDecodeTask(task, (
      bytes: bytes,
      format: sniffed,
      alphaCullThreshold: alphaCullThreshold,
      maxShDegree: maxShDegree,
      mirrorZ: mirrorZ,
      files: files,
      stride: stride,
    ), debugLabel: 'decodeSplats');
    return GaussianSplats._(packed, colorSpace);
  }

  /// The decoded splat arrays (positions drive depth sorting; the rest are
  /// kept for bounds and readback).
  final SplatData data;

  /// How [data]'s colors map into the linear HDR pipeline.
  final SplatColorSpace colorSpace;

  /// Whether [data] runs from its largest, most opaque splats to its
  /// smallest and faintest, so the renderer can draw a prefix of it as a
  /// coarse form of the set. True of every loaded set.
  final bool isOrderedByImportance;

  /// The stride the set was thinned by when it was decoded, 1 for a whole
  /// set. See [passesFromBytes].
  final int stride;

  /// How much larger a thinned set's splats draw to cover for the ones it
  /// left out, the square root of [stride] held under 4. 1 for a whole set.
  double get coverageScale => math.min(4.0, math.sqrt(stride));

  /// Local-space bounds of the set (splat centers padded by three standard
  /// deviations), or null for an empty set.
  late final vm.Aabb3? bounds;

  /// The number of splats.
  int get count => data.count;

  /// Parameter texture dimensions in texels. Consumed by `SplatGeometry` to
  /// address the data texture; not application API.
  @internal
  final int paramsWidth;

  /// See [paramsWidth].
  @internal
  final int paramsHeight;

  /// Rest-SH texture dimensions and per-splat texel stride (zero when the
  /// set carries no rest coefficients). Consumed by `SplatGeometry`; not
  /// application API.
  @internal
  final int shWidth;

  /// See [shWidth].
  @internal
  final int shHeight;

  /// See [shWidth].
  @internal
  final int shStride;

  // Texel arrays are held only until the first upload, then released.
  Float32List? _paramsTexels;
  Float32List? _shTexels;

  gpu.Texture? _paramsTexture;
  gpu.Texture? _shTexture;

  /// The RGBA32F parameter texture ([kParamsTexelsPerSplat] texels per
  /// splat). Created on first access; requires the GPU context. Consumed by
  /// `SplatGeometry`; not application API.
  @internal
  gpu.Texture get paramsTexture {
    var texture = _paramsTexture;
    if (texture == null) {
      texture = _upload(_paramsTexels!, paramsWidth, paramsHeight);
      _paramsTexture = texture;
      _paramsTexels = null;
    }
    return texture;
  }

  /// The RGBA32F rest-SH texture, or null when [SplatData.shDegree] is 0.
  /// Consumed by `SplatGeometry`; not application API.
  @internal
  gpu.Texture? get shTexture {
    if (data.shDegree == 0) return null;
    var texture = _shTexture;
    if (texture == null) {
      texture = _upload(_shTexels!, shWidth, shHeight);
      _shTexture = texture;
      _shTexels = null;
    }
    return texture;
  }

  /// Whether both textures have landed on the GPU, creating them on first
  /// access. A draw before then is skipped, since its vertex shader could
  /// read them before the upload completes.
  @internal
  bool get texturesLanded {
    paramsTexture;
    shTexture;
    return uploadHasLanded(_uploadMarker);
  }

  int _uploadMarker = 0;

  gpu.Texture _upload(Float32List texels, int width, int height) {
    final texture = gpu.gpuContext.createTexture(
      gpu.StorageMode.hostVisible,
      width,
      height,
      format: gpu.PixelFormat.r32g32b32a32Float,
    );
    texture.overwrite(ByteData.sublistView(texels));
    _uploadMarker = markUpload();
    return texture;
  }
}
