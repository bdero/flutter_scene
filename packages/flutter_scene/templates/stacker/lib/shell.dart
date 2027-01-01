import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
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

  bool get sound => _sound;
  bool _sound = true;
  set sound(bool value) => _change(() => _sound = value);

  int get best => _best;
  int _best = 0;
  set best(int value) => _change(() => _best = value);

  /// Whether the player has landed a stone, and so needs no more hints.
  bool get hasLearned => _hasLearned;
  bool _hasLearned = false;
  set hasLearned(bool value) => _change(() => _hasLearned = value);

  /// Whether what was saved has been read, if there was anything to read.
  bool get isLoaded => _isLoaded;
  bool _isLoaded = false;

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
      if (data['sound'] case final bool value) _sound = value;
      if (data['hasLearned'] case final bool value) {
        _hasLearned = _hasLearned || value;
      }
      // A run may have finished before the saved score arrived.
      if (data['best'] case final int value) _best = max(_best, value);
    } catch (error) {
      debugPrint('Starting fresh, the saved game could not be read. $error');
    } finally {
      _isLoaded = true;
      notifyListeners();
    }
  }

  Future<void> _save() async {
    try {
      await _store.write(
        jsonEncode({
          'quality': _quality.name,
          'frameRate': _frameRate.name,
          'haptics': _haptics,
          'sound': _sound,
          'best': _best,
          'hasLearned': _hasLearned,
        }),
      );
    } catch (error) {
      debugPrint('The game could not be saved. $error');
    }
  }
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
