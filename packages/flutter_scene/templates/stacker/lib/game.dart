import 'dart:math';

/// Where the game is in its loop.
enum Phase { title, playing, over }

/// One stone, axis aligned, with its center on the ground plane at [x], [z].
class Slab {
  const Slab({
    required this.x,
    required this.z,
    required this.width,
    required this.depth,
    required this.bottom,
    required this.height,
  });

  final double x, z;
  final double width, depth;
  final double bottom, height;

  double get top => bottom + height;
  double get middle => bottom + height / 2;
}

/// What a single press did, for a view to act out.
class Drop {
  const Drop({
    required this.slab,
    required this.index,
    required this.alongX,
    required this.side,
    required this.speed,
    required this.isPerfect,
    this.offcut,
  });

  /// The slab as it was the moment it was let go.
  final Slab slab;

  /// Its place in the cairn, counting from the bottom.
  final int index;
  final bool alongX;

  /// Which way it overhung, 1 or -1.
  final double side;

  /// How fast it was moving outward, negative when it was on its way back.
  final double speed;
  final bool isPerfect;

  /// The part that fell, all of it on a miss, or null for a perfect drop.
  final Slab? offcut;

  /// How much of the slab stayed on the cairn, from 0 to 1.
  double get kept {
    final piece = offcut;
    if (piece == null) return 1;
    return 1 - piece.width * piece.depth / (slab.width * slab.depth);
  }
}

/// The rules of the game, with no knowledge of how any of it is drawn.
///
/// Time only moves in fixed steps, so the same [seed] and the same drops on the
/// same steps always build the same cairn.
class Game {
  Game({this.seed = 7}) {
    _reset();
  }

  static const double fixedStep = 1 / 120;

  /// The footprint every run starts from, and the most a streak can regrow.
  static const double fullSize = 2.6;

  /// How far off center still counts as perfect.
  static const double tolerance = 0.12;

  /// How far above the cairn the sliding slab floats.
  static const double hover = 0.3;

  /// Perfect drops in a row before the slab starts to grow back.
  static const int growthStreak = 3;
  static const double growth = 0.14;

  /// Anything thinner would be a sliver nobody could land on.
  static const double _thinnest = 0.1;

  /// A beat before a tap restarts, so a late drop does not skip the ending.
  static const double _restartDelay = 0.45;

  final int seed;
  int _runs = 0;
  late Random _random;

  Phase phase = Phase.title;
  int score = 0;
  int best = 0;

  /// Whether the run that just ended set a new [best].
  bool isNewBest = false;

  /// Perfect drops in a row.
  int streak = 0;

  /// The latest press that let go of a slab, or null before the first.
  Drop? lastDrop;

  /// The cairn from the bottom up. The first three stones are there from the
  /// start and do not count toward the score.
  final List<Slab> slabs = [];

  /// The slab waiting to be dropped, or null when there is no run.
  Slab? get sliding => phase == Phase.playing ? _sliding : null;
  late Slab _sliding;

  /// Whether the current slab slides along X, otherwise along Z.
  bool slidesAlongX = true;
  double _side = 1;
  double _height = 0.5;
  double _swing = 0;
  double _phaseTime = 0;
  double _accumulator = 0;

  Slab get top => slabs.last;

  /// The size of the sliding slab along its direction of travel.
  double get _extent => slidesAlongX ? top.width : top.depth;

  /// The center of the top slab along the same direction.
  double get _below => slidesAlongX ? top.x : top.z;

  /// Rises from 0 toward 1 with height, and never quite gets there.
  double get difficulty => 1 - exp(-score / 24);

  /// How fast the slab crosses the middle, in units per second.
  double get speed => 2.7 + 3.6 * difficulty;

  /// How far the slab travels to each side. The clearance past the cairn
  /// shrinks with height, which trades waiting time for rhythm.
  double get reach => _extent + 0.95 - 0.55 * difficulty;

  /// Signed distance of the sliding slab from the stone below it.
  double get offset => -reach * cos(_swing) * _side;

  /// Signed speed of the sliding slab along its axis.
  double get velocity => speed * sin(_swing) * _side;

  /// The one thing a player can do. Drops the slab during a run, and begins a
  /// run from anywhere else.
  void press() {
    switch (phase) {
      case Phase.title:
        start();
      case Phase.playing:
        drop();
      case Phase.over:
        if (_phaseTime >= _restartDelay) start();
    }
  }

