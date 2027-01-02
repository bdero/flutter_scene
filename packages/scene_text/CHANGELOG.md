## Unreleased

* `TextRunStyle.wordDictionaries` breaks lines between the words of Thai, Lao, Khmer and Burmese, with a `WordDictionary` from `package:scene_text/dictionaries/` (`thaiDictionary`, `laoDictionary`, `khmerDictionary`, `burmeseDictionary`) or from an app's own word list.
* Fix fonts losing the OpenType rules behind a coverage table that lists a glyph twice, as some Noto fonts have. In those fonts a Thai vowel could sit over the wrong letter, Hindi vowel signs kept their short form, and Arabic lost some kerning.

## 0.1.1

* WOFF2 fonts decode with the package's own Brotli decoder, so `scene_text` no longer depends on a third-party one.

## 0.1.0

* Font parsing for TrueType and CFF outlines, variable fonts, color glyphs (COLR layers and gradients, and bitmap strikes) and WOFF/WOFF2.
* OpenType shaping, including complex scripts, with `OpenTypeShaper` and `CachingShaper`.
* `TextLayout` breaks and aligns lines of `StyledText`, with bidirectional text, hyphenation, placeholders, ellipsis, and caret and selection boxes.
