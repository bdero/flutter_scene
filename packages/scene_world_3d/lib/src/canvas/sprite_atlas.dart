import 'dart:convert';
import 'dart:ui' as ui;

import 'package:scene_core/src/base/foundation.dart' show visibleForTesting;
import 'package:scene_world_3d/src/canvas/canvas_types.dart';
import 'package:scene_world_3d/src/canvas/sprite_2d.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

/// Named [SpriteFrame]s packed into one texture.
///
/// {@category 2D}
final class SpriteAtlas {
  /// Creates an atlas of [frames] by name.
  SpriteAtlas(Map<String, SpriteFrame> frames) : _frames = Map.of(frames);

  /// Reads frames in the JSON layout TexturePacker and Aseprite export, as
  /// a hash of frames by name or an array of frames with filenames.
  ///
  /// Each frame's `frame` rect, `rotated` flag (a quarter turn clockwise,
  /// the rect then giving the unrotated size), `spriteSourceSize` offset,
  /// `sourceSize`, `pivot` (y down) and `scale9Borders` or `borders` carry
  /// over.
  factory SpriteAtlas.fromJson(gpu.Texture texture, Object json) {
    final root = (json is String ? jsonDecode(json) : json) as Map;
    final entries = switch (root['frames']) {
      final Map map => [
        for (final MapEntry(:key, :value) in map.entries)
          (key as String, value as Map),
      ],
      final List list => [
        for (final value in list) ((value as Map)['filename'] as String, value),
      ],
      _ => throw const FormatException('An atlas needs "frames".'),
    };
    return SpriteAtlas({
      for (final (name, data) in entries) name: _frame(texture, name, data),
    });
  }

  final Map<String, SpriteFrame> _frames;

  /// The frame named [name].
  SpriteFrame operator [](String name) =>
      _frames[name] ??
      (throw ArgumentError.value(name, 'name', 'No frame by this name'));

  /// The frame named [name], or null.
  SpriteFrame? frameOrNull(String name) => _frames[name];

  /// Every frame's name.
  Iterable<String> get names => _frames.keys;

  /// Every frame.
  Iterable<SpriteFrame> get frames => _frames.values;

  static SpriteFrame _frame(gpu.Texture texture, String name, Map data) {
    final fields = readSpriteFrameJson(data);
    return SpriteFrame(
      texture,
      region: fields.region,
      sourceSize: fields.sourceSize,
      offset: fields.offset,
      rotated: fields.rotated,
      pivot: fields.pivot,
      border: fields.border,
      name: name,
    );
  }
}

/// A [SpriteFrame]'s fields from one frame of an atlas's JSON (see
/// [SpriteAtlas.fromJson]).
@visibleForTesting
({
  Rect2D region,
  Size2D sourceSize,
  Vector2 offset,
  bool rotated,
  Vector2? pivot,
  EdgeInsets2D border,
})
readSpriteFrameJson(Map data) {
  double read(Map? map, String key, [double fallback = 0]) =>
      (map?[key] as num?)?.toDouble() ?? fallback;
  final rect = data['frame'] as Map;
  final rotated = data['rotated'] == true;
  final w = read(rect, 'w'), h = read(rect, 'h');
  // A rotated frame's rect gives the sprite's size; it is stored turned.
  final region = Rect2D.fromLTWH(
    read(rect, 'x'),
    read(rect, 'y'),
    rotated ? h : w,
    rotated ? w : h,
  );
  final source = data['sourceSize'] as Map?;
  final trim = data['spriteSourceSize'] as Map?;
  final sourceSize = Size2D(read(source, 'w', w), read(source, 'h', h));
  final pivot = data['pivot'] as Map?;
  final borders = (data['scale9Borders'] ?? data['borders']) as Map?;
  return (
    region: region,
    sourceSize: sourceSize,
    offset: Vector2(read(trim, 'x'), read(trim, 'y')),
    rotated: rotated,
    pivot: pivot == null
        ? null
        : Vector2(read(pivot, 'x', 0.5), 1 - read(pivot, 'y', 0.5)),
    border: borders == null
        ? EdgeInsets2D.zero
        : EdgeInsets2D.fromLTRB(
            read(borders, 'x'),
            read(borders, 'y'),
            sourceSize.width - read(borders, 'x') - read(borders, 'w'),
            sourceSize.height - read(borders, 'y') - read(borders, 'h'),
          ),
  );
}
