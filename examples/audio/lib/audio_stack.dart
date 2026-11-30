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
  bool _renderAhead = true;
  int _bufferSize = 1024;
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
  bool get renderAhead => _renderAhead;

  /// The mix buffer of the engine, in frames (see [restart]).
  int get bufferSize => _bufferSize;

  /// Changes every time the engine is created, so a demo built on the
  /// previous one is rebuilt.
  int get generation => _generation;

  /// Ticks once per frame, after the scene advanced, for widgets that
  /// follow the nodes.
  final ValueNotifier<int> frames = ValueNotifier(0);

  /// Creates the audio engine and loads the sounds.
  Future<void> start({bool renderAhead = true, int bufferSize = 1024}) async {
    _renderAhead = renderAhead;
    _bufferSize = bufferSize;
    _error = null;
    // The engine runs SoLoud with its render-ahead ring, sized from the mix
    // buffer: it mixes one buffer ahead, and a new sound is mixed into audio
    // that is not played yet, so it is heard about one device period after
    // it was played (256 frames, about 6 ms, with a 1024-frame buffer),
    // whatever the buffer. Without the ring a sound starts at the next mix
    // buffer: up to 23 ms late with 1024 frames at 44.1 kHz, up to 93 ms
    // with 4096.
    final engine = SoloudAudioEngine(
      bufferSize: bufferSize,
      renderAheadFrames: renderAhead ? null : 0,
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

  /// Starts SoLoud again, with or without the render-ahead ring, and with
  /// another mix buffer. What is left out stays as it is.
  ///
  /// SoLoud reads those settings only when it initializes, so the engine,
  /// its sounds and SoLoud itself are torn down first. The demo on screen
  /// is rebuilt on the new engine.
  Future<void> restart({bool? renderAhead, int? bufferSize}) async {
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
    await start(
      renderAhead: renderAhead ?? _renderAhead,
      bufferSize: bufferSize ?? _bufferSize,
    );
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
