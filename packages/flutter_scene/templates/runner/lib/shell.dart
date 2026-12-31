import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:shared_preferences/shared_preferences.dart';

import 'game.dart';
import 'world.dart' show Palette;

/// Where settings and scores are kept. Tests hand in a map.
abstract interface class Store {
  Future<Map<String, Object?>> load();
  Future<void> save(String key, Object value);
}

class PreferencesStore implements Store {
  @override
  Future<Map<String, Object?>> load() async {
    final saved = await SharedPreferences.getInstance();
    return {for (final key in saved.getKeys()) key: saved.get(key)};
  }

  @override
  Future<void> save(String key, Object value) async {
    final saved = await SharedPreferences.getInstance();
    await switch (value) {
      final bool on => saved.setBool(key, on),
      final int number => saved.setInt(key, number),
      final double number => saved.setDouble(key, number),
      _ => saved.setString(key, '$value'),
    };
  }
}

/// What the player chose and achieved. Everything has a default, so the game
/// never waits for storage and never breaks without it.
class Settings extends ChangeNotifier {
  Settings(this._store);

  final Store _store;

  /// Null leaves the choice to the engine's governor.
  RenderQualityTier? quality;

  /// Frames per second to hold to, or null for every refresh.
  int? frameRate;
  bool haptics = true;
  bool knowsSides = false, knowsJump = false;
  int bestScore = 0;
  double bestDistance = 0;

  Future<void> load() async {
    try {
      final saved = await _store.load();
      quality = RenderQualityTier.values.asNameMap()[saved['quality']];
      frameRate = switch (saved['frameRate']) {
        final int rate when rate > 0 => rate,
        _ => null,
      };
      haptics = saved['haptics'] as bool? ?? haptics;
      knowsSides = saved['knowsSides'] as bool? ?? knowsSides;
      knowsJump = saved['knowsJump'] as bool? ?? knowsJump;
      // A run may have ended while the storage was still opening.
      bestScore = math.max(bestScore, saved['bestScore'] as int? ?? 0);
      bestDistance = math.max(
        bestDistance,
        (saved['bestDistance'] as num? ?? 0).toDouble(),
      );
    } catch (error) {
      debugPrint('Settings could not be read. $error');
    }
    notifyListeners();
  }

  /// Applies [change] and saves whatever it touched.
  void update(void Function(Settings settings) change) {
    final before = _values;
    change(this);
    _values.forEach((key, value) {
      if (value != before[key]) unawaited(_save(key, value));
    });
    notifyListeners();
  }

  Map<String, Object> get _values => {
    'quality': quality?.name ?? 'auto',
    'frameRate': frameRate ?? 0,
    'haptics': haptics,
    'knowsSides': knowsSides,
    'knowsJump': knowsJump,
    'bestScore': bestScore,
    'bestDistance': bestDistance,
  };

  Future<void> _save(String key, Object value) async {
    try {
      await _store.save(key, value);
    } catch (error) {
      debugPrint('$key could not be saved. $error');
    }
  }
}

/// All text shares one style. On the pale ink it gets a shadow that lifts it
/// off the sky.
class Label extends StatelessWidget {
  const Label(
    this.text,
    this.size, {
    super.key,
    this.spacing = 0,
    this.color = Palette.cream,
  });

  final String text;
  final double size, spacing;
  final Color color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: color,
      fontSize: size,
      height: 1.15,
      fontWeight: size > 14 ? FontWeight.w700 : FontWeight.w600,
      letterSpacing: spacing,
      fontFeatures: const [FontFeature.tabularFigures()],
      shadows: [
        if (color == Palette.cream)
          const Shadow(color: Color(0x66401A20), blurRadius: 16),
      ],
    ),
  );
}

/// A number on wheels. Each digit rolls to its place, the slow ones after
/// the fast ones.
class RollingNumber extends StatelessWidget {
  const RollingNumber(
    this.value,
    this.size, {
    super.key,
    this.color = Palette.cream,
  });

