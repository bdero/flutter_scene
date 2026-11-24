part of 'ot_shape_arabic.dart';

final _arabicWin1256GsubLookups = <(String, GsubLookup)>[
  ('rlig', _rligLookup),
  ('init', _initLookup),
  ('medi', _mediLookup),
  ('fina', _finaLookup),
  ('rlig', _rligMarksLookup),
];

final _initLookup = _arabicLookup(1, 8, [_initmediSubLookup, _initSubLookup]);
final _mediLookup = _arabicLookup(1, 8, [
  _initmediSubLookup,
  _mediSubLookup,
  _medifinaLamAlefSubLookup,
]);
final _finaLookup = _arabicLookup(1, 8, [
  _finaSubLookup,
  _medifinaLamAlefSubLookup,
]);
final _rligLookup = _arabicLookup(4, 8, [_lamAlefLigaturesSubLookup]);
final _rligMarksLookup = _arabicLookup(4, 0, [_shaddaLigaturesSubLookup]);

final _initmediSubLookup = _arabicSingleSubtable(
  [
    198,
    200,
    201,
    202,
    203,
    204,
    205,
    206,
    211,
    212,
    213,
    214,
    223,
    225,
    227,
    228,
    236,
    237,
  ],
  [162, 4, 5, 5, 6, 7, 9, 11, 13, 14, 15, 26, 140, 141, 142, 143, 154, 154],
);
final _initSubLookup = _arabicSingleSubtable(
  [218, 219, 221, 222, 229],
  [27, 30, 128, 131, 144],
);
final _mediSubLookup = _arabicSingleSubtable(
  [218, 219, 221, 222, 229],
  [28, 31, 129, 138, 149],
);
final _finaSubLookup = _arabicSingleSubtable(
  [194, 195, 197, 198, 199, 201, 204, 205, 206, 218, 219, 229, 236, 237],
  [2, 1, 3, 181, 0, 159, 8, 10, 12, 29, 127, 152, 160, 156],
);
final _medifinaLamAlefSubLookup = _arabicSingleSubtable(
  [165, 178, 180, 252],
  [170, 179, 185, 255],
);

final _lamAlefLigaturesSubLookup = _arabicLigatureSubtable(
  [225],
  [
    [
      ([199], 165),
      ([195], 178),
      ([194], 180),
      ([197], 252),
    ],
  ],
);
final _shaddaLigaturesSubLookup = _arabicLigatureSubtable(
  [248],
  [
    [
      ([243], 172),
      ([245], 173),
      ([246], 175),
    ],
  ],
);
