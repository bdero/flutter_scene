import 'package:flutter_scene/audio.dart';
import 'package:flutter_scene/scene.dart' show Node, Scene;
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:material_ui/material_ui.dart';

/// The sounds the demos play, loaded once per audio engine. The footstep
/// is the interface click of the buses demo.
typedef Sounds = ({AudioClip footstep, AudioClip gunshot, AudioClip siren});

/// The scene and the audio engine shared by every demo.
///
/// The scene is never rendered: [tick] advances it, which runs the
/// components of its nodes and syncs the audio, so the demos are plain
/// widgets over a scene graph that only makes sound. The listener is an
/// unrotated node at the origin, so it faces -Z: up the screen in the
/// demos' top-down view.
final class AudioStack extends ChangeNotifier {
  /// The scene the demos add their nodes to.
  final Scene scene = Scene();

  final Node _listener = Node()..addComponent(AudioListener());

  SoloudAudioEngine? _engine;
  Sounds? _sounds;
  Object? _error;
  bool _lowLatency = false;
  int _generation = 0;

  /// Whether the engine has loaded and the sounds are ready.
  bool get isReady => _sounds != null;

  /// Why the audio could not start, or null.
  Object? get error => _error;

  /// The audio engine. Only valid while [isReady].
  SoloudAudioEngine get engine => _engine!;

  /// The demo sounds. Only valid while [isReady].
  Sounds get sounds => _sounds!;

  /// Whether SoLoud runs with its render-ahead ring (see [restart]).
  bool get lowLatency => _lowLatency;

  /// Changes every time the engine is created, so a demo built on the
  /// previous one is rebuilt.
  int get generation => _generation;

  /// Ticks once per frame, after the scene advanced, for widgets that
  /// follow the nodes.
  final ValueNotifier<int> frames = ValueNotifier(0);

  /// Creates the audio engine and loads the sounds.
  Future<void> start({bool lowLatency = false}) async {
    _lowLatency = lowLatency;
    _error = null;
    // A 1024-frame mix buffer (about 23 ms at 44.1 kHz). The render-ahead
    // ring mixes that far ahead, and a new sound is mixed into audio not
    // played yet, so it can be heard about one device period after it was
    // played. Four device periods per ring (256 frames, about 6 ms) is the
    // ratio flutter_soloud's own setup uses (2048 and 512).
    final engine = SoloudAudioEngine(
      bufferSize: 1024,
      renderAheadFrames: lowLatency ? 1024 : null,
      devicePeriodFrames: lowLatency ? 256 : null,
    );
    _engine = engine;
    scene.root.addComponent(engine);
    // Added after the engine, so the listener finds it when it mounts.
    scene.root.add(_listener);
    try {
      final (footstep, gunshot, siren) = await (
        engine.loadClip('assets/sounds/footstep.mp3'),
        engine.loadClip('assets/sounds/gunshot.mp3'),
        engine.loadClip('assets/sounds/siren.mp3'),
      ).wait;
      _sounds = (footstep: footstep, gunshot: gunshot, siren: siren);
      _generation++;
    } on Object catch (error) {
      _error = error;
    }
    notifyListeners();
  }

  /// Starts SoLoud again, with or without the render-ahead ring.
  ///
  /// SoLoud reads that setting only when it initializes, so the engine,
  /// its sounds and SoLoud itself are torn down first. The demo on screen
  /// is rebuilt on the new engine.
  Future<void> restart({required bool lowLatency}) async {
    final engine = _engine;
    final sounds = _sounds;
    _sounds = null;
    notifyListeners();
    // Lets the demo dispose its nodes, which stops its voices.
    await WidgetsBinding.instance.endOfFrame;
    scene.root.remove(_listener);
    if (sounds != null) {
      for (final clip in [sounds.footstep, sounds.gunshot, sounds.siren]) {
        clip.dispose();
      }
    }
    if (engine != null) {
      final soloud = engine.system;
      scene.root.removeComponent(engine);
      soloud?.deinit();
    }
    await start(lowLatency: lowLatency);
  }

  /// Advances the scene by [deltaSeconds].
  void tick(double deltaSeconds) {
    scene.update(deltaSeconds);
    frames.value++;
  }

  @override
  void dispose() {
    final engine = _engine;
    if (engine != null) scene.root.removeComponent(engine);
    frames.dispose();
    super.dispose();
  }
}
