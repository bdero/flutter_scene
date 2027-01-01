import 'dart:math';

import 'package:flutter_scene/kit.dart';

import 'interface.dart';

/// How the stones of a menu come and go.
enum Arrival {
  /// Shoved in along the one below, from the edge of the view.
  shoved,

  /// Up out of the water, the top stone first.
  raised,
}

/// What a stone of the menu is heard to do.
enum MenuMove {
  arrive,
  leave,

  /// Turns over to another face.
  roll,

  /// Slides its peg along the groove.
  slide,

  /// Comes to rest after an arrival or a roll.
  rest,
}

/// A menu as a stack of loose stones. Each moves in its own time, and none is
/// ever let into the one below it.
///
/// Everything here is in units of the stones, x to the right, y up from the
/// foot of the stack and z toward the viewer.
class MenuStack {
  final List<MenuStone> stones = [for (var i = 0; i < 5; i++) MenuStone(i)];

  /// Called as a stone sets off and as it comes to rest.
  void Function(MenuMove move)? onMove;

  /// The stone that has the focus, counting from the top.
  int focus = 0;

  /// How far a stone has to go to be out of view, sideways and down.
  double shoveReach = 8, raiseReach = 5;

  /// Lets go of the livelier parts, the swings and the bumps.
  bool isCalm = false;

  Arrival get arrival => _arrival;
  Arrival _arrival = Arrival.shoved;
  bool _isFromBothSides = false;
  int _count = 0;

  bool get isHidden => stones.every((stone) => !stone.isShown);

  /// The thinnest joint left between two stones.
  static const double joint = 0.012;

  /// Builds the menu out of [items], or rolls the stones already standing over
  /// to what is new. A stack still on its way out keeps the way it came, since
  /// changing that would make it jump.
  void show(
    List<MenuItem> items, {
    required Arrival arrival,
    required double Function(MenuStone stone, MenuItem item) lengthOf,
    bool fromBothSides = false,
    int direction = 1,
  }) {
    final isOpening = _count == 0, isFresh = isHidden;
    if (isFresh) {
      _arrival = arrival;
      _isFromBothSides = fromBothSides;
      focus = 0;
    }
    _count = items.length;
    focus = min(focus, items.length - 1);
    for (final (i, stone) in stones.indexed) {
      final isIn = i < items.length;
      // Shoved stones need the one below them first. Raised ones clear the way
      // for the ones that follow.
      final turn = _arrival == Arrival.shoved ? items.length - 1 - i : i;
      stone
        ..wait = isOpening ? 0.08 * turn : 0
        ..isWanted = isIn;
      if (isFresh) stone.presence.snap(isIn ? 1 : 0);
      if (!isIn) continue;
      final turns = stone.turns, notch = stone.peg.target;
      stone
        ..take(items[i], direction: direction)
        ..width.target = lengthOf(stone, items[i]);
      if (!stone.isShown) {
        stone.width.snap(stone.width.target);
      } else if (stone.turns != turns) {
        stone.isSettled = false;
        onMove?.call(MenuMove.roll);
      } else if (stone.peg.target != notch) {
        onMove?.call(MenuMove.slide);
      }
    }
  }

  void hide() {
    if (_count == 0) return;
    for (final (i, stone) in stones.indexed) {
      final turn = _arrival == Arrival.shoved ? i : _count - 1 - i;
      stone
        ..wait = 0.06 * max(0, turn)
        ..isWanted = false;
    }
    _count = 0;
  }

  /// Moves the stones on, then settles them from the bottom up.
  void update(double dt) {
    var rest = 0.0, occupied = double.negativeInfinity;
    MenuStone? below;
    for (final stone in stones.reversed) {
      stone
        ..wait -= dt
        ..focus.target = stone.isWanted && stone.index == focus ? 1 : 0
        ..presence.target = _needsRoom(stone) ? 1 : 0;
      // One shoved in under others waits until they have been lifted for it, and
      // one that rises waits for the stone over it to be on its way.
      final isClear = switch (_arrival) {
        Arrival.shoved => stone.presence.value > 0.98,
        Arrival.raised =>
          stone.index == 0 || stones[stone.index - 1].out.value > 0.3,
      };
      if (stone.wait <= 0 && (isClear || !stone.isWanted)) {
        final out = stone.isWanted ? 1.0 : 0.0;
        if (stone.out.target != out) {
          stone.isSettled = false;
          onMove?.call(stone.isWanted ? MenuMove.arrive : MenuMove.leave);
        }
        stone.out.target = out;
      }
      stone.update(dt);
      if (!stone.isSettled && stone.isInPlace) {
        stone.isSettled = true;
        onMove?.call(MenuMove.rest);
      }
      final room = saturate(stone.presence.value);
      if (!stone.isShown) {
        rest += (MenuStone.thick + joint) * room;
        // Room kept for a stone is only there at the height it will have.
        if (_arrival == Arrival.shoved && room > 0) occupied = rest - joint;
        continue;
      }

      final (:above, below: under) = stone.reach;
      final away = 1 - stone.out.value;
      stone.rest = rest + under;
      var foot = rest;
      switch (_arrival) {
        case Arrival.raised:
          foot -= raiseReach * away;
          stone.yaw = isCalm ? 0 : 0.3 * away * (stone.index.isEven ? 1 : -1);
          stone.middle.x = 0;
        case Arrival.shoved:
          // Carried a little clear of the stone below, then set down.
          foot +=
              0.15 *
              (stones.length - stone.index) *
              smoothstep(0.02, 0.3, away);
          final side = _isFromBothSides && stone.index.isOdd ? 1.0 : -1.0;
          stone.yaw = isCalm ? 0 : -0.45 * side * away;
          stone.middle.x = side * shoveReach * away;
      }
      final gap = foot - occupied - joint;
      foot = max(foot, occupied + joint);
      _touch(stone, below, max(0, gap), dt);
      stone.middle
        ..x += stone.slide.value + 0.05 * quirk(stone.index, 5.3)
        ..y = foot + under
        ..z = 0.04 * quirk(stone.index, 4.7);
      // Set down by hand, so no two quite line up.
      stone.yaw += 0.035 * quirk(stone.index, 3.3);
      rest += (above + under + joint) * room;
      occupied = foot + under + above;
      below = stone;
    }
  }

  // Shoved out from under others, a stone holds them up until it is gone.
  bool _needsRoom(MenuStone stone) =>
      stone.isWanted ||
      stone.isShown && (_count == 0 || _arrival == Arrival.shoved);

  // A stone that comes to rest on another gives, and so does the one it hits.
  void _touch(MenuStone stone, MenuStone? below, double gap, double dt) {
    final from = stone.gap;
    stone.gap = below == null ? double.infinity : gap;
    if (below == null || gap > 0.004 || from <= 0.004 || dt <= 0) return;
    if (!from.isFinite || isCalm) return;
    final force = min(2.6, 0.7 * (from - gap) / dt);
    stone.press.impulse(-force);
    below.press.impulse(-0.6 * force);
  }
}
