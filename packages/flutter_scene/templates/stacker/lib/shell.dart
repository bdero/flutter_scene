import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:shared_preferences/shared_preferences.dart';

/// How much detail to draw. Auto lets the engine find what the device can hold.
enum QualityChoice {
  auto('Auto', null),
  low('Low', RenderQualityTier.low),
  medium('Medium', RenderQualityTier.medium),
  high('High', RenderQualityTier.high);

  const QualityChoice(this.label, this.tier);
  final String label;
  final RenderQualityTier? tier;
}

enum FrameRateChoice {
  auto('Auto', null),
  sixty('60', 60),
  thirty('30', 30);

  const FrameRateChoice(this.label, this.limit);
  final String label;
  final double? limit;
}

/// Where the saved game lives. A test hands in one that never touches a disk.
abstract interface class SaveStore {
  Future<String?> read();
  Future<void> write(String data);
}

class PreferencesStore implements SaveStore {
  const PreferencesStore();
  static const String _key = 'cairn';

  @override
  Future<String?> read() async =>
      (await SharedPreferences.getInstance()).getString(_key);

  @override
  Future<void> write(String data) async =>
      (await SharedPreferences.getInstance()).setString(_key, data);
}

/// The player's choices and best score, saved whenever one changes.
///
/// The game never waits for storage and never fails with it. Without a store
/// that works, everything still holds for the session.
class SaveData extends ChangeNotifier {
  SaveData([this._store = const PreferencesStore()]);

  final SaveStore _store;

  QualityChoice get quality => _quality;
  QualityChoice _quality = QualityChoice.auto;
  set quality(QualityChoice value) => _change(() => _quality = value);

  FrameRateChoice get frameRate => _frameRate;
  FrameRateChoice _frameRate = FrameRateChoice.auto;
  set frameRate(FrameRateChoice value) => _change(() => _frameRate = value);

  bool get haptics => _haptics;
  bool _haptics = true;
  set haptics(bool value) => _change(() => _haptics = value);

  int get best => _best;
  int _best = 0;
  set best(int value) => _change(() => _best = value);

  /// Whether the player has landed a stone, and so needs no more hints.
  bool get hasLearned => _hasLearned;
  bool _hasLearned = false;
  set hasLearned(bool value) => _change(() => _hasLearned = value);

  void _change(void Function() apply) {
    apply();
    notifyListeners();
    _save();
  }

  Future<void> load() async {
    try {
      final text = await _store.read();
      if (text == null) return;
      final data = jsonDecode(text) as Map<String, Object?>;
      _quality = QualityChoice.values.asNameMap()[data['quality']] ?? _quality;
      _frameRate =
          FrameRateChoice.values.asNameMap()[data['frameRate']] ?? _frameRate;
      if (data['haptics'] case final bool value) _haptics = value;
      if (data['hasLearned'] case final bool value) {
        _hasLearned = _hasLearned || value;
      }
      // A run may have finished before the saved score arrived.
      if (data['best'] case final int value) _best = max(_best, value);
      notifyListeners();
    } catch (error) {
      debugPrint('Starting fresh, the saved game could not be read. $error');
    }
  }

  Future<void> _save() async {
    try {
      await _store.write(
        jsonEncode({
          'quality': _quality.name,
          'frameRate': _frameRate.name,
          'haptics': _haptics,
          'best': _best,
          'hasLearned': _hasLearned,
        }),
      );
    } catch (error) {
      debugPrint('The game could not be saved. $error');
    }
  }
}

/// Brings the parts of an overlay in one after another, and takes them out
/// together. It runs on the scene's clock, like everything else that moves.
class Entrance extends ChangeNotifier {
  Entrance([int count = 1]) : _shown = List.filled(count, 0);

  final List<double> _shown;
  Timeline _timeline = Timeline();
  bool isOpen = false;

  double operator [](int i) => _shown[i];
  bool get isVisible => _shown.any((value) => value > 0);