  /// Leaves a run, or the end of one, for the title.
  void quit() {
    _reset();
    _enter(Phase.title);
  }

  void start() {
    _reset();
    _enter(Phase.playing);
    _nextSlab();
  }

  /// Lets go of the sliding slab.
  void drop() {
    if (phase != Phase.playing) return;
    final distance = offset;
    if (distance.abs() <= tolerance) {
      _landPerfect();
      return;
    }
    final overlap = _extent - distance.abs();
    if (overlap < _thinnest) {
      _miss();
      return;
    }
    _landSliced(distance, overlap);
  }

  /// Moves time forward by a frame of any length.
  void advance(double seconds) {
    // A long pause, such as a hidden tab, should not play out all at once.
    _accumulator += min(seconds, 0.1);
    // The sliver keeps rounding from moving a step into the next frame, so any
    // frame rate takes the same steps by the same moment.
    while (_accumulator > fixedStep - 1e-9) {
      _accumulator -= fixedStep;
      step(fixedStep);
    }
  }

  void step(double dt) {
    _phaseTime += dt;
    if (phase == Phase.playing) {
      // The swing is a sine, so the slab eases at the ends of its travel. Its
      // peak speed is reach times rate, which makes the rate speed over reach.
      _swing += speed / reach * dt;
      _sliding = _slabAt(_below + offset, _extent, top.top + hover);
    }
  }

  void _reset() {
    // Every run differs, yet the whole session replays from one seed.
    _random = Random(seed + _runs++);
    score = 0;
    streak = 0;
    lastDrop = null;
    isNewBest = false;
    slidesAlongX = true;
    slabs.clear();
    for (final (size, bottom, height) in const [
      (3.1, 0.32, 0.6),
      (2.84, 0.92, 0.5),
      (fullSize, 1.42, 0.56),
    ]) {
      // The wider the stone, the further it sits off center.
      final x = (size - fullSize) * 0.16;
      slabs.add(
        Slab(
          x: x,
          z: -x,
          width: size,
          depth: size,
          bottom: bottom,
          height: height,
        ),
      );
    }
    _height = top.height;
    _sliding = top;
  }

  void _enter(Phase next) {
    phase = next;
    _phaseTime = 0;
  }

  void _nextSlab() {
    _swing = 0;
    _side = _random.nextBool() ? 1 : -1;
    // Uneven courses are what make it read as stacked stone.
    _height = 0.46 + 0.16 * _random.nextDouble();
    _sliding = _slabAt(_below + offset, _extent, top.top + hover);
  }

  /// A slab like the top one, but for its place and size along the slide.
  Slab _slabAt(double center, double extent, double bottom) => Slab(
    x: slidesAlongX ? center : top.x,
    z: slidesAlongX ? top.z : center,
    width: slidesAlongX ? extent : top.width,
    depth: slidesAlongX ? top.depth : extent,
    bottom: bottom,
    height: _height,
  );

  void _landPerfect() {
    streak++;
    final extra = streak >= growthStreak ? growth : 0.0;
    lastDrop = _dropped();
    _place(_below, min(fullSize, _extent + extra));
  }

  void _landSliced(double distance, double overlap) {
    streak = 0;
    final side = distance.sign;
    final cut = distance.abs();
    // The offcut starts where the cairn below stops holding it up.
    final center = _below + side * (_extent + cut) / 2;
    lastDrop = _dropped(_slabAt(center, cut, _sliding.bottom));
    _place(_below + distance / 2, overlap);
  }

  void _miss() {
    lastDrop = _dropped(_sliding);
    isNewBest = score > best;
    best = max(best, score);
    streak = 0;
    _enter(Phase.over);
  }

  Drop _dropped([Slab? offcut]) => Drop(
    slab: _sliding,
    index: slabs.length,
    alongX: slidesAlongX,
    side: offset.sign,
    speed: velocity * offset.sign,
    isPerfect: offcut == null,
    offcut: offcut,
  );

  void _place(double center, double extent) {
    slabs.add(_slabAt(center, extent, top.top));
    score++;
    slidesAlongX = !slidesAlongX;
    _nextSlab();
  }
}
