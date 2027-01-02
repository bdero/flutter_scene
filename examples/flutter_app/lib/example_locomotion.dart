import 'dart:math' as math;

import 'package:flutter/material.dart' hide Animation;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';
import 'lighting_panel.dart';

/// A character driven by an animation graph, on ground that is not flat.
///
/// One speed blends idle, walk and run in step with each other, a state
/// machine jumps and lands, and a blink plays over all of it under a mask.
/// After the animation each foot finds the ground under it, and the head
/// turns to a light that circles the walker. The panel shows the graph's own
/// description of itself, which `dart run flutter_scene:dev animation` reads
/// from outside.
class ExampleLocomotion extends StatefulWidget {
  const ExampleLocomotion({super.key});

  @override
  State<ExampleLocomotion> createState() => _ExampleLocomotionState();
}

class _ExampleLocomotionState extends State<ExampleLocomotion> {
  final Scene scene = Scene();
  bool _loaded = false;

  _Walker? _walker;
  final Node _light = Node(name: 'light');
  final PerspectiveCamera _camera = PerspectiveCamera();
  double _sinceLabel = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final dash = await loadScene('assets_src/dash.glb');
    if (!mounted) return;

    scene.add(
      Node(
        mesh: Mesh(
          _groundGeometry(),
          PhysicallyBasedMaterial()
            ..baseColorFactor = vm.Vector4(0.34, 0.47, 0.36, 1)
            ..roughnessFactor = 0.95
            ..vertexColorWeight = 1,
        ),
      ),
    );
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(intensity: 3, castsShadow: true),
          vm.Vector3(-0.5, -1, -0.35),
        ),
      ),
    );
    _light
      ..mesh = Mesh(
        SphereGeometry(radius: 0.12),
        PhysicallyBasedMaterial()
          ..baseColorFactor = vm.Vector4(0, 0, 0, 1)
          ..emissiveFactor = vm.Vector4(1, 0.75, 0.3, 1)
          ..emissiveStrength = 6
          ..vertexColorWeight = 0,
      )
      ..addComponent(
        PointLightComponent(
          PointLight(color: vm.Vector3(1, 0.75, 0.4), intensity: 12, range: 8),
        ),
      );
    scene.add(_light);
    scene.skybox = Skybox(GradientSkySource());

    final walker = _walker = _Walker(dash, lookAt: _light);
    scene.add(walker.body);
    setState(() => _loaded = true);
  }

  @override
  void dispose() {
    scene.removeAll();
    super.dispose();
  }

  void _tick(Duration elapsed, double deltaSeconds) {
    exampleSettings.applyTo(scene);
    final walker = _walker!..advance(deltaSeconds);
    final t = elapsed.inMicroseconds / 1e6;
    final at = walker.body.position;
    final ahead = walker.heading + 0.3 + math.sin(t * 0.5);
    _light.position =
        at +
        vm.Vector3(
          math.sin(ahead) * 3,
          2.2 + math.sin(t * 0.8) * 0.9,
          math.cos(ahead) * 3,
        );
    // Ahead and to the side, swaying, where both the feet and the face show.
    final side = walker.heading + 0.7 + math.sin(t * 0.15) * 0.45;
    _camera
      ..position = at + vm.Vector3(math.sin(side) * 6, 1.7, math.cos(side) * 6)
      ..target = at + vm.Vector3(0, 1.0, 0);
    // A few times a second is plenty to read.
    _sinceLabel += deltaSeconds;
    if (_sinceLabel > 0.15) {
      _sinceLabel = 0;
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final walker = _walker!;
    return Stack(
      children: [
        Positioned.fill(
          child: SceneView(scene, camera: _camera, onTick: _tick),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.directions_walk,
            title: 'Animation graph',
            width: 320,
            maxBodyHeight: 400,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LabeledSlider(
                  label: 'Speed',
                  value: walker.speed.value,
                  min: 0,
                  max: _Walker.runSpeed,
                  onChanged: (v) => setState(() => walker.speed.value = v),
                ),
                LabeledSlider(
                  label: 'Feet find ground',
                  value: walker.feet.weight,
                  min: 0,
                  max: 1,
                  onChanged: (v) => setState(() => walker.feet.weight = v),
                ),
                LabeledSlider(
                  label: 'Look at the light',
                  value: walker.look.weight,
                  min: 0,
                  max: 1,
                  onChanged: (v) => setState(() => walker.look.weight = v),
                ),
                const SizedBox(height: 8),
                FilledButton.tonal(
                  // Held for a moment, so one pressed in the air still goes.
                  onPressed: () => walker.jump.fire(hold: 0.2),
                  child: const Text('Jump'),
                ),
                const SizedBox(height: 8),
                Text(
                  'feet miss the ground by up to '
                  '${(walker.feet.miss * 1000).toStringAsFixed(1)} mm',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                Text(
                  _summary(walker.animation.describe()),
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The states playing and the clips under them, off the graph's own
  /// description.
  static String _summary(Map<String, Object?> graph) {
    final lines = <String>[];
    void visit(Object? part, int depth) {
      if (part is! Map) return;
      final name = part['state'] ?? part['clip'];
      final weight = part['weight'];
      final shown = name != null && weight is double;
      if (shown) {
        lines.add('${'  ' * depth}$name  ${(weight * 100).round()}%');
      }
      for (final value in part.values) {
        if (value is List) {
          for (final item in value) {
            visit(item, shown ? depth + 1 : depth);
          }
        } else {
          visit(value, shown ? depth + 1 : depth);
        }
      }
    }

    visit(graph['root'], 0);
    return lines.join('\n');
  }
}

/// The height of the rolling ground, in meters.
double _groundHeight(double x, double z) {
  final roll = 0.22 * math.sin(x * 0.9) * math.cos(z * 0.7);
  final bumps = 0.07 * math.sin(x * 3.1 + 0.7) * math.sin(z * 2.7);
  return roll + bumps;
}

vm.Vector3 _groundNormal(double x, double z) {
  const d = 0.05;
  return vm.Vector3(
    (_groundHeight(x - d, z) - _groundHeight(x + d, z)) / (2 * d),
    1,
    (_groundHeight(x, z - d) - _groundHeight(x, z + d)) / (2 * d),
  )..normalize();
}

MeshGeometry _groundGeometry() {
  const half = 14.0;
  const cells = 140;
  const size = 2 * half / cells;
  final builder = GeometryBuilder(deduplicate: false);
  for (var j = 0; j <= cells; j++) {
    for (var i = 0; i <= cells; i++) {
      final x = -half + i * size;
      final z = -half + j * size;
      // A quiet check, so the eye has something to judge the feet against.
      final light = (x.floor() + z.floor()).isEven ? 1.0 : 0.8;
      builder
        ..normal(_groundNormal(x, z))
        ..color(vm.Vector4(light, light, light, 1))
        ..addVertex(vm.Vector3(x, _groundHeight(x, z), z));
    }
  }
  const row = cells + 1;
  for (var j = 0; j < cells; j++) {
    for (var i = 0; i < cells; i++) {
      final a = j * row + i;
      builder
        ..addTriangle(a, a + row, a + 1)
        ..addTriangle(a + 1, a + row, a + row + 1);
    }
  }
  return builder.build();
}

/// Dash, walking a circle.
class _Walker {
  _Walker(Node dash, {required Node lookAt}) {
    Animation clip(String name) => dash.findAnimationByName(name)!;
    final graph = AnimationGraph();
    speed = graph.number('speed', value: 1.8);
    grounded = graph.boolean('grounded', value: true);
    jump = graph.trigger('jump');
    blink = graph.trigger('blink');
    graph.root = AnimationOneShotNode(
      AnimationStateMachineNode(
        states: [
          AnimationGraphState(
            'move',
            AnimationBlendSpace1D(speed, smoothing: 0.15, {
              0: AnimationClipNode(clip('Idle')),
              walkSpeed: AnimationClipNode(clip('Walk')),
              runSpeed: AnimationClipNode(clip('Run')),
            }),
          ),
          AnimationGraphState(
            'rise',
            AnimationClipNode(clip('JumpStart'), loop: false),
          ),
          AnimationGraphState(
            'land',
            AnimationClipNode(clip('JumpLand'), loop: false),
          ),
        ],
        transitions: [
          AnimationGraphTransition(
            from: 'move',
            to: 'rise',
            when: [jump.fired, grounded.isTrue],
            duration: 0.08,
          ),
          AnimationGraphTransition(
            from: 'rise',
            to: 'land',
            when: [grounded.isTrue, AnimationCondition.after(0.2)],
            duration: 0.06,
          ),
          AnimationGraphTransition(
            from: 'land',
            to: 'move',
            when: [AnimationCondition.after(0.6)],
          ),
        ],
      ),
      AnimationClipNode(clip('Blink'), loop: false),
      trigger: blink,
      fadeIn: 0.03,
      fadeOut: 0.03,
      // The clip poses the whole body, and only the lids are wanted.
      mask: AnimationMask(include: {'Eyes', 'Eye.L', 'Eye.R', 'EyesClosed'}),
    );
    animation = AnimationGraphComponent(graph);
    animation.stateChanges.listen((change) {
      // The leap leaves the ground as its state is entered.
      if (change.to == 'rise') {
        _rising = 4.6;
        grounded.value = false;
      }
    });

    body.add(dash);
    // Before anything plays, since it reads the way the head faces at rest.
    look = LookAtComponent.facing(
      dash.getChildByName('Head')!,
      dash,
      targetNode: lookAt,
      smoothing: 0.2,
      weight: 0.8,
    );
    final legs = [
      for (final side in ['L', 'R'])
        TwoBoneIkComponent(dash.getChildByName('Foot.$side')!),
    ];
    feet = _FeetOnGround(dash.getChildByName('Root')!, body, legs);
    dash
      ..addComponent(animation)
      ..addComponent(feet)
      ..addComponent(look);
    legs.forEach(dash.addComponent);
  }

  static const double walkSpeed = 1.8;
  static const double runSpeed = 4.5;
  static const double _circle = 5;

  /// What stands at the walker's place and turns with it.
  final Node body = Node(name: 'walker');

  late final AnimationNumber speed;
  late final AnimationBoolean grounded;
  late final AnimationTrigger jump;
  late final AnimationTrigger blink;
  late final AnimationGraphComponent animation;
  late final _FeetOnGround feet;
  late final LookAtComponent look;

  double _around = 0;
  double _height = 0;
  double _rising = 0;
  double _untilBlink = 2;

  /// The way the walker faces, as a turn from +Z.
  double get heading => _around + math.pi / 2;

  void advance(double deltaSeconds) {
    _around += speed.value / _circle * deltaSeconds;
    final x = math.sin(_around) * _circle;
    final z = math.cos(_around) * _circle;

    if (!grounded.value) {
      _rising -= 12 * deltaSeconds;
      _height += _rising * deltaSeconds;
      if (_height <= 0) {
        _height = 0;
        grounded.value = true;
      }
    }
    feet.airborne = !grounded.value;
    body
      ..position = vm.Vector3(x, _groundHeight(x, z) + _height, z)
      ..rotation = vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), heading);

    _untilBlink -= deltaSeconds;
    if (_untilBlink <= 0) {
      blink.fire();
      _untilBlink = 1.5 + 2.5 * ((_around * 7.3) % 1);
    }
  }
}

/// Lowers the hips to the lower foot, then tells each leg where the ground
/// has its foot.
///
/// Runs after the animation and before the legs, so it reads where the walk
/// put each foot this frame and moves that by the lie of the land.
class _FeetOnGround extends PoseModifierComponent {
  _FeetOnGround(this.hips, this.body, this.legs) : super(order: -1);

  final Node hips;
  final Node body;
  final List<TwoBoneIkComponent> legs;

  /// In the air the feet are the animation's own.
  bool airborne = false;

  double _share = 0;

  /// The furthest a foot has been from where it was told to go over the
  /// last second or so, in meters. A leg that cannot reach shows up here.
  double get miss => _miss;
  double _miss = 0;

  @override
  void modifyPose(double deltaSeconds) {
    _share +=
        ((airborne ? 0 : 1) - _share) * smoothingWeight(deltaSeconds, rate: 12);
    final share = _share * weight;
    final base = body.position;
    final here = _groundHeight(base.x, base.z);
    _miss *= 1 - smoothingWeight(deltaSeconds, rate: 1);
    for (final leg in legs) {
      if (!airborne) _miss = math.max(_miss, leg.miss);
    }
    final goals = [
      for (final leg in legs) leg.tip.globalTransform.getTranslation().clone(),
    ];
    var lowest = 0.0;
    for (final goal in goals) {
      final rise = _groundHeight(goal.x, goal.z) - here;
      goal.y += rise * share;
      lowest = math.min(lowest, rise * share);
    }
    final inParent = hips.parent!.globalTransform.clone()..invert();
    move(hips, hips.position + inParent.rotated3(vm.Vector3(0, lowest, 0)));
    for (var i = 0; i < legs.length; i++) {
      legs[i].target = goals[i];
      // The leg keeps whatever turn the foot has when it runs, so lay the
      // foot along the slope now.
      final foot = legs[i].tip;
      final toParent = foot.parent!.globalTransform.clone()..invert();
      final slope = vm.Vector3(
        0,
        1,
        0,
      ).lerp(_groundNormal(goals[i].x, goals[i].z), share);
      final tilt = vm.Quaternion.fromTwoVectors(
        toParent.rotated3(vm.Vector3(0, 1, 0)).normalized(),
        toParent.rotated3(slope).normalized(),
      );
      turn(foot, tilt * foot.rotation);
    }
  }
}
