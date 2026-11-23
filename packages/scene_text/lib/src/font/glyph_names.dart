import 'dart:typed_data';

import 'font_data.dart';

final _postCache = Expando<_PostEntry>();

/// Names stored by a format 1 or format 2 post table.
final class PostGlyphNames {
  PostGlyphNames._(this.version, this._names);

  /// Reads names, retaining duplicates and ignoring malformed trailing data.
  static PostGlyphNames? parse(FontBytes data) {
    final cached = _postCache[data.data];
    if (cached != null) return cached.value;
    PostGlyphNames? value;
    try {
      data.check(0, 32);
      final version = data.u32(0);
      if (version == 0x00010000) {
        value = PostGlyphNames._(version, _standardNames);
      } else if (version == 0x00020000) {
        final declared = data.u16(32);
        final count = declared.clamp(0, (data.length - 34) ~/ 2);
        final indices = Uint16List(count);
        var maximum = 257;
        for (var i = 0; i < count; i++) {
          indices[i] = data.u16(34 + i * 2);
          if (indices[i] > maximum) maximum = indices[i];
        }
        final custom = <String>[];
        var offset = 34 + declared * 2;
        while (custom.length <= maximum - 258 && offset < data.length) {
          final length = data.u8(offset++);
          if (length > data.length - offset) break;
          custom.add(
            String.fromCharCodes([
              for (var i = 0; i < length; i++) data.u8(offset + i),
            ]),
          );
          offset += length;
        }
        value = PostGlyphNames._(
          version,
          List.unmodifiable([
            for (final index in indices)
              index < 258
                  ? _standardNames[index]
                  : index - 258 < custom.length
                  ? custom[index - 258]
                  : null,
          ]),
        );
      }
    } on FontFormatException {
      value = null;
    }
    _postCache[data.data] = _PostEntry(value);
    return value;
  }

  /// The raw 16.16 version word.
  final int version;
  final List<String?> _names;

  /// The stored name of [glyph], or null when absent.
  String? glyphName(int glyph) =>
      glyph < 0 || glyph >= _names.length ? null : _names[glyph];
}

final class _PostEntry {
  const _PostEntry(this.value);
  final PostGlyphNames? value;
}

// OpenType 1.9.1, post table, standard Macintosh glyph names.
const _standardNames = <String>[
  '.notdef',
  '.null',
  'nonmarkingreturn',
  'space',
  'exclam',
  'quotedbl',
  'numbersign',
  'dollar',
  'percent',
  'ampersand',
  'quotesingle',
  'parenleft',
  'parenright',
  'asterisk',
  'plus',
  'comma',
  'hyphen',
  'period',
  'slash',
  'zero',
  'one',
  'two',
  'three',
  'four',
  'five',
  'six',
  'seven',
  'eight',
  'nine',
  'colon',
  'semicolon',
  'less',
  'equal',
  'greater',
  'question',
  'at',
  'A',
  'B',
  'C',
  'D',
  'E',
  'F',
  'G',
  'H',
  'I',
  'J',
  'K',
  'L',
  'M',
  'N',
  'O',
  'P',
  'Q',
  'R',
  'S',
  'T',
  'U',
  'V',
  'W',
  'X',
  'Y',
  'Z',
  'bracketleft',
  'backslash',
  'bracketright',
  'asciicircum',
  'underscore',
  'grave',
  'a',
  'b',
  'c',
  'd',
  'e',
  'f',
  'g',
  'h',
  'i',
  'j',
  'k',
  'l',
  'm',
  'n',
  'o',
  'p',
  'q',
  'r',
  's',
  't',
  'u',
  'v',
  'w',
  'x',
  'y',
  'z',
  'braceleft',
  'bar',
  'braceright',
  'asciitilde',
  'Adieresis',
  'Aring',
  'Ccedilla',
  'Eacute',
  'Ntilde',
  'Odieresis',
  'Udieresis',
  'aacute',
  'agrave',
  'acircumflex',
  'adieresis',
  'atilde',
  'aring',
  'ccedilla',
  'eacute',
  'egrave',
  'ecircumflex',
  'edieresis',
  'iacute',
  'igrave',
  'icircumflex',
  'idieresis',
  'ntilde',
  'oacute',
  'ograve',
  'ocircumflex',
  'odieresis',
  'otilde',
  'uacute',
  'ugrave',
  'ucircumflex',
  'udieresis',
  'dagger',
  'degree',
  'cent',
  'sterling',
  'section',
  'bullet',
  'paragraph',
  'germandbls',
  'registered',
  'copyright',
  'trademark',
  'acute',
  'dieresis',
  'notequal',
  'AE',
  'Oslash',
  'infinity',
  'plusminus',
  'lessequal',
  'greaterequal',
  'yen',
  'mu',
  'partialdiff',
  'summation',
  'product',
  'pi',
  'integral',
  'ordfeminine',
  'ordmasculine',
  'Omega',
  'ae',
  'oslash',
  'questiondown',
  'exclamdown',
  'logicalnot',
  'radical',
  'florin',
  'approxequal',
  'Delta',
  'guillemotleft',
  'guillemotright',
  'ellipsis',
  'nonbreakingspace',
  'Agrave',
  'Atilde',
  'Otilde',
  'OE',
  'oe',
  'endash',
  'emdash',
  'quotedblleft',
  'quotedblright',
  'quoteleft',
  'quoteright',
  'divide',
  'lozenge',
  'ydieresis',
  'Ydieresis',
  'fraction',
  'currency',
  'guilsinglleft',
  'guilsinglright',
  'fi',
  'fl',
  'daggerdbl',
  'periodcentered',
  'quotesinglbase',
  'quotedblbase',
  'perthousand',
  'Acircumflex',
  'Ecircumflex',
  'Aacute',
  'Edieresis',
  'Egrave',
  'Iacute',
  'Icircumflex',
  'Idieresis',
  'Igrave',
  'Oacute',
  'Ocircumflex',
  'apple',
  'Ograve',
  'Uacute',
  'Ucircumflex',
  'Ugrave',
  'dotlessi',
  'circumflex',
  'tilde',
  'macron',
  'breve',
  'dotaccent',
  'ring',
  'cedilla',
  'hungarumlaut',
  'ogonek',
  'caron',
  'Lslash',
  'lslash',
  'Scaron',
  'scaron',
  'Zcaron',
  'zcaron',
  'brokenbar',
  'Eth',
  'eth',
  'Yacute',
  'yacute',
  'Thorn',
  'thorn',
  'minus',
  'multiply',
  'onesuperior',
  'twosuperior',
  'threesuperior',
  'onehalf',
  'onequarter',
  'threequarters',
  'franc',
  'Gbreve',
  'gbreve',
  'Idotaccent',
  'Scedilla',
  'scedilla',
  'Cacute',
  'cacute',
  'Ccaron',
  'ccaron',
  'dcroat',
];
