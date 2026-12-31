## Unreleased

* WOFF2 fonts decode with the package's own Brotli decoder, so `scene_text` no longer depends on a third-party one.

## 0.1.0

* Font parsing for TrueType and CFF outlines, variable fonts, color glyphs (COLR layers and gradients, and bitmap strikes) and WOFF/WOFF2.
* OpenType shaping, including complex scripts, with `OpenTypeShaper` and `CachingShaper`.
* `TextLayout` breaks and aligns lines of `StyledText`, with bidirectional text, hyphenation, placeholders, ellipsis, and caret and selection boxes.