  void open({double delay = 0}) {
    isOpen = true;
    final from = [..._shown];
    _timeline = Timeline()
      ..stagger(
        _shown.length,
        0.05,
        (i, t) => _shown[i] = from[i] + (1 - from[i]) * t,
        start: delay,
        duration: 0.5,
        ease: Ease.outCubic,
      )
      ..play();
  }

  void close() {
    isOpen = false;
    final from = [..._shown];
    _timeline = Timeline()
      ..stagger(
        _shown.length,
        0,
        (i, t) => _shown[i] = from[i] * (1 - t),
        duration: 0.22,
        ease: Ease.inQuad,
      )
      ..play();
  }

  void update(double dt) {
    if (!_timeline.isPlaying) return;
    _timeline.update(dt);
    notifyListeners();
  }
}

/// Text in the game's one voice, light and widely spaced.
class Words extends StatelessWidget {
  const Words(
    this.text,
    this.size, {
    super.key,
    required this.color,
    this.spacing = 1.2,
    this.weight = FontWeight.w400,
  });

  final String text;
  final double size;
  final Color color;
  final double spacing;
  final FontWeight weight;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: color,
      fontSize: size,
      fontWeight: weight,
      letterSpacing: spacing,
      height: 1.2,
    ),
  );
}

/// A word to press, with a line that draws itself under it when it is chosen,
/// focused or under the pointer.
class WordButton extends StatefulWidget {
  const WordButton(
    this.label, {
    super.key,
    required this.color,
    required this.onPressed,
    this.size = 26,
    this.isChosen = false,
    this.autofocus = false,
  });

  final String label;
  final Color color;
  final VoidCallback onPressed;
  final double size;
  final bool isChosen;
  final bool autofocus;

  @override
  State<WordButton> createState() => _WordButtonState();
}

class _WordButtonState extends State<WordButton> {
  bool _isLit = false;

