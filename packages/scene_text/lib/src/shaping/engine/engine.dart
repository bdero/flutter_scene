/// Internal text shaping API.
library;

export 'buffer.dart' show ShapingBuffer;
export 'font.dart' show ShapingFont;
export 'glyph.dart' show GlyphInfo, GlyphPosition;
export 'harfbuzz.dart'
    show
        ShapingDirection,
        ShapingFeature,
        ShapingNotSupported,
        getHorizontalDirection,
        parseDirection,
        parseScriptTag,
        parseLanguage;
export 'shape.dart' show shape;
