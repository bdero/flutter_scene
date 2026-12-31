/// Renders a run of frames of the editor's scene to an image sequence.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';

import 'frame_images.dart';
import 'png_writer.dart';

/// What a frame capture wrote.
class FrameCaptureResult {
  /// Creates a result.
  const FrameCaptureResult({
    required this.directory,
    required this.files,
    required this.hashes,
    required this.width,
    required this.height,
    required this.framesPerSecond,
    required this.firstFrame,
    this.strip,
    this.stripFrames = const [],
  });

  /// The directory the frames were written to.
  final String directory;

  /// The file written for each frame, in order.
  final List<String> files;

  /// A hash of each frame's pixels, in order. Two captures of the same
  /// frames match when their hashes do.
  final List<String> hashes;

  /// The width of every frame in pixels.
  final int width;

  /// The height of every frame in pixels.
  final int height;

  /// The frames that make one second of scene time.
  final double framesPerSecond;

  /// The index of the first frame written.
  final int firstFrame;

  /// The strip of frames side by side, when one was asked for.
  final String? strip;

  /// The frame index of each tile of [strip], in reading order.
  final List<int> stripFrames;
}

/// Steps [scene] at [framesPerSecond] and writes [frames] frames, starting
/// at [firstFrame], into [directory] as `frame_000000.png` and up.
///
/// The frames before [firstFrame] are stepped through without being drawn,
/// so frame `k` shows the same instant whichever range it is captured in.
///
/// [onStart] runs once the capture has the scene's clock and before its
/// first frame, the place to start whatever the frames should show from its
/// beginning. Started any earlier, a view on screen would run it ahead.
///
/// With [followCameraCuts] a frame is drawn through whatever camera the
/// scene has cut to, as a sequence's camera blocks do, and through [camera]
/// where it has cut to none.
///
/// With [stripTiles] above zero a `strip.png` is written too, at most that
/// many frames spread evenly over the run and laid out [stripColumns] to a
/// row, so the whole run can be read in one picture.
Future<FrameCaptureResult> captureFramesToDirectory(
  Scene scene, {
  required Camera camera,
  required String directory,
  required int frames,
  int firstFrame = 0,
  int width = 1280,
  int height = 720,
  double framesPerSecond = 60,
  int subframes = 1,
  double shutter = 0.5,
  void Function()? onStart,
  bool followCameraCuts = false,
  int stripTiles = 0,
  int stripColumns = 8,
  int stripTileWidth = 240,
}) async {
  final out = Directory(directory);
  final capture = SceneCapture(
    scene,
    view: RenderView(camera: camera),
    width: width,
    height: height,
    framesPerSecond: framesPerSecond,
    subframes: subframes,
    shutter: shutter,
    followCameraCuts: followCameraCuts,
  );
  final files = <String>[];
  final hashes = <String>[];
  // Every nth frame goes on the strip, so its tiles span the whole run.
  final stripStep = stripTiles <= 0
      ? 0
      : (frames + stripTiles - 1) ~/ stripTiles;
  final tiles = <RgbaImage>[];
  final stripFrames = <int>[];
  String? strip;
  try {
    onStart?.call();
    await out.create(recursive: true);
    await capture.prepare();
    capture.skip(firstFrame);
    for (var i = 0; i < frames; i++) {
      final frame = await capture.next();
      final name = 'frame_${frame.index.toString().padLeft(6, '0')}.png';
      final path = '${out.path}${Platform.pathSeparator}$name';
      await File(path).writeAsBytes(
        encodePng(frame.rgba, width: frame.width, height: frame.height),
      );
      files.add(path);
      hashes.add(pixelHash(frame.rgba));
      if (stripStep > 0 && i % stripStep == 0) {
        tiles.add(
          shrinkToWidth(
            RgbaImage(frame.width, frame.height, frame.rgba),
            stripTileWidth,
          ),
        );
        stripFrames.add(frame.index);
      }
    }
    if (tiles.isNotEmpty) {
      // The tiles keep the frames' premultiplied color, and so does the
      // opaque sheet between them.
      final sheet = frameStrip(
        tiles,
        columns: stripColumns,
        tileWidth: stripTileWidth,
      );
      strip = '${out.path}${Platform.pathSeparator}strip.png';
      await File(strip).writeAsBytes(
        encodePng(sheet.rgba, width: sheet.width, height: sheet.height),
      );
    }
  } finally {
    capture.dispose();
  }
  return FrameCaptureResult(
    directory: out.path,
    files: files,
    hashes: hashes,
    width: width,
    height: height,
    framesPerSecond: framesPerSecond,
    firstFrame: firstFrame,
    strip: strip,
    stripFrames: stripFrames,
  );
}

