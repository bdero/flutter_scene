import 'dart:math' as math;

/// One letter of the futhorc, the runic alphabet of the Anglo-Saxons.
///
/// The strokes run on a unit of height, x to the right from the left of the
/// letter and y up from its foot.
class Rune {
  const Rune(this.name, this.gloss, this.strokes);

  final String name;

  /// What the name means, or null where nobody is sure.
  final String? gloss;
  final List<List<(double, double)>> strokes;

  double get width => strokes
      .expand((stroke) => stroke)
      .fold(0, (widest, point) => math.max(widest, point.$1));
}

const List<(double, double)> _stave = [(0, 0), (0, 1)];

/// The twenty eight letters in their old order.
const List<Rune> futhorc = [
  Rune('feoh', 'wealth', [
    _stave,
    [(0, 0.68), (0.34, 1)],
    [(0, 0.4), (0.6, 0.97)],
  ]),
  Rune('ur', 'wild ox', [
    [(0, 0), (0, 1), (0.52, 0.7), (0.52, 0)],
  ]),
  Rune('þorn', 'thorn', [
    _stave,
    [(0, 0.78), (0.5, 0.53), (0, 0.26)],
  ]),
  Rune('os', null, [
    _stave,
    [(0, 1), (0.32, 0.78), (0.68, 1)],
    [(0, 0.74), (0.32, 0.52), (0.68, 0.75)],
  ]),
  Rune('rad', 'riding', [
    _stave,
    [(0, 1), (0.5, 0.76), (0, 0.47), (0.52, 0)],
  ]),
  Rune('cen', 'torch', [
    _stave,
    [(0, 0.5), (0.52, 0)],
  ]),
  Rune('gyfu', 'gift', [
    [(0, 1), (0.8, 0)],
    [(0.8, 1), (0, 0)],
  ]),
  Rune('wynn', 'joy', [
    _stave,
    [(0, 1), (0.5, 0.74), (0, 0.45)],
  ]),
  Rune('hægl', 'hail', [
    _stave,
    [(0.54, 0), (0.54, 1)],
    [(0, 0.8), (0.54, 0.54)],
    [(0, 0.54), (0.54, 0.28)],
  ]),
  Rune('nyd', 'need', [
    [(0.33, 0), (0.33, 1)],
    [(0, 0.72), (0.66, 0.34)],
  ]),
  Rune('is', 'ice', [_stave]),
  Rune('ger', 'year', [
    [(0.3, 0), (0.3, 1)],
    [(0.3, 0.8), (0.6, 0.5), (0.3, 0.2), (0, 0.5), (0.3, 0.8)],
  ]),
  Rune('eoh', 'yew', [
    [(0, 0.28), (0.4, 0), (0.4, 1), (0.8, 0.72)],
  ]),
  Rune('peorð', null, [
    [(0.62, 0.97), (0.3, 0.77), (0, 1), (0, 0), (0.3, 0.23), (0.62, 0.03)],
  ]),
  Rune('eolh', 'elk', [
    [(0.4, 0), (0.4, 1)],
    [(0, 1), (0.4, 0.5), (0.8, 1)],
  ]),
  Rune('sigel', 'sun', [
    [(0, 1), (0, 0.34), (0.5, 0.66), (0.5, 0)],
  ]),
  Rune('tir', 'glory', [
    [(0.42, 0), (0.42, 1)],
    [(0, 0.68), (0.42, 1), (0.84, 0.68)],
  ]),
  Rune('beorc', 'birch', [
    _stave,
    [(0, 1), (0.5, 0.76), (0, 0.51), (0.5, 0.26), (0, 0)],
  ]),
  Rune('eh', 'horse', [
    [(0, 0), (0, 1), (0.42, 0.7), (0.84, 1), (0.84, 0)],
  ]),
  Rune('mann', 'man', [
    [(0, 0), (0, 1), (0.8, 0.48)],
    [(0.8, 0), (0.8, 1), (0, 0.48)],
  ]),
  Rune('lagu', 'water', [
    _stave,
    [(0, 1), (0.5, 0.7)],
  ]),
  Rune('ing', null, [
    [(0, 1), (0.54, 0.5), (0, 0)],
    [(0.54, 1), (0, 0.5), (0.54, 0)],
  ]),
  Rune('eþel', 'homeland', [
    [(0, 0), (0.66, 0.64), (0.33, 1), (0, 0.64), (0.66, 0)],
  ]),
  Rune('dæg', 'day', [
    [(0, 0), (0, 1), (0.8, 0), (0.8, 1), (0, 0)],
  ]),
  Rune('ac', 'oak', [
    _stave,
    [(0, 1), (0.32, 0.78), (0.68, 1)],
    [(0, 0.74), (0.34, 0.5)],
  ]),
  Rune('æsc', 'ash tree', [
    _stave,
    [(0, 1), (0.5, 0.72)],
    [(0, 0.72), (0.5, 0.44)],
  ]),
  Rune('yr', null, [
    [(0, 0), (0, 1), (0.58, 0.7), (0.58, 0)],
    [(0.29, 0), (0.29, 0.44)],
  ]),
  Rune('ear', null, [
    [(0.52, 0), (0.52, 1)],
    [(0, 0.93), (0.26, 0.74), (0.52, 1), (0.78, 0.74), (1.04, 0.93)],
  ]),
];

/// The ring of stones that carries them, a stone to a letter. The stones and
/// the strokes are both cut from these numbers.
abstract final class RuneRing {
  static int get count => futhorc.length;
  static double get sector => math.pi * 2 / count;

  static const double inner = 5.3;
  static const double outer = 6.6;

  /// Where the row begins, so that the far half of the ring reads from left
  /// to right.
  static const double turn = math.pi;

  /// How much of a stone is lost to the joint around it, and then to its worn
  /// edge.
  static const double joint = 0.035;
  static const double wear = 0.06;

  /// The two rules every stone has, and the letter between them.
  static const double lower = inner + 0.18;
  static const double upper = outer - 0.18;
  static const double foot = lower + 0.12;
  static const double height = upper - lower - 0.24;

  static double start(int index) => turn + index * sector;
  static double center(int index) => start(index) + sector / 2;

  /// The angle from the edge of a stone to where its rules begin, so that no
  /// line crosses a joint.
  static double inset(double radius) => (joint + wear + 0.06) / radius;

  /// A point of letter [index] on the floor, as its strokes give it.
  static (double, double) place(int index, double x, double y) {
    final angle = center(index);
    final out = foot + y * height;
    final aside = (x - futhorc[index].width / 2) * height;
    final (c, s) = (math.cos(angle), math.sin(angle));
    return (c * out - s * aside, s * out + c * aside);
  }
}

/// The letters a growing lantern wakes, by their place in [futhorc]. The three
/// ways it grows repeat, so the first nine suit what they bring, with riding,
/// the horse and water for speed, hail, thorn and the gift for number, and the
/// torch, the sun and the day for reach. The letters with no sure meaning come
/// last.
const List<int> wakingOrder = [
  4, 8, 5, 18, 2, 15, 20, 6, 23, 0, 7, 11, 24, 25, 17, 19, 22, 1, 14, //
  10, 9, 12, 16, 3, 13, 21, 26, 27,
];

/// The letter the lantern wakes as it grows for the [growth]th time.
int runeOf(int growth) => wakingOrder[(growth - 1) % wakingOrder.length];
