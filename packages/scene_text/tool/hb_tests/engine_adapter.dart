/// Maps a parsed test case onto the shaping engine, the way the reference
/// hb-shape tool sets up its buffer and font.
library;

import 'dart:io';

import 'package:scene_text/scene_text.dart';
// ignore: implementation_imports
import 'package:scene_text/src/shaping/engine/engine.dart';
// ignore: implementation_imports
import 'package:scene_text/src/shaping/engine/engine.dart' as engine;

import 'harness.dart';

final class EngineAdapter extends ShapingAdapter {
  final Map<String, FontFace> _faces = {};
  final Map<FontFace, Map<String, int>> _names = {};

  @override
  HarnessRun shape(TestCase c) {
    final o = c.options;
    var face = _faces.putIfAbsent(
      '${c.fontPath}#${o.faceIndex}',
      () => FontFace.parse(
        File(c.fontPath).readAsBytesSync(),
        index: o.faceIndex,
      ),
    );
    if (o.variations != null) {
      face = face.instance({
        for (final item in o.variations!.split(','))
          if (item.contains('='))
            item.split('=')[0].trim(): double.parse(item.split('=')[1]),
      });
    }
    final font = ShapingFont(face);
    if (o.fontSize != null) {
      font.xScale = o.fontSize!;
      font.yScale = o.fontSize!;
    }
    if (o.ptem != null) font.ptem = o.ptem!;

    final buffer = ShapingBuffer();
    final text = [...o.unicodesBefore, ...c.unicodes, ...o.unicodesAfter];
    buffer.addCodePoints(
      text,
      itemOffset: o.unicodesBefore.length,
      itemLength: c.unicodes.length,
    );
    // The reference tool numbers clusters by character index in the item.
    for (var i = 0; i < buffer.info.length; i++) {
      buffer.info[i].cluster = i;
    }
    if (o.direction != null) {
      buffer.direction = parseDirection(o.direction!);
    }
    if (o.script != null) buffer.script = parseScriptTag(o.script!);
    if (o.language != null) buffer.language = parseLanguage(o.language!);
    buffer.flags =
        (o.bot ? ShapingBuffer.flagBot : 0) |
        (o.eot ? ShapingBuffer.flagEot : 0) |
        ShapingBuffer.flagProduceUnsafeToConcat |
        ShapingBuffer.flagProduceSafeToInsertTatweel |
        (o.preserveDefaultIgnorables
            ? ShapingBuffer.flagPreserveDefaultIgnorables
            : 0) |
        (o.removeDefaultIgnorables
            ? ShapingBuffer.flagRemoveDefaultIgnorables
            : 0);
    if (o.invisibleGlyph != null) buffer.invisibleGlyph = o.invisibleGlyph!;
    if (o.notFoundGlyph != null) buffer.notFoundGlyph = o.notFoundGlyph!;
    if (o.notFoundVariationSelectorGlyph != null) {
      buffer.notFoundVariationSelectorGlyph = o.notFoundVariationSelectorGlyph!;
    }
    buffer.clusterLevel = o.clusterLevel;
    buffer.guessSegmentProperties();

    final features = o.features == null
        ? const <ShapingFeature>[]
        : [
            for (final item in o.features!.split(','))
              if (item.isNotEmpty) ShapingFeature.parse(item),
          ];
    try {
      engine.shape(font, buffer, features: features, shaper: c.shaper);
    } on ShapingNotSupported catch (e) {
      throw DeferredShaping(e.reason);
    }

    final glyphs = <HarnessGlyph>[];
    for (var i = 0; i < buffer.info.length; i++) {
      final info = buffer.info[i];
      final pos = buffer.pos[i];
      glyphs.add(
        HarnessGlyph(
          glyph: info.glyph,
          cluster: info.cluster,
          xAdvance: pos.xAdvance,
          yAdvance: pos.yAdvance,
          xOffset: pos.xOffset,
          yOffset: pos.yOffset,
          flags: info.mask & ShapingBuffer.glyphFlagDefined,
          extents: o.showExtents ? _extents(font, info.glyph) : null,
        ),
      );
    }
    final names = _names.putIfAbsent(face, () {
      final map = <String, int>{};
      for (var g = 0; g < face.glyphCount; g++) {
        final name = face.glyphName(g);
        if (name != null) map.putIfAbsent(name, () => g);
      }
      return map;
    });
    return HarnessRun(
      glyphs,
      (g) => face.glyphName(g) ?? 'gid$g',
      (name) => name.startsWith('gid')
          ? int.tryParse(name.substring(3)) ?? names[name]
          : names[name],
    );
  }
}

(int, int, int, int)? _extents(ShapingFont font, int glyph) {
  try {
    return font.glyphExtents(glyph);
  } on ShapingNotSupported catch (e) {
    throw DeferredShaping(e.reason);
  }
}
