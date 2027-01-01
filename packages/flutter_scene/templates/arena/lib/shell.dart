import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:shared_preferences/shared_preferences.dart';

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
  bool _sound = true;
  bool _haptics = true;
  bool _hintSeen = false;
  int _best = 0;
  bool _loaded = false;

  RenderQualityTier? get quality => _quality;
  int? get frameRate => _frameRate;
  bool get sound => _sound;
  bool get haptics => _haptics;
  bool get hintSeen => _hintSeen;
  int get best => _best;

  /// Whether what was saved has been read, or could not be.
  bool get loaded => _loaded;

  set quality(RenderQualityTier? value) =>
      _keep('quality', value?.name ?? 'auto', () => _quality = value);
  set frameRate(int? value) =>
      _keep('frameRate', value ?? 0, () => _frameRate = value);
  set sound(bool value) => _keep('sound', value, () => _sound = value);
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
      if (saved['sound'] case final bool on) _sound = on;
      if (saved['haptics'] case final bool on) _haptics = on;
      if (saved['hintSeen'] case final bool seen) _hintSeen = seen;
      // A run may have ended before this arrived, so the higher one stands.
      if (saved['best'] case final int best when best > _best) _best = best;
    } catch (error) {
      debugPrint('Saved settings could not be read. $error');
    }
    _loaded = true;
    notifyListeners();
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
