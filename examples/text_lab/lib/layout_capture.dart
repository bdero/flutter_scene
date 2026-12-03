import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:scene_world_3d/src/canvas/canvas_renderer.dart';
import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_text/scene_text.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:flutter_scene/scene.dart' show Rgba;
import 'package:flutter_scene/scene.dart' show RgbaToColor;
import 'package:flutter_scene/canvas.dart' show CanvasRendererRendering;

// Production layout drawn through Scene text's lanes (left) beside Flutter's
// paragraph from the same fonts (right): justified text with soft hyphens,
// an ellipsis after two lines, bidi text with a selection and carets, Arabic
// cut by an ellipsis, and placeholders. Writes layout.png to [dir] and one
// TEXT_LAB line per sample comparing line counts and widths.

const double _size = 16;
const double _width = 300;
const Rgba _ink = Rgba.fromArgb32(0xffe8ebf4);
const Rgba _selection = Rgba.fromArgb32(0x664a7dff);
const Rgba _caret = Rgba.fromArgb32(0xffffb347);
const Rgba _box = Rgba.fromArgb32(0xff3ddc97);

final class _Sample {
  const _Sample(
    this.name,
    this.text, {
    this.align = LineAlignment.start,
    this.rtl = false,
    this.maxLines,
    this.ellipsis,
    this.selection,
    this.carets = const [],
    this.placeholders = const [],
  });

  final String name, text;
  final LineAlignment align;
  final bool rtl;
  final int? maxLines;
  final String? ellipsis;
  final (int, int)? selection;
  final List<CaretPosition> carets;

  /// Offsets of U+FFFC characters that are placeholders.
  final List<int> placeholders;
}

const _placeholder = TextPlaceholder(
  18,
  18,
  alignment: TextPlaceholderAlignment.middle,
);

const List<_Sample> _samples = [
  _Sample(
    'justified, soft hyphens',
    'Typography is the art and tech\u00adnique of arrang\u00ading type to '
        'make written lan\u00adguage leg\u00adible, read\u00adable and '
        'appeal\u00ading when dis\u00adplayed.',
    align: LineAlignment.justify,
  ),
  _Sample(
    'two lines, ellipsis',
    'The quick brown fox jumps over the lazy dog, then naps in the warm '
        'afternoon sun while the dog plots its revenge.',
    maxLines: 2,
    ellipsis: '\u2026',
  ),
  _Sample(
    'bidi selection and carets',
    'The word \u05e9\u05dc\u05d5\u05dd means peace, as does '
        '\u0633\u0644\u0627\u0645.',
    selection: (6, 14),
    carets: [
      CaretPosition(9),
      CaretPosition(9, CaretAffinity.upstream),
      CaretPosition(13),
      CaretPosition(13, CaretAffinity.upstream),
    ],
  ),
  _Sample(
    'arabic, ellipsis',
    '\u0645\u0631\u062d\u0628\u0627 \u0628\u0627\u0644\u0639\u0627\u0644'
        '\u0645\u060c \u0647\u0630\u0627 \u0646\u0635 \u0639\u0631\u0628\u064a '
        '\u0637\u0648\u064a\u0644 \u0644\u0627\u062e\u062a\u0628\u0627\u0631 '
        '\u0627\u0644\u0642\u0635 \u0641\u064a \u0622\u062e\u0631 \u0627'
        '\u0644\u0633\u0637\u0631',
    rtl: true,
    maxLines: 1,
    ellipsis: '\u2026',
  ),
  _Sample(
    'placeholders',
    'Press \ufffc to jump and \ufffc to duck under the low branches.',
    placeholders: [6, 20],
  ),
];

final DrawList2D _list = DrawList2D();
final CanvasRenderer _renderer = CanvasRenderer();

