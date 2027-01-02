/// Client side image work, drawing node labels into a snapshot and comparing
/// two snapshots.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'errors.dart';

/// A node's projected bounds in a snapshot, in image pixels.
class SnapshotAnnotation {
  const SnapshotAnnotation({
    required this.id,
    required this.name,
    required this.left,
    required this.top,
    required this.right,
    required this.bottom,
  });

  final int id;
  final String name;
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// Reads the `annotations` list of a snapshot result, skipping entries
  /// that are malformed.
  static List<SnapshotAnnotation> listFromJson(Object? json) {
    if (json is! List) return const [];
    final annotations = <SnapshotAnnotation>[];
    for (final entry in json) {
      if (entry is! Map) continue;
      final id = entry['id'];
      final box = entry['box'];
      if (id is! num || box is! List || box.length != 4) continue;
      if (box.any((value) => value is! num)) continue;
      annotations.add(
        SnapshotAnnotation(
          id: id.toInt(),
          name: '${entry['name'] ?? ''}',
          left: (box[0] as num).toDouble(),
          top: (box[1] as num).toDouble(),
          right: (box[2] as num).toDouble(),
          bottom: (box[3] as num).toDouble(),
        ),
      );
    }
    return annotations;
  }
}

img.Image _decode(Uint8List png, String what) {
  img.Image? image;
  try {
    image = img.decodePng(png);
  } on Object {
    image = null;
  }
  if (image == null) {
    throw DevToolException(DevErrorCode.badData, '$what is not a PNG image.');
  }
  if (image.format == img.Format.uint8 &&
      image.numChannels == 4 &&
      !image.hasPalette) {
    return image;
  }
  return image.convert(format: img.Format.uint8, numChannels: 4);
}

/// The color of the box at [index], hues spread so neighbors differ.
img.ColorRgb8 annotationColor(int index) {
  final hue = (index * 137.508) % 360;
  const saturation = 0.85;
  final c = saturation;
  final x = c * (1 - ((hue / 60) % 2 - 1).abs());
  final m = 1 - c;
  final (r, g, b) = switch (hue ~/ 60) {
    0 => (c, x, 0.0),
    1 => (x, c, 0.0),
    2 => (0.0, c, x),
    3 => (0.0, x, c),
    4 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  int channel(double v) => ((v + m) * 255).round().clamp(0, 255);
  return img.ColorRgb8(channel(r), channel(g), channel(b));
}

void _fill(img.Image image, int l, int t, int r, int b, img.Color color) {
  final x0 = math.max(l, 0);
  final y0 = math.max(t, 0);
  final x1 = math.min(r, image.width);
  final y1 = math.min(b, image.height);
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      image.setPixelRgba(x, y, color.r, color.g, color.b, 255);
    }
  }
}

// Strokes the inside edge of the rectangle [l, t, r, b).
void _stroke(
  img.Image image,
  int l,
  int t,
  int r,
  int b,
  int thickness,
  img.Color color,
) {
  _fill(image, l, t, r, t + thickness, color);
  _fill(image, l, b - thickness, r, b, color);
  _fill(image, l, t, l + thickness, b, color);
  _fill(image, r - thickness, t, r, b, color);
}

/// Thickness of an annotation's colored outline, in pixels.
const int annotationStroke = 2;

/// Draws each annotation's box and `#id` label into [png] and returns the
/// new PNG. A dark rim around the outline and a filled label keep both
/// legible on any background.
Uint8List annotatePng(Uint8List png, List<SnapshotAnnotation> annotations) {
  if (annotations.isEmpty) return png;
  final image = _decode(png, 'The snapshot');
  final font = img.arial14;
  final dark = img.ColorRgb8(16, 16, 16);
  final light = img.ColorRgb8(255, 255, 255);
  const padding = 2;

  for (var i = 0; i < annotations.length; i++) {
    final annotation = annotations[i];
    final color = annotationColor(i);
    final l = annotation.left.floor();
    final t = annotation.top.floor();
    final r = math.max(annotation.right.ceil(), l + 1);
    final b = math.max(annotation.bottom.ceil(), t + 1);
    _stroke(image, l - 1, t - 1, r + 1, b + 1, 1, dark);
    _stroke(image, l, t, r, b, annotationStroke, color);

    final label = '#${annotation.id}';
    var textWidth = 0;
    for (final unit in label.codeUnits) {
      textWidth += font.characterXAdvance(String.fromCharCode(unit));
    }
    final width = textWidth + padding * 2;
    final height = font.lineHeight + padding * 2;
    // Above the box when there is room, else inside its top edge.
    final y = t - height >= 0 ? t - height : math.max(t, 0);
    final x = math.max(0, math.min(l, image.width - width));
    _fill(image, x, y, x + width, y + height, color);
    img.drawString(
      image,
      label,
      font: font,
      x: x + padding,
      y: y + padding,
      color: color.luminanceNormalized > 0.45 ? dark : light,
    );
  }
  return img.encodePng(image);
}

/// How two images of the same size differ.
class ImageDiff {
  const ImageDiff({
    required this.width,
    required this.height,
    required this.changedPixels,
    required this.box,
    this.png,
  });

  final int width;
  final int height;
  final int changedPixels;

  /// The bounds of the change as left, top, right, bottom in pixels, right
  /// and bottom exclusive. Null when nothing changed.
  final List<int>? box;

  /// The rendered difference, when asked for.
  final Uint8List? png;

  int get totalPixels => width * height;

  /// The fraction of pixels that changed, 0 to 1.
  double get fraction => totalPixels == 0 ? 0 : changedPixels / totalPixels;
}

/// Compares two PNGs pixel by pixel. A pixel counts as changed when any
/// channel differs by more than [tolerance] (0 to 255). With [render] the
/// result carries an image that marks changed pixels over a dimmed copy of
/// [a]. Throws when either is not a PNG or the sizes differ.
ImageDiff diffPngs(
  Uint8List a,
  Uint8List b, {
  int tolerance = 0,
  bool render = false,
}) {
  final first = _decode(a, 'The first image');
  final second = _decode(b, 'The second image');
  if (first.width != second.width || first.height != second.height) {
    throw DevToolException(
      DevErrorCode.sizeMismatch,
      'The images differ in size, ${first.width}x${first.height} and '
      '${second.width}x${second.height}.',
      hint: 'Take both snapshots with the same --max-size and window size.',
    );
  }
  final width = first.width;
  final height = first.height;
  final output = render ? img.Image(width: width, height: height) : null;
  var changed = 0;
  var minX = width;
  var minY = height;
  var maxX = -1;
  var maxY = -1;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final p = first.getPixel(x, y);
      final q = second.getPixel(x, y);
      final differs =
          (p.r - q.r).abs() > tolerance ||
          (p.g - q.g).abs() > tolerance ||
          (p.b - q.b).abs() > tolerance ||
          (p.a - q.a).abs() > tolerance;
      if (differs) {
        changed++;
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
      }
      if (output == null) continue;
      if (differs) {
        output.setPixelRgb(x, y, 255, 0, 255);
      } else {
        final gray = ((p.r * 0.299 + p.g * 0.587 + p.b * 0.114) * 0.35).round();
        output.setPixelRgb(x, y, gray, gray, gray);
      }
    }
  }
  return ImageDiff(
    width: width,
    height: height,
    changedPixels: changed,
    box: changed == 0 ? null : [minX, minY, maxX + 1, maxY + 1],
    png: output == null ? null : img.encodePng(output),
  );
}
