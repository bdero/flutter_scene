/// Pure Dart text for Scene: font parsing, glyph outlines, shaping and line
/// layout.
///
/// Nothing here depends on Flutter, `dart:ui` or `dart:io`, so it runs the
/// same under the VM, AOT, dart2js and dart2wasm. flutter_scene renders what
/// it produces.
library;

export 'src/color/png.dart' show GlyphPixels, decodePng;
export 'src/color/glyph_painter.dart'
    show
        GlyphPainter,
        PaintColor,
        ColorLine,
        ColorStop,
        ExtendMode,
        CompositeMode,
        GlyphImage;
export 'src/font/cubic_to_quadratic.dart' show cubicToQuadratic;
export 'src/font/font_collection.dart' show FontCollection;
export 'src/font/font_data.dart' show FontFormatException;
export 'src/font/font_face.dart' show FontFace, FontMetrics;
export 'src/font/kerning.dart' show PairAdjustment, PairKerning;
export 'src/font/outline.dart'
    show GlyphOutline, OutlineBuilder, OutlineVerb, PathSink;
export 'src/font/variations.dart' show VariationAxis, NamedInstance;
export 'src/font/web_fonts.dart' show decodeWebFont;
export 'src/layout/hyphenator.dart' show Hyphenator;
export 'src/layout/text_layout.dart'
    show
        CaretAffinity,
        CaretBox,
        CaretPosition,
        GlyphRun,
        LineAlignment,
        PlaceholderBox,
        SelectionBox,
        StyledText,
        TextCluster,
        TextLayout,
        TextLine,
        TextPlaceholder,
        TextPlaceholderAlignment,
        TextRunStyle;
export 'src/shaping/text_shaper.dart'
    show
        CachingShaper,
        OpenTypeFeature,
        OpenTypeShaper,
        ShapedRun,
        SimpleShaper,
        TextShaper;
export 'src/unicode/bidi.dart' show WritingDirection;
export 'src/unicode/unicode_properties.dart'
    show
        UnicodeProperties,
        GeneralCategory,
        UnicodeScript,
        LineBreakClass,
        GraphemeBreak,
        WordBreak,
        SentenceBreak,
        BidiClass,
        EastAsianWidth,
        IndicConjunctBreak,
        IndicSyllabicCategory,
        IndicPositionalCategory,
        VerticalOrientation,
        JoiningType,
        JoiningGroup,
        unicodeVersion;
export 'src/unicode/word_dictionary.dart' show WordDictionary;
