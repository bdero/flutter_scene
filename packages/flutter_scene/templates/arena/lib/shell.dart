import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/kit.dart' show Ease, Timeline;
import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:shared_preferences/shared_preferences.dart';

/// The overlays use one warm off-white, dimmed for anything secondary.
const Color bright = Color(0xFFFFF1DC);
const Color quiet = Color(0xA6FFF1DC);
const Color amber = Color(0xFFFFB45E);

/// Null leaves the choice to the engine, which measures and adapts.
const Map<RenderQualityTier?, String> qualityNames = {
  null: 'Auto',
  RenderQualityTier.low: 'Low',
  RenderQualityTier.medium: 'Medium',
  RenderQualityTier.high: 'High',
};
const Map<int?, String> frameRateNames = {null: 'Auto', 60: '60', 30: '30'};

/// Where settings are kept, small enough to fake in a test.
abstract interface class Store {
  Future<Map<String, Object?>> read();
  Future<void> write(String key, Object value);
}

class DeviceStore implements Store {
  final SharedPreferencesAsync _preferences = SharedPreferencesAsync();

  @override
  Future<Map<String, Object?>> read() => _preferences.getAll();

  @override
  Future<void> write(String key, Object value) => switch (value) {
    final int number => _preferences.setInt(key, number),
    final bool flag => _preferences.setBool(key, flag),
    _ => _preferences.setString(key, '$value'),
  };
}

/// What the player chose and what the game remembers for them.
///
/// Defaults apply at once and saved values arrive when they arrive. Storage
/// that fails costs the memory and nothing else.
class Settings extends ChangeNotifier {
  Settings(this._store);

  final Store _store;

  RenderQualityTier? _quality;
  int? _frameRate;
  bool _haptics = true;
  bool _hintSeen = false;
  int _best = 0;

  RenderQualityTier? get quality => _quality;
  int? get frameRate => _frameRate;
  bool get haptics => _haptics;
  bool get hintSeen => _hintSeen;
  int get best => _best;

  set quality(RenderQualityTier? value) =>
      _keep('quality', value?.name ?? 'auto', () => _quality = value);
  set frameRate(int? value) =>
      _keep('frameRate', value ?? 0, () => _frameRate = value);
  set haptics(bool value) => _keep('haptics', value, () => _haptics = value);
  set hintSeen(bool value) => _keep('hintSeen', value, () => _hintSeen = value);
  set best(int value) {
    if (value > _best) _keep('best', value, () => _best = value);
  }

  Future<void> load() async {
    try {
      final saved = await _store.read();
      final quality = saved['quality'];
      for (final tier in RenderQualityTier.values) {
        if (tier.name == quality) _quality = tier;
      }
      if (saved['frameRate'] case final int rate when rate > 0) {
        _frameRate = rate;
      }
      if (saved['haptics'] case final bool on) _haptics = on;
      if (saved['hintSeen'] case final bool seen) _hintSeen = seen;
      // A run may have ended before this arrived, so the higher one stands.
      if (saved['best'] case final int best when best > _best) _best = best;
      notifyListeners();
    } catch (error) {
      debugPrint('Saved settings could not be read. $error');
    }
  }

  void _keep(String key, Object value, VoidCallback apply) {
    apply();
    notifyListeners();
    _save(key, value);
  }

  Future<void> _save(String key, Object value) async {
    try {
      await _store.write(key, value);
    } catch (error) {
      debugPrint('$key could not be saved. $error');
    }
  }

  void buzz(Future<void> Function() feedback) {
    if (_haptics) feedback().ignore();
  }
}

Text label(
  String text, {
  double size = 17,
  Color color = bright,
  double spacing = 0.4,
}) => Text(
  text,
  style: TextStyle(
    fontSize: size,
    height: 1.2,
    color: color,
    letterSpacing: spacing,
    fontWeight: size > 30 ? FontWeight.w300 : FontWeight.w400,
  ),
);

