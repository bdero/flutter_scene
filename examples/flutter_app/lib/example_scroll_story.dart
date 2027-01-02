import 'dart:math' as math;

import 'package:flutter/material.dart' hide Animation;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_settings.dart';

/// A product page whose scene is played by scrolling.
///
/// One [SceneTimeline] holds the camera's path, the doors, the wheels, the
/// paint and the light, measured in pages of the story. A
/// [ScrollSequenceClock] puts the playhead wherever the page is, so the
/// story runs forward and back under the finger.
class ExampleScrollStory extends StatefulWidget {
  const ExampleScrollStory({super.key});

  @override
  State<ExampleScrollStory> createState() => _ExampleScrollStoryState();
}

class _ExampleScrollStoryState extends State<ExampleScrollStory> {
  final Scene scene = Scene();
  final ScrollController _scroll = ScrollController();
  late final ScrollSequenceClock _clock = ScrollSequenceClock(_scroll);
  final Node _camera = Node(name: 'camera')..addComponent(CameraComponent());
  bool _loaded = false;

  static const List<(String, String)> _pages = [
    ('Scroll to drive', 'Every move on this page belongs to one timeline.'),
    ('Low and close', 'The camera follows a path, looking along another.'),
    ('Step inside', 'Nodes turn on keys of their own.'),
    ('Any color', 'A material is a value like any other.'),
    ('And away', 'Scroll back, and it all runs in reverse.'),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final car = await loadScene('assets_src/fcar.glb');
    final environment = await EnvironmentMap.fromEquirectImageAsset(
      assetPath: 'assets/little_paris_eiffel_tower.png',
    );
    if (!mounted) return;
    scene
      ..environment = environment
      ..exposure = 2.2
      ..add(car)
      ..add(_camera);
    final key = DirectionalLight(intensity: 2, castsShadow: true);
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(key, vm.Vector3(-0.6, -1, -0.4)),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 40, depth: 40),
          ShadowCatcherMaterial(shadowIntensity: 0.7),
        ),
      ),
    );
    scene.root.addComponent(
      SequenceDirectorComponent(
        sequences: [_story(car, key)],
        autoplay: 'story',
        clock: _clock,
        // Takes the steps out of a mouse wheel.
        clockSmoothing: 0.12,
      ),
    );
    setState(() => _loaded = true);
  }

  Sequence _story(Node car, DirectionalLight key) {
    final story = SceneTimeline();
    vm.Vector3 v(double x, double y, double z) => vm.Vector3(x, y, z);

    story.travel(
      _camera,
      CatmullRomPath([
        v(8.5, 3.0, 7.5),
        v(6.6, 1.0, 3.6),
        v(3.6, 2.2, 6.4),
        v(-3.5, 2.6, 7.2),
        v(-9.5, 4.2, 1.0),
      ]),
      // To the left of the car all the way, which leaves room for the words.
      lookAlong: CatmullRomPath([
        v(-1.0, 1.0, 1.2),
        v(0.9, 0.8, 1.3),
        v(-1.2, 1.2, 0.2),
        v(-1.6, 1.0, -0.7),
        v(0, 0.9, -1.6),
      ]),
      from: 0,
      to: 4,
      ease: TimelineEases.linear,
    );

    // The doors stand open for the third page. Both hinge about +Y, since
    // the model mirrors one side onto the other.
    for (final (name, turn) in const [
      ('DoorFront.R', 1.0),
      ('DoorBack.R', 0.85),
    ]) {
      final door = car.getChildByName(name)!;
      final shut = door.rotation;
      final open = shut * vm.Quaternion.axisAngle(v(0, 1, 0), turn);
      story.rotation(door, {1.3: shut, 1.9: open, 2.5: open, 2.9: shut});
    }

    for (final name in const [
      'WheelFront.L',
      'WheelFront.R',
      'WheelBack.L',
      'WheelBack.R',
    ]) {
      final wheel = car.getChildByName(name)!;
      final still = wheel.rotation;
      var turned = 0.0;
      // More than one turn, which a pair of rotation keys cannot say.
      story.number(
        {0: 0, 1: 3, 3: 3, 4: 20},
        get: () => turned,
        set: (angle) {
          turned = angle;
          wheel.rotation = still * vm.Quaternion.axisAngle(v(0, 0, 1), -angle);
        },
      );
    }
    story.position(car, {3.2: v(0, 0, 0), 4: v(1.6, 0, 0)});

    final paint = <PhysicallyBasedMaterial>{};
    void collect(Node node) {
      for (final primitive in node.mesh?.primitives ?? const []) {
        final material = primitive.material;
        if (material is PhysicallyBasedMaterial && material.name == 'CarBody') {
          paint.add(material);
        }
      }
      node.children.forEach(collect);
    }

    collect(car);
    for (final material in paint) {
      final factory = material.baseColorFactor.clone();
      story.color(
        {
          2.4: factory,
          2.85: vm.Vector4(0.02, 0.22, 0.45, 1),
          3.25: vm.Vector4(0.02, 0.22, 0.45, 1),
          3.8: vm.Vector4(0.75, 0.16, 0.05, 1),
        },
        get: () => material.baseColorFactor,
        set: (value) => material.baseColorFactor = value,
      );
    }
    story.number(
      {0: 2, 1: 5, 2: 2},
      get: () => key.intensity,
      set: (value) => key.intensity = value,
    );
    return story.build('story');
  }

  @override
  void dispose() {
    _clock.dispose();
    _scroll.dispose();
    scene.removeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        children: [
          const Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFF1F3F5), Color(0xFFCBD3DA)],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: SceneView(
              scene,
              // Nothing moves unless the page does.
              renderMode: SceneRenderMode.onDemand,
              onTick: (_, _) => exampleSettings.applyTo(scene),
            ),
          ),
          SingleChildScrollView(
            controller: _scroll,
            child: Column(
              children: [
                for (final (title, line) in _pages)
                  SizedBox(
                    height: constraints.maxHeight,
                    child: Align(
                      alignment: const Alignment(-0.85, 0.75),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: _Caption(title: title, line: line),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption({required this.title, required this.line});

  final String title;
  final String line;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF14181D);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: ink,
              fontSize: math.min(46, MediaQuery.sizeOf(context).width * 0.09),
              height: 1.05,
              fontWeight: FontWeight.w700,
              letterSpacing: -1,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            line,
            style: const TextStyle(color: ink, fontSize: 17, height: 1.4),
          ),
        ],
      ),
    );
  }
}