  @override
  Widget build(BuildContext context) {
    final line = widget.isChosen ? 1.0 : (_isLit ? 0.5 : 0.0);
    return Semantics(
      button: true,
      selected: widget.isChosen,
      child: FocusableActionDetector(
        autofocus: widget.autofocus,
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (value) => setState(() => _isLit = value),
        onShowHoverHighlight: (value) => setState(() => _isLit = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onPressed(),
          ),
          // What Enter and space mean on the web.
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) => widget.onPressed(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: Padding(
            // Keeps the target comfortable for a thumb whatever the text size.
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: line),
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              builder: (_, drawn, child) => CustomPaint(
                painter: _Underline(drawn, widget.color),
                child: child,
              ),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Words(
                  widget.label,
                  widget.size,
                  color: widget.color.withValues(
                    alpha: line > 0 || widget.size > 20 ? 1 : 0.72,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Underline extends CustomPainter {
  const _Underline(this.drawn, this.color);

  final double drawn;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (drawn <= 0) return;
    canvas.drawRect(
      Rect.fromLTWH(0, size.height - 1.5, size.width * drawn, 1.5),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_Underline old) =>
      old.drawn != drawn || old.color != color;
}

/// A sheet of the hour's own paper that wipes in from the side, or from below
/// on a tall screen, with its lines arriving one by one.
class Sheet extends StatelessWidget {
  const Sheet({
    super.key,
    required this.entrance,
    required this.paper,
    required this.title,
    required this.ink,
    required this.children,
  });

  final Entrance entrance;
  final Color paper, ink;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isPortrait = size.width < size.height;
    final safe = MediaQuery.paddingOf(context);
    final lines = [
      Padding(
        padding: const EdgeInsets.only(bottom: 26),
        child: Words(title, 15, color: ink, spacing: 7),
      ),
      ...children,
    ];
    return ListenableBuilder(
      listenable: entrance,
      builder: (context, _) {
        if (!entrance.isVisible) return const SizedBox();
        final wipe = entrance[0];
        return ClipPath(
          clipper: _Wipe(wipe, isPortrait: isPortrait),
          child: Container(
            color: paper.withValues(alpha: 0.9),
            alignment: isPortrait ? Alignment.bottomLeft : Alignment.centerLeft,
            padding:
                EdgeInsets.symmetric(
                  horizontal: isPortrait ? 40 : size.width * 0.09,
                  vertical: isPortrait ? 56 : 24,
                ) +
                safe,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, line) in lines.indexed)
                  Opacity(
                    opacity: entrance[min(i, 7)],
                    child: Transform.translate(
                      offset: Offset(-26 * (1 - entrance[min(i, 7)]), 0),
                      child: line,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// The leading edge leans as it travels and straightens as it arrives.
class _Wipe extends CustomClipper<Path> {
  const _Wipe(this.amount, {required this.isPortrait});

  final double amount;
  final bool isPortrait;

  @override
  Path getClip(Size size) {
    final lean = 1 - amount;
    if (isPortrait) {
      final y = size.height * (1 - 0.62 * amount);
      return Path()
        ..moveTo(0, y - size.height * 0.1 * lean)
        ..lineTo(size.width, y + size.height * 0.1 * lean)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
    }
    final x = size.width * 0.44 * amount;
    return Path()
      ..lineTo(x + size.width * 0.1 * lean * amount, 0)
      ..lineTo(x - size.width * 0.1 * lean * amount, size.height)
      ..lineTo(0, size.height)
      ..close();
  }

  @override
  bool shouldReclip(_Wipe old) => old.amount != amount;
}

/// A setting, as its [title] over the words to choose from.
class Choices<T> extends StatelessWidget {
  const Choices(
    this.title,
    this.options, {
    super.key,
    required this.chosen,
    required this.color,
    required this.onChosen,
  });

  final String title;
  final Map<T, String> options;
  final T chosen;
  final Color color;
  final void Function(T value) onChosen;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Words(title, 13, color: color.withValues(alpha: 0.7)),
        Wrap(
          spacing: 26,
          children: [
            for (final MapEntry(:key, :value) in options.entries)
              WordButton(
                value,
                size: 19,
                color: color,
                isChosen: key == chosen,
                onPressed: () => onChosen(key),
              ),
          ],
        ),
      ],
    ),
  );
}

/// Shown while the shaders warm up. The same dawn the scene opens on, with the
/// line of the water drawing out across it.
class Opening extends StatelessWidget {
  const Opening({super.key, required this.progress});

  final double progress;

  static const List<Color> _dawn = [
    Color(0xFFCCCBE4),
    Color(0xFFE6D3DB),
    Color(0xFFF1D6CA),
    Color(0xFFDFC9D0),
    Color(0xFFC8C0D7),
  ];

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: _dawn,
      ),
    ),
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: progress.clamp(0.04, 1)),
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOutCubic,
      builder: (context, value, _) =>
          CustomPaint(size: Size.infinite, painter: _RipplePainter(value)),
    ),
  );
}

class _RipplePainter extends CustomPainter {
  const _RipplePainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset(0, size.height * 0.02));
    final unit = size.shortestSide;
    for (var i = 0; i < 3; i++) {
      final t = (progress * 1.5 - i * 0.25).clamp(0.0, 1.0);
      if (t == 0) continue;
      final width = unit * (0.16 + 0.2 * i) * (0.6 + 0.4 * t);
      canvas.drawArc(
        // Foreshortened as the scene's own circles on the water are.
        Rect.fromCenter(center: center, width: width * 2, height: width * 1.15),
        -pi / 2,
        2 * pi * t,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = Color.fromRGBO(255, 255, 255, 0.75 - 0.2 * i),
      );
    }
  }

  @override
  bool shouldRepaint(_RipplePainter old) => old.progress != progress;
}