Future<void> captureLayout(String dir) async {
  final cache =
      '${Platform.environment['HOME']}/projects/flutter/flutter/bin/cache/artifacts/material_fonts';
  final roboto = File('$cache/Roboto-Regular.ttf').readAsBytesSync();
  final hebrew = File('/System/Library/Fonts/SFHebrew.ttf').readAsBytesSync();
  final arabic = File('/System/Library/Fonts/SFArabic.ttf').readAsBytesSync();
  final fonts = FontCollection()
    ..add(roboto, family: 'Roboto')
    ..add(hebrew)
    ..add(arabic);
  await ui.loadFontFromList(roboto, fontFamily: 'LayoutRoboto');
  await ui.loadFontFromList(hebrew, fontFamily: 'LayoutHebrew');
  await ui.loadFontFromList(arabic, fontFamily: 'LayoutArabic');

  final layouts = [
    for (final s in _samples)
      TextLayout(
        fonts,
        _spans(s),
        maxWidth: _width,
        align: s.align,
        direction: s.rtl ? WritingDirection.rtl : WritingDirection.ltr,
        maxLines: s.maxLines,
        ellipsis: s.ellipsis,
      ),
  ];
  final paragraphs = [for (final s in _samples) _paragraph(s)];
  for (var i = 0; i < _samples.length; i++) {
    final l = layouts[i], p = paragraphs[i];
    final metrics = p.computeLineMetrics();
    var widthDiff = 0.0;
    for (var k = 0; k < math.min(metrics.length, l.lines.length); k++) {
      widthDiff = math.max(
        widthDiff,
        (metrics[k].width - l.lines[k].width).abs(),
      );
    }
    debugPrint(
      'TEXT_LAB layout "${_samples[i].name}" lines scene=${l.lines.length} '
      'flutter=${metrics.length} widths scene=${[for (final line in l.lines) line.width.toStringAsFixed(2)]} '
      'flutter=${[for (final m in metrics) m.width.toStringAsFixed(2)]} '
      'max_line_width_diff=${widthDiff.toStringAsFixed(3)} '
      'exceeded scene=${l.didExceedMaxLines} flutter=${p.didExceedMaxLines}',
    );
  }

  // Panels stacked, each as tall as the taller side.
  final tops = <double>[];
  var y = 36.0;
  for (var i = 0; i < _samples.length; i++) {
    tops.add(y);
    y += math.max(layouts[i].height, paragraphs[i].height) + 34;
  }
  final size = Size(2 * _width + 60, y);

  void paint(Canvas canvas) {
    canvas.drawColor(const Color(0xff11131a), BlendMode.src);
    _list
      ..reset()
      ..devicePixelRatio = 1;
    for (var i = 0; i < _samples.length; i++) {
      final s = _samples[i], l = layouts[i];
      const x = 20.0;
      final top = tops[i];
      _list.drawRect(
        Rect2D.fromLTWH(x, top, _width, l.height),
        const Rgba.fromArgb32(0xff1c2030),
      );
      final selection = s.selection;
      if (selection != null) {
        for (final box in l.selectionBoxes(selection.$1, selection.$2)) {
          _list.drawRect(
            Rect2D.fromLTRB(
              x + box.left,
              top + box.top,
              x + box.right,
              top + box.bottom,
            ),
            _selection,
          );
        }
      }
      for (final box in l.placeholders) {
        _list.drawRect(
          Rect2D.fromLTRB(
            x + box.left,
            top + box.top,
            x + box.right,
            top + box.bottom,
          ),
          _box,
        );
      }
      _list.drawText(l, x: x, y: top, color: _ink);
      for (final p in s.carets) {
        final c = l.caretAt(p);
        _list.drawRect(
          Rect2D.fromLTRB(
            x + c.x - 0.75,
            top + c.top,
            x + c.x + 0.75,
            top + c.bottom,
          ),
          _caret,
        );
        // A tick on the side of the character the caret attaches to.
        final dx = c.rightToLeft ? -4.0 : 0.0;
        _list.drawRect(
          Rect2D.fromLTWH(x + c.x + dx, top + c.top, 4, 1.5),
          _caret,
        );
      }
    }
    _renderer.render(_list, canvas, Offset.zero & size, pixelRatio: 1);
    for (var i = 0; i < _samples.length; i++) {
      final s = _samples[i], p = paragraphs[i];
      const x = 40.0 + _width;
      final top = tops[i];
      canvas.drawRect(
        Rect.fromLTWH(x, top, _width, p.height),
        Paint()..color = const Color(0xff1c2030),
      );
      final selection = s.selection;
      if (selection != null) {
        for (final box in p.getBoxesForRange(
          selection.$1,
          selection.$2,
          boxHeightStyle: ui.BoxHeightStyle.includeLineSpacingMiddle,
        )) {
          canvas.drawRect(
            box.toRect().shift(Offset(x, top)),
            Paint()..color = _selection.toColor(),
          );
        }
      }
      for (final box in p.getBoxesForPlaceholders()) {
        canvas.drawRect(
          box.toRect().shift(Offset(x, top)),
          Paint()..color = _box.toColor(),
        );
      }
      canvas.drawParagraph(p, Offset(x, top));
      final label =
          (ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 11))
                ..pushStyle(ui.TextStyle(color: const Color(0xff9aa3bd)))
                ..addText('${s.name}    scene text | flutter'))
              .build()
            ..layout(const ui.ParagraphConstraints(width: 2 * _width));
      canvas.drawParagraph(label, Offset(20, top - 18));
    }
  }

  // Several draws first, so the router settles on its lanes.
  for (var k = 0; k < DrawList2D.atlasSettleDraws; k++) {
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder));
    recorder.endRecording().dispose();
  }
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final image = await recorder.endRecording().toImage(
    size.width.toInt(),
    size.height.toInt(),
  );
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  File('$dir/layout.png').writeAsBytesSync(png!.buffer.asUint8List());
  debugPrint('TEXT_LAB capture $dir/layout.png');
}

const _style = TextRunStyle(family: 'Roboto', size: _size, color: 0xffe8ebf4);

List<StyledText> _spans(_Sample s) {
  final out = <StyledText>[];
  var from = 0;
  for (final at in s.placeholders) {
    out
      ..add(StyledText(s.text.substring(from, at), _style))
      ..add(const StyledText.placeholder(_placeholder, _style));
    from = at + 1;
  }
  out.add(StyledText(s.text.substring(from), _style));
  return out;
}

ui.Paragraph _paragraph(_Sample s) {
  final builder =
      ui.ParagraphBuilder(
        ui.ParagraphStyle(
          textDirection: s.rtl ? TextDirection.rtl : TextDirection.ltr,
          textAlign: switch (s.align) {
            LineAlignment.justify => TextAlign.justify,
            _ => TextAlign.start,
          },
          maxLines: s.maxLines,
          ellipsis: s.ellipsis,
        ),
      )..pushStyle(
        ui.TextStyle(
          color: _ink.toColor(),
          fontFamily: 'LayoutRoboto',
          fontFamilyFallback: const ['LayoutHebrew', 'LayoutArabic'],
          fontSize: _size,
        ),
      );
  var from = 0;
  for (final at in s.placeholders) {
    builder
      ..addText(s.text.substring(from, at))
      ..addPlaceholder(
        _placeholder.width,
        _placeholder.height,
        ui.PlaceholderAlignment.middle,
      );
    from = at + 1;
  }
  builder.addText(s.text.substring(from));
  return builder.build()..layout(const ui.ParagraphConstraints(width: _width));
}