  final num value;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var place = '${value.floor()}'.length - 1; place >= 0; place--)
        _wheel(value / math.pow(10, place), place),
    ],
  );

  Widget _wheel(double turns, int place) {
    // A higher wheel waits until the ones below it are about to wrap.
    final rest = place == 0 ? 0.55 : 1 - math.pow(0.1, place).toDouble();
    final roll = saturate((turns % 1 - rest) / (1 - rest));
    final height = size * 1.15;
    Widget figure(int step) => Transform.translate(
      offset: Offset(0, height * (step - roll)),
      child: Label('${(turns.floor() + step) % 10}', size, color: color),
    );
    return ClipRect(
      child: SizedBox(
        height: height,
        child: Stack(children: [figure(0), figure(1)]),
      ),
    );
  }
}

/// A flat button that works with a finger, a mouse and the keyboard.
class PosterButton extends StatefulWidget {
  const PosterButton(
    this.label,
    this.onPressed, {
    super.key,
    this.filled = false,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback onPressed;
  final bool filled, autofocus;

  @override
  State<PosterButton> createState() => _PosterButtonState();
}

class _PosterButtonState extends State<PosterButton> {
  bool _lit = false, _down = false;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: FocusableActionDetector(
      autofocus: widget.autofocus,
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (on) => setState(() => _lit = on),
      onShowHoverHighlight: (on) => setState(() => _lit = on),
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) => widget.onPressed(),
        ),
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onPressed,
        child: AnimatedScale(
          scale: _down ? 0.94 : (_lit ? 1.04 : 1),
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutBack,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
            decoration: BoxDecoration(
              color: widget.filled
                  ? Palette.coral
                  : Palette.cream.withValues(alpha: _lit ? 0.22 : 0.1),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: Palette.cream.withValues(alpha: _lit ? 1 : 0),
                width: 1.5,
              ),
            ),
            child: Label(widget.label, 15),
          ),
        ),
      ),
    ),
  );
}

/// The pause menu and the settings, which share one sheet. [shown] runs from
/// 0 to 1 as the sheet arrives and back as it leaves.
class MenuSheet extends StatelessWidget {
  const MenuSheet({
    super.key,
    required this.shown,
    required this.settings,
    required this.showSettings,
    required this.tier,
    required this.onClose,
    required this.onSettings,
    required this.onQuit,
  });

  final double shown;
  final Settings settings;
  final bool showSettings;

  /// The tier in effect, which is what Auto chose.
  final RenderQualityTier tier;
  final VoidCallback onClose, onSettings, onQuit;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      GestureDetector(
        onTap: onClose,
        child: ColoredBox(color: Palette.night.withValues(alpha: 0.72 * shown)),
      ),
      SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                for (final (i, row) in _rows().indexed) _slideIn(i, row),
              ],
            ),
          ),
        ),
      ),
    ],
  );

  // Each row arrives a little after the one above it.
  Widget _slideIn(int index, Widget row) {
    final t = remap(shown, index * 0.09, index * 0.09 + 0.5, 0, 1, clamp: true);
    return Opacity(
      opacity: t,
      child: Transform.translate(
        offset: Offset(-90 * (1 - Ease.outBack(t)), 0),
        child: Padding(padding: const EdgeInsets.only(bottom: 14), child: row),
      ),
    );
  }

  List<Widget> _rows() => [
    Label(showSettings ? 'SETTINGS' : 'PAUSED', 34, spacing: 12),
    Container(width: 190 * shown, height: 2, color: Palette.coral),
    if (showSettings) ...[
      _choice(
        settings.quality == null
            ? 'QUALITY, AUTO CHOSE ${tier.name.toUpperCase()}'
            : 'QUALITY',
        const {
          'Auto': null,
          'Low': RenderQualityTier.low,
          'Medium': RenderQualityTier.medium,
          'High': RenderQualityTier.high,
        },
        settings.quality,
        (tier) => settings.quality = tier,
      ),
      _choice(
        'FRAME RATE',
        const {'Auto': null, '60': 60, '30': 30},
        settings.frameRate,
        (rate) => settings.frameRate = rate,
      ),
      _choice(
        'VIBRATION',
        const {'On': true, 'Off': false},
        settings.haptics,
        (on) => settings.haptics = on!,
      ),
      PosterButton('Done', onClose, autofocus: true),
    ] else ...[
      PosterButton('Keep running', onClose, filled: true, autofocus: true),
      PosterButton('Settings', onSettings),
      PosterButton('Back to title', onQuit),
    ],
  ];

  Widget _choice<T>(
    String title,
    Map<String, T?> choices,
    T? chosen,
    void Function(T? value) choose,
  ) => Column(
    children: [
      Label(title, 11, spacing: 3),
      const SizedBox(height: 10),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(:key, :value) in choices.entries)
            PosterButton(
              key,
              () => settings.update((_) => choose(value)),
              filled: value == chosen,
            ),
        ],
      ),
    ],
  );
}