/// Compares the PNG file or the directory of frames at [a] with the one at
/// [b], and returns the differences as JSON.
///
/// Two directories are compared frame by frame, pairing files by name.
/// With [out] a picture of each difference is written, to that file for two
/// files or into that directory for two directories, at most
/// [maxDifferenceImages] of them.
///
/// Throws an [ArgumentError] when the two are not the same kind of thing or
/// hold frames of different sizes, and a [FormatException] or a
/// [FileSystemException] when a file cannot be read.
Future<Map<String, Object?>> compareFramePaths(
  String a,
  String b, {
  String? out,
  int maxDifferenceImages = 16,
}) async {
  Future<RgbaImage> read(String path) async =>
      decodePng(await File(path).readAsBytes());
  Future<void> write(String path, RgbaImage image) async {
    await File(path).parent.create(recursive: true);
    await File(path).writeAsBytes(
      encodePng(
        image.rgba,
        width: image.width,
        height: image.height,
        premultiplied: false,
      ),
    );
  }

  final aIsDirectory = await FileSystemEntity.isDirectory(a);
  final bIsDirectory = await FileSystemEntity.isDirectory(b);
  if (aIsDirectory != bIsDirectory) {
    throw ArgumentError(
      'Compare two files or two directories, not one of each',
    );
  }
  if (!aIsDirectory) {
    final difference = compareFrames(await read(a), await read(b));
    if (out != null && !difference.identical) {
      await write(out, difference.image);
    }
    return {
      ...difference.toJson(),
      if (out != null && !difference.identical) 'evidence': out,
    };
  }

  Future<List<String>> frameNames(String directory) async => [
    await for (final entity in Directory(directory).list())
      if (entity is File &&
          entity.path.endsWith('.png') &&
          !entity.path.endsWith('strip.png'))
        entity.uri.pathSegments.last,
  ]..sort();
  final aNames = await frameNames(a);
  final bNames = (await frameNames(b)).toSet();
  final separator = Platform.pathSeparator;
  final differing = <Map<String, Object?>>[];
  var compared = 0;
  var written = 0;
  for (final name in aNames) {
    if (!bNames.remove(name)) continue;
    compared++;
    final difference = compareFrames(
      await read('$a$separator$name'),
      await read('$b$separator$name'),
    );
    if (difference.identical) continue;
    String? evidence;
    if (out != null && written < maxDifferenceImages) {
      evidence = '$out$separator$name';
      await write(evidence, difference.image);
      written++;
    }
    differing.add({
      'frame': name,
      ...difference.toJson()..remove('identical'),
      if (evidence != null) 'evidence': evidence,
    });
  }
  final onlyInA = [
    for (final name in aNames)
      if (!await File('$b$separator$name').exists()) name,
  ];
  return {
    'identical': differing.isEmpty && onlyInA.isEmpty && bNames.isEmpty,
    'compared': compared,
    'differingFrames': differing.length,
    if (differing.isNotEmpty) 'firstDifference': differing.first['frame'],
    'differences': differing,
    if (onlyInA.isNotEmpty) 'onlyInA': onlyInA,
    if (bNames.isNotEmpty) 'onlyInB': bNames.toList()..sort(),
  };
}

/// A 64-bit FNV-1a hash of [bytes] as hex, kept as two 32-bit halves so it
/// is the same on every platform Dart runs on.
String pixelHash(Uint8List bytes) {
  var low = 0x84222325;
  var high = 0xcbf29ce4;
  for (final byte in bytes) {
    low ^= byte;
    // Multiply the 64-bit state by the FNV prime 0x100000001b3.
    final lowProduct = low * 0x1b3;
    final carry = lowProduct ~/ 0x100000000;
    high = (high * 0x1b3 + carry + ((low << 8) & 0xFFFFFFFF)) & 0xFFFFFFFF;
    low = lowProduct & 0xFFFFFFFF;
  }
  return high.toRadixString(16).padLeft(8, '0') +
      low.toRadixString(16).padLeft(8, '0');
}