/// A column whose rows rise into place one after another, and leave together.
class Rising extends StatefulWidget {
  const Rising({
    super.key,
    required this.shown,
    required this.children,
    this.align = CrossAxisAlignment.center,
  });

  final bool shown;
  final List<Widget> children;
  final CrossAxisAlignment align;

  @override
  State<Rising> createState() => _RisingState();
}

class _RisingState extends State<Rising> with SingleTickerProviderStateMixin {
  late final AnimationController _drive = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
    reverseDuration: const Duration(milliseconds: 240),
  );
  late List<double> _poses;
  late Timeline _entrance;

  @override
  void initState() {
    super.initState();
    _choreograph();
    if (widget.shown) _drive.forward();
  }

  @override
  void didUpdateWidget(Rising old) {
    super.didUpdateWidget(old);
    if (_poses.length != widget.children.length) _choreograph();
    if (widget.shown == old.shown) return;
    widget.shown ? _drive.forward(from: 0) : _drive.reverse(from: 1);
  }

  void _choreograph() {
    final count = widget.children.length;
    _poses = List.filled(count, 0);
    _entrance = Timeline()
      ..stagger(
        count,
        0.4 / (count + 1),
        (i, t) => _poses[i] = t,
        duration: 0.6,
        ease: Ease.outBackBy(0.05),
      );
  }

  @override
  void dispose() {
    _drive.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _drive,
      builder: (context, _) {
        if (_drive.value == 0 && !widget.shown) return const SizedBox.shrink();
        final leaving = _drive.status == AnimationStatus.reverse;
        _entrance.seek(leaving ? 9 : _drive.value * _entrance.duration);
        return IgnorePointer(
          ignoring: !widget.shown,
          child: ExcludeFocus(
            excluding: !widget.shown,
            child: Opacity(
              opacity: leaving || still ? _drive.value : 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: widget.align,
                children: [
                  for (final (i, child) in widget.children.indexed)
                    Opacity(
                      opacity: _poses[i].clamp(0, 1),
                      child: Transform.translate(
                        offset: Offset(0, still ? 0 : 22 * (1 - _poses[i])),
                        child: child,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A word that can be pressed. A stroke of light draws on beneath it when it
/// is chosen, focused or pointed at.
class InkButton extends StatefulWidget {
  const InkButton(
    this.text, {
    super.key,
    required this.onPressed,
    this.size = 19,
    this.chosen = false,
    this.autofocus = false,
  });

  final String text;
  final VoidCallback onPressed;
  final double size;
  final bool chosen;
  final bool autofocus;

  @override
  State<InkButton> createState() => _InkButtonState();
}

class _InkButtonState extends State<InkButton> {
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final lit = widget.chosen || _focused || _hovered;
    return Semantics(
      button: true,
      selected: widget.chosen,
      child: FocusableActionDetector(
        autofocus: widget.autofocus,
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (on) => setState(() => _focused = on),
        onShowHoverHighlight: (on) => setState(() => _hovered = on),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onPressed(),
          ),
          // What the browser sends for Enter.
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: (_) => widget.onPressed(),
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: () {
            setState(() => _pressed = false);
            widget.onPressed();
          },
          child: AnimatedScale(
            scale: _pressed ? 0.94 : 1,
            duration: const Duration(milliseconds: 90),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: lit ? 1 : 0),
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                builder: (_, t, child) => CustomPaint(
                  painter: _StrokePainter(t, widget.chosen),
                  child: child,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  child: Center(
                    widthFactor: 1,
                    heightFactor: 1,
                    child: label(
                      widget.text,
                      size: widget.size,
                      color: lit ? bright : quiet,
                    ),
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

class _StrokePainter extends CustomPainter {
  _StrokePainter(this.drawn, this.chosen);

  final double drawn;
  final bool chosen;

  @override
  void paint(Canvas canvas, Size size) {
    if (drawn == 0) return;
    final y = size.height - 6;
    canvas.drawLine(
      Offset(10, y),
      Offset(10 + (size.width - 20) * drawn, y),
      Paint()
        ..strokeWidth = chosen ? 2 : 1.2
        ..strokeCap = StrokeCap.round
        ..color = amber.withValues(alpha: chosen ? 1 : 0.7),
    );
  }

  @override
  bool shouldRepaint(_StrokePainter old) =>
      old.drawn != drawn || old.chosen != chosen;
}

/// A number whose digits roll to their new value like an odometer.
class RollingNumber extends StatelessWidget {
  const RollingNumber(this.value, {super.key, this.size = 44});

  final int value;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$value',
    excludeSemantics: true,
    child: TweenAnimationBuilder<double>(
      tween: Tween(end: value.toDouble()),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutBack,
      builder: (_, shown, _) => Row(
        children: [
          for (var place = '$value'.length - 1; place >= 0; place--)
            _wheel(shown.clamp(0, double.infinity), place),
        ],
      ),
    ),
  );

  Widget _wheel(double shown, int place) {
    var unit = 1.0;
    for (var i = 0; i < place; i++) {
      unit *= 10;
    }
    // A wheel turns only while the one to its right passes from 9 to 0.
    final whole = (shown / unit).floor();
    final lower = shown / unit - whole;
    final turn = place == 0 ? lower : ((lower * unit - unit + 1).clamp(0, 1));
    return ClipRect(
      child: SizedBox(
        width: size * 0.6,
        height: size * 1.2,
        child: Stack(
          alignment: Alignment.center,
          children: [
            for (final (digit, at) in [(whole, turn), (whole + 1, turn - 1)])
              Transform.translate(
                offset: Offset(0, -size * 1.2 * at),
                child: label('${digit % 10}', size: size, spacing: 0),
              ),
          ],
        ),
      ),
    );
  }
}

class PauseScreen extends StatelessWidget {
  const PauseScreen({
    super.key,
    required this.shown,
    required this.onResume,
    required this.onRestart,
    required this.onSettings,
  });

  final bool shown;
  final VoidCallback onResume;
  final VoidCallback onRestart;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) => Rising(
    shown: shown,
    children: [
      label('The night waits', size: 34, spacing: 1.5),
      const SizedBox(height: 26),
      InkButton('Resume', size: 22, onPressed: onResume, autofocus: true),
      InkButton('Start over', onPressed: onRestart),
      InkButton('Settings', onPressed: onSettings),
    ],
  );
}

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.shown,
    required this.settings,
    required this.tier,
    required this.onBack,
  });

  final bool shown;
  final Settings settings;

  /// The tier in effect, which is what Auto has settled on.
  final RenderQualityTier tier;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Rising(
    shown: shown,
    children: [
      label('Settings', size: 34, spacing: 1.5),
      const SizedBox(height: 22),
      _row(
        'Quality',
        qualityNames,
        settings.quality,
        (value) => settings.quality = value,
      ),
      label(
        settings.quality == null
            ? 'Auto is using ${qualityNames[tier]} on this device'
            : 'Auto adapts to this device as you play',
        size: 13,
        color: quiet,
      ),
      const SizedBox(height: 14),
      _row(
        'Frame rate',
        frameRateNames,
        settings.frameRate,
        (value) => settings.frameRate = value,
      ),
      const SizedBox(height: 14),
      _row('Haptics', const {true: 'On', false: 'Off'}, settings.haptics, (on) {
        settings.haptics = on;
        settings.buzz(HapticFeedback.lightImpact);
      }),
      const SizedBox(height: 22),
      InkButton('Done', size: 22, onPressed: onBack, autofocus: true),
    ],
  );

  Widget _row<T>(
    String name,
    Map<T, String> options,
    T current,
    ValueChanged<T> onChanged,
  ) => Column(
    children: [
      label(name, size: 14, color: quiet),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final MapEntry(key: value, value: text) in options.entries)
            InkButton(
              text,
              size: 18,
              chosen: value == current,
              onPressed: () => onChanged(value),
            ),
        ],
      ),
    ],
  );
}