/// The end of a run as a travel ticket. It feeds out of the top of the view,
/// counts the journey up, and gets stamped. [t] is seconds since the crash.
class RunTicket extends StatelessWidget {
  const RunTicket(this.run, {super.key, required this.t, required this.hour});

  final SundownRun run;
  final double t;
  final String hour;

  double _at(double from, double to) => remap(t, from, to, 0, 1, clamp: true);

  @override
  Widget build(BuildContext context) {
    final feed = 1 - Ease.outBackBy(0.03)(_at(0.95, 1.75));
    final hit = _at(2.95, 3.25);
    final jolt = hit > 0 ? math.sin(hit * 18) * (1 - hit) * 5 : 0.0;
    return Transform.translate(
      offset: Offset(jolt, -620 * feed),
      child: Transform.rotate(
        angle: 0.12 * feed - 0.02,
        child: FittedBox(fit: BoxFit.scaleDown, child: _paper()),
      ),
    );
  }

  Widget _paper() {
    final count = Ease.outCubic(_at(1.6, 2.7));
    const top = [
      Label('SUNDOWN RUN', 12, spacing: 4, color: Palette.ink),
      Label('ONE WAY', 12, spacing: 2, color: Palette.coral),
    ];
    final journey = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: 8,
      children: [
        RollingNumber(run.distance.floor() * count, 72, color: Palette.ink),
        const Padding(
          padding: EdgeInsets.only(bottom: 12),
          child: Label('METERS', 13, spacing: 3, color: Palette.ink),
        ),
      ],
    );
    final figures = [
      _figure('SHARDS', run.shards * count),
      _figure('IN A ROW', run.longestStreak * count),
      _figure('SCORE', run.score * count),
      _figure('BEST', run.bestScore),
    ];
    return CustomPaint(
      painter: _TicketPainter(count * saturate(run.distance / 1300)),
      child: SizedBox(
        width: 380,
        height: 318,
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(34, 26, 34, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: top,
                  ),
                  const SizedBox(height: 14),
                  journey,
                  Label('golden hour to $hour', 14, color: Palette.ink),
                  const Spacer(),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: figures,
                  ),
                ],
              ),
            ),
            if (run.newBest) Positioned(right: 22, top: 62, child: _stamp()),
          ],
        ),
      ),
    );
  }

  Widget _stamp() {
    final press = Ease.inQuad(_at(2.75, 2.95));
    return Opacity(
      opacity: 0.9 * press,
      child: Transform.rotate(
        angle: 0.24,
        child: Transform.scale(
          scale: 2.6 - 1.6 * press,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              border: Border.all(color: Palette.coral, width: 3.5),
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Label(
              'NEW BEST',
              19,
              spacing: 2,
              color: Palette.coral,
            ),
          ),
        ),
      ),
    );
  }

  Widget _figure(String label, num value) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 2,
    children: [
      Label(label, 10, spacing: 1.5, color: Palette.ink),
      RollingNumber(value, 24, color: Palette.ink),
    ],
  );
}

/// Cream paper with a notch in each side and a torn line between them.
class _TicketPainter extends CustomPainter {
  const _TicketPainter(this.journey);

  /// How far the run got from day into night, 0 to 1.
  final double journey;

  @override
  void paint(Canvas canvas, Size size) {
    final width = size.width, tear = size.height * 0.71;
    final notches = Path()
      ..addOval(Rect.fromCircle(center: Offset(0, tear), radius: 13))
      ..addOval(Rect.fromCircle(center: Offset(width, tear), radius: 13));
    final sheet = Path()..addRect(Offset.zero & size);
    final paper = Path.combine(PathOperation.difference, sheet, notches);
    final cream = Paint()..color = Palette.cream;
    final coral = Paint()
      ..color = Palette.coral
      ..strokeWidth = 4;
    final faint = Paint()
      ..color = Palette.ink.withValues(alpha: 0.35)
      ..strokeWidth = 2;
    canvas
      ..drawShadow(paper, const Color(0xFF1A0A18), 14, false)
      ..drawPath(paper, cream)
      ..drawRect(Rect.fromLTWH(0, 0, width, 8), coral);
    for (var x = 24.0; x < width - 24; x += 11) {
      canvas.drawLine(Offset(x, tear), Offset(x + 5, tear), faint);
    }
    // The journey, a line from the sun to the moon with a mark where it ended.
    const sun = Offset(46, 184);
    final moon = Offset(width - 46, 184);
    final end = Offset.lerp(sun, moon, journey)!;
    canvas
      ..drawLine(sun, moon, faint)
      ..drawLine(sun, end, coral)
      ..drawCircle(sun, 11, Paint()..color = Palette.gold)
      ..drawCircle(moon, 11, Paint()..color = Palette.navy)
      ..drawCircle(moon - const Offset(5, 4), 9, cream)
      ..drawCircle(end, 7, coral);
  }

  @override
  bool shouldRepaint(_TicketPainter oldDelegate) =>
      journey != oldDelegate.journey;
}

/// The first thing on screen, painted before the scene can draw. The sun
/// comes up as the shaders get ready.
class BootPainter extends CustomPainter {
  const BootPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    const sky = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xFFB98A9E), Color(0xFFFFBC78)],
    );
    final cream = Paint()
      ..color = Palette.cream
      ..strokeWidth = 2;
    final middle = size.width / 2, horizon = size.height * 0.6;
    final radius = size.shortestSide * 0.17;
    final center = Offset(middle, horizon + radius * (1.1 - 1.7 * progress));
    final reach = size.width * 0.32 * progress;
    canvas
      ..drawRect(
        Offset.zero & size,
        Paint()..shader = sky.createShader(Offset.zero & size),
      )
      ..drawLine(
        Offset(middle - reach, horizon),
        Offset(middle + reach, horizon),
        cream,
      );
    // The same slits the sun in the canyon wears.
    for (var i = 0; i < 9; i++) {
      final top = center.dy + radius * (i * 2 / 9 - 1);
      final foot = math.min(horizon, top + radius * (2 / 9 - i * 0.012));
      if (foot <= top) break;
      canvas
        ..save()
        ..clipRect(Rect.fromLTRB(0, top, size.width, foot))
        ..drawCircle(center, radius, cream)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(BootPainter oldDelegate) =>
      progress != oldDelegate.progress;
}

/// Bands of dusk that open over a cut, like the slits in the sun.
class WipePainter extends CustomPainter {
  const WipePainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    const dawn = Color(0xFFFFB56B), dusk = Color(0xFF7A3357);
    final height = size.height / 9;
    for (var i = 0; i < 9; i++) {
      final shut = 1 - Ease.inOutCubic((t - i * 0.045) / 0.6);
      if (shut == 0) continue;
      canvas.drawRect(
        Rect.fromLTWH(0, i * height, size.width, height * shut + 0.5),
        Paint()..color = Color.lerp(dawn, dusk, i / 8)!,
      );
    }
  }

  @override
  bool shouldRepaint(WipePainter oldDelegate) => t != oldDelegate.t;
}
