import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart'
    show Aabb3, Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart';
import 'coat_light.dart';
import 'groom.dart';
import 'penguin.dart';
import 'seal.dart';
import 'shore.dart';

class Cove {
  Cove._(
    this._chickSkin,
    this._chickFur,
    this._undercoat,
    this._water,
    this._sealFur,
    StrandGeometry sealGroom,
    StrandGeometry sealHeadGroom,
    StrandGeometry Function() buildPrototypeHeadGroom,
    List<FurSegment> cheekGuards,
    EnvironmentMap studio,
  ) : _pip = Penguin(
        _chickSkin,
        _undercoat,
        _chickFur,
        detail: 1,
        tint: Vector3(1, 1, 1),
      ),
      _seal = SealPup(
        sealGroom,
        sealHeadGroom,
        buildPrototypeHeadGroom,
        _sealFur,
      ) {
    scene
      ..environment = studio
      ..exposure = 1.02
      ..environmentIntensity = .91
      ..directionalLight = DirectionalLight(
        direction: -coatKeyAxis,
        color: Vector3(1, .94, .84),
        intensity: 1.83,
        castsShadow: true,
        shadowMapResolution: 1536,
        shadowCascadeCount: 1,
        shadowMaxDistance: 19,
        shadowSoftness: .36,
        shadowAmbientStrength: .44,
        shadowDepthBias: .012,
        shadowNormalBias: .034,
      );
    _cheekPass = ShortFurPass(
      anchor: _seal.cheekAnchor,
      direction: SealPup.cheekDirection,
      capCosine: SealPup.cheekEdge,
      thickness: .052,
      segments: cheekGuards,
    )..enabled = false;
    scene.addRenderPass(_cheekPass);
    _floes = addShore(
      scene,
      _water,
    ).map((node) => (node: node, rest: node.position)).toList();
    _addSnow();
    _addTracks();
    _pip.node.name = 'Pip the penguin';
    _seal.node.name = 'Nori the seal';
    scene
      ..add(_pip.node)
      ..add(_seal.node);
    present(0);
  }

  static Future<Cove> load() async {
    await Scene.initializeStaticResources();
    final chickFur = await loadFmatMaterial('assets/fur_strands.fmat');
    chickFur.parameters
      ..setFloat('use_vertex_pigment', 1)
      ..setFloat('fiber_roughness', .57);
    final sealFur = await loadFmatMaterial('assets/fur_strands.fmat');
    sealFur.parameters
      ..setFloat('use_vertex_pigment', 1)
      ..setFloat('fiber_roughness', .61)
      ..setFloat('fiber_transmission', .69)
      ..setFloat('medulla_scatter', .24);
    final studio = await EnvironmentMap.fromEquirectImageAsset(
      assetPath: 'assets/fur_strands/studio.exr',
    );
    final sealCache = await loadFurStrandBytes();
    final sealGroom = strandGeometry(
      sealCache,
      adjustableDensity: true,
      fit: SealPup.fitCoat(head: false),
    );
    final cheekGuards = <FurSegment>[];
    final sealHeadGroom = strandGeometry(
      sealCache,
      adjustableDensity: true,
      cutout: SealPup.headFurMask,
      strandClearance: SealPup.headStrandClearance,
      fit: SealPup.fitCoat(head: true),
      guards: (segments: cheekGuards, select: SealPup.cheekGuard),
    );
    StrandGeometry buildPrototypeHead() => strandGeometry(
      sealCache,
      adjustableDensity: true,
      cutout: SealPup.cheekPrototypeMask,
      strandClearance: SealPup.headStrandClearance,
      fit: SealPup.fitCoat(head: true),
    );
    final chickSkin = await loadFmatMaterial('assets/ice_cove/chick_skin.fmat');
    final undercoat = await loadFmatMaterial('assets/ice_cove/undercoat.fmat');
    configureCoatLight(
      skin: chickSkin,
      undercoat: undercoat,
      strands: chickFur,
    );
    return Cove._(
      chickSkin,
      chickFur,
      undercoat,
      await loadFmatMaterial('assets/ice_cove/lagoon.fmat'),
      sealFur,
      sealGroom,
      sealHeadGroom,
      buildPrototypeHead,
      cheekGuards,
      studio,
    );
  }

  static const duration = 10.0;
  final Scene scene = Scene();
  final PerspectiveCamera camera = PerspectiveCamera(
    fovRadiansY: .50,
    fovFar: 66,
  );
  final PreprocessedMaterial _chickSkin, _chickFur, _undercoat, _sealFur;
  final _coatMap = CoatOpacityMap(
    bounds: Aabb3.minMax(Vector3(-2.6, -.30, -2.6), Vector3(2.6, 2.45, 1.15)),
  );
  double? _lastCoatTime;
  double? _lastPipDensity, _lastNoriDensity;
  final _lastCoatDirection = Vector3.zero();
  final PreprocessedMaterial _water;
  final Penguin _pip;
  final SealPup _seal;
  late final List<({Node node, Vector3 rest})> _floes;
  double _azimuth = -.08;
  double _elevation = .40;

  void orbit(double dx, double dy) {
    _azimuth = (_azimuth - dx * .006).clamp(-1.0, 1.0);
    _elevation = (_elevation + dy * .005).clamp(.19, .64);
  }

  void resetCamera() {
    _azimuth = -.08;
    _elevation = .40;
  }

  late final ShortFurPass _cheekPass;
  CoveCheekMode cheekMode = CoveCheekMode.ribbons;

  CoveDensity density = CoveDensity.full;
  CoveSubject subject = CoveSubject.cove;
  bool slowTurn = false;
  bool adaptiveDensity = true;

  bool coatLighting = true;
  bool dynamicCoatLighting = true;
  bool cylinderFibers = true;
  bool fiberShading = true;
  bool subpixelCoverage = true;
  bool stochasticCoverage = false;

  void present(
    double elapsed, {
    double aspect = 1.4,
    bool cameraMotion = true,
  }) {
    final t = elapsed % duration;
    final cycle = 2 * math.pi * t / duration;

    final returning = t >= 6.05;
    final from = returning ? _near : _far;
    final to = returning ? _far : _near;
    final progress = ((t - (returning ? 6.38 : 1.08)) / 2.45).clamp(0.0, 1.0);
    final move = smooth(0, 1, progress);
    final x = from.x * (1 - move) + to.x * move;
    final z = from.z * (1 - move) + to.z * move;
    final lifting = progress * 4;
    final step = math.min(lifting.floor(), 3);
    final swingU = lifting - step;
    final lift = math.pow(math.sin(math.pi * swingU), 2).toDouble();
    final sway = (step.isEven ? 1 : -1) * lift;
    final startYaw = returning ? -.37 : .17;
    final stepYaw = returning ? .67 : -.67;
    final finalYaw = returning ? .17 : -.37;
    final turnIn = smooth(0, .20, progress);
    final turnOut = smooth(.78, 1, progress);
    final yaw =
        (startYaw + (stepYaw - startYaw) * turnIn) * (1 - turnOut) +
        finalYaw * turnOut;
    final terrainY = snowHeight(x, z);
    _pip.node
      ..position = Vector3(x, terrainY, z)
      ..scale = Vector3.all(_pipScale)
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), yaw);
    final footPitches = <double>[];
    final feet = <Vector3>[];
    for (var foot = 0; foot < 2; foot++) {
      final last = step - (step % 2 == foot ? 2 : 1);
      final previous = _contact(from, to, startYaw, finalYaw, last, foot);
      final isSwinging = step % 2 == foot;
      final next = _contact(from, to, startYaw, finalYaw, step, foot);
      final landing = smooth(0, 1, swingU);
      final world = isSwinging ? mix(previous, next, landing) : previous;
      world.y =
          snowHeight(world.x, world.z) +
          .065 * _pipScale +
          (isSwinging ? lift * .169 : 0);
      final local = (world - _pip.node.position) / _pipScale;
      final c = math.cos(yaw);
      final s = math.sin(yaw);
      feet.add(
        Vector3(c * local.x - s * local.z, local.y, s * local.x + c * local.z),
      );
      footPitches.add(isSwinging ? .29 * lift * math.cos(swingU * math.pi) : 0);
    }
    final greeting = .99 * _pulse(t, 3.60, 2.16);
    _pip.pose(
      t,
      gait: sway,
      swing: lift,
      flap: greeting,
      look: -.08 - .29 * greeting,
      feet: feet,
      footPitches: footPitches,
    );

    const sealX = -1.50;
    const sealZ = -.65;
    final wave = _pulse(t, 4.77, 2.30);
    _seal.node
      ..position = Vector3(sealX, snowHeight(sealX, sealZ) - .055, sealZ)
      ..scale = Vector3.all(.88)
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), .35);
    _seal.pose(cycle, wave, .10 + .14 * greeting);
    _animateSnow(t);
    for (final (i, floe) in _floes.indexed) {
      final drift = cycle + i * 1.73;
      final rock = math.sin(2 * cycle + i * .48);
      floe.node
        ..position =
            floe.rest +
            Vector3(.052 * math.sin(drift), .032 * rock, .040 * math.cos(drift))
        ..rotation =
            Quaternion.axisAngle(
              Vector3(0, 1, 0),
              i * .88 + .19 * math.sin(drift),
            ) *
            Quaternion.axisAngle(Vector3(1, 0, 0), .12 * rock);
    }
    for (final (step, track) in _tracks.indexed) {
      track.visible = t >= 1.08 + (step + 1) * 2.45 / 4;
    }

    _water.parameters
      ..setFloat('phase', cycle)
      ..setFloat('ripple_strength', .42 + .52 * wave);
    final orbitAmount = slowTurn ? .68 : .10;
    final subjectAngle = switch (subject) {
      CoveSubject.cove => 0.0,
      CoveSubject.pip => -.19,
      CoveSubject.nori => .28,
    };
    final azimuth =
        _azimuth +
        subjectAngle +
        (cameraMotion ? orbitAmount * math.sin(cycle - .5) : 0);
    final closeUp = subject != CoveSubject.cove;
    final viewDistance = switch (subject) {
      CoveSubject.cove => 10.35,
      CoveSubject.pip => 4.61,
      CoveSubject.nori => 3.75,
    };
    final distance =
        viewDistance * math.max(1.0, (closeUp ? .85 : 1.30) / aspect);
    final elevation = closeUp ? math.max(.20, _elevation - .17) : _elevation;
    final horizontal = distance * math.cos(elevation);
    final target = switch (subject) {
      CoveSubject.cove => Vector3(0, .70, -.19),
      CoveSubject.pip => Vector3(x, 1.16, z + .18),
      CoveSubject.nori => Vector3(sealX, .53, sealZ + .36),
    };
    camera
      ..target = target
      ..position =
          target +
          Vector3(
            horizontal * math.sin(azimuth),
            distance * math.sin(elevation),
            horizontal * math.cos(azimuth),
          );

    final projection = math.tan(camera.fovRadiansY * .5);
    double budget(Vector3 center, double radius) {
      if (!adaptiveDensity) return 1;
      final size = radius / (camera.position.distanceTo(center) * projection);
      return .20 + .34 * smooth(.17, .30, size) + .46 * smooth(.31, .60, size);
    }

    final pipBudget = budget(Vector3(x, 1, z), .78);
    final noriBudget = budget(Vector3(sealX, .53, sealZ + .36), .60);
    _pip.density = pipBudget * density.pipFraction;
    _seal.density = noriBudget * density.noriFraction;
    _chickFur.parameters.setFloat('coverage_scale', 1 / math.sqrt(pipBudget));
    _sealFur.parameters.setFloat('coverage_scale', 1 / math.sqrt(noriBudget));

    final viewAxis = (camera.position - camera.target).normalized();
    for (final fur in [_chickFur, _sealFur]) {
      fur.strandMinimumPixelWidth = subpixelCoverage ? 1.35 : 0;
      fur.parameters
        ..setVec3('view_axis', viewAxis)
        ..setFloat('coat_lighting', coatLighting ? 1 : 0)
        ..setFloat('fiber_shading', fiberShading ? 1 : 0)
        ..setFloat('cylinder_fibers', cylinderFibers ? 1 : 0)
        ..setFloat('stochastic_strands', stochasticCoverage ? 1 : 0);
    }
    _undercoat.parameters.setFloat('shadow_strength', coatLighting ? 1 : 0);
    final prototype =
        subject == CoveSubject.nori &&
        cheekMode != CoveCheekMode.ribbons &&
        scene.effectiveAntiAliasingMode == AntiAliasingMode.msaa;
    if (_cheekPass.enabled != prototype) {
      _lastCoatTime = null;
      _seal.showCheekPrototype(prototype);
    }
    _cheekPass
      ..enabled = prototype
      ..showGuardHairs = cheekMode == CoveCheekMode.visibility
      ..lightDirection = -(scene.directionalLight?.direction ?? -coatKeyAxis);
    _updateCoatLighting(t);
  }

  void _updateCoatLighting(double time) {
    final materials = [_chickFur, _sealFur, _undercoat, _chickSkin];
    final enabled = coatLighting && dynamicCoatLighting;
    for (final material in materials) {
      material.parameters.setFloat('dynamic_coat', enabled ? 1 : 0);
    }
    if (!enabled) return;
    final direction = scene.directionalLight?.direction ?? -coatKeyAxis;
    final updateInterval = adaptiveDensity && subject == CoveSubject.cove
        ? 1 / 10
        : 1 / 20;
    if (_lastCoatTime != null &&
        (time - _lastCoatTime!).abs() < updateInterval &&
        (_lastPipDensity! - _pip.density).abs() < .035 &&
        (_lastNoriDensity! - _seal.density).abs() < .035 &&
        _lastCoatDirection == direction) {
      return;
    }
    _coatMap.update([
      for (final node in _pip.coatStrands) (node: node, density: _pip.density),
      for (final node in _seal.coatStrands)
        (node: node, density: _seal.density),
    ], direction);
    for (final material in materials) {
      _coatMap.bindTo(material);
    }
    _lastCoatTime = time;
    _lastPipDensity = _pip.density;
    _lastNoriDensity = _seal.density;
    _lastCoatDirection.setFrom(direction);
  }

  static const _pipScale = .91;
  static final _far = Vector3(1.48, 0, -.99);
  static final _near = Vector3(.35, 0, -1.03);

  // The anchor is an absolute contact in the cove. During the stance part
  // of a step it stays fixed even as the root travels and turns.
  static Vector3 _contact(
    Vector3 from,
    Vector3 to,
    double startYaw,
    double endYaw,
    int step,
    int foot,
  ) {
    final t = step < 0
        ? 0.0
        : step >= 2
        ? 1.0
        : (step + 1.26) / 4;
    final point = mix(from, to, smooth(0, 1, t));
    final yaw = startYaw * (1 - t) + endYaw * t;
    final side = (foot == 0 ? -.228 : .228) * _pipScale;
    const forward = .103 * _pipScale;
    point.x += math.cos(yaw) * side + math.sin(yaw) * forward;
    point.z += -math.sin(yaw) * side + math.cos(yaw) * forward;
    return point;
  }

  final _tracks = <Node>[];

  void _addTracks() {
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.58, .69, .77, 1)
      ..metallicFactor = 0
      ..roughnessFactor = 1;
    final mark = SphereGeometry(radius: 1, segments: 14, rings: 8);
    for (var step = 0; step < 4; step++) {
      final anchor = _contact(_far, _near, .17, -.37, step, step % 2);
      final track = Node(name: 'Penguin track', mesh: Mesh(mark, material))
        ..position = Vector3(
          anchor.x,
          snowHeight(anchor.x, anchor.z + .08),
          anchor.z + .08,
        )
        ..scale = Vector3(.089, .006, .126)
        ..shadowCastingMode = ShadowCastingMode.off
        ..rotation = Quaternion.axisAngle(
          Vector3(0, 1, 0),
          step.isEven ? -.24 : .13,
        );
      scene.add(track);
      _tracks.add(track);
    }
  }

  final _flakes = <({Node node, double x, double y, double z, int speed})>[];

  void _addSnow() {
    final random = math.Random(318);
    final crystal = SphereGeometry(radius: 1, segments: 7, rings: 5);
    final material = UnlitMaterial()
      ..baseColorFactor = Vector4(.89, .93, .97, 1);
    for (var index = 0; index < 68; index++) {
      final size = .006 + random.nextDouble() * .012;
      final flake = Node(name: 'Snowflake', mesh: Mesh(crystal, material))
        ..shadowCastingMode = ShadowCastingMode.off
        ..scale = Vector3(size, size * 1.08, size);
      scene.add(flake);
      _flakes.add((
        node: flake,
        x: random.nextDouble() * 9.0 - 4.5,
        y: random.nextDouble() * 4.4,
        z: random.nextDouble() * 5.6 - 3.1,
        speed: index.isEven ? 1 : 2,
      ));
    }
  }

  void _animateSnow(double time) {
    final phase = time / duration;
    for (final flake in _flakes) {
      final y = (flake.y - phase * 4.4 * flake.speed) % 4.4;
      final sway = .26 * math.sin(phase * 2 * math.pi + flake.y * 1.8);
      flake.node.position = Vector3(flake.x + sway, y - .74, flake.z);
    }
  }

  void dispose() => scene.dispose();
}

double _pulse(double time, double start, double length) {
  final phase = ((time - start) / length).clamp(0, 1);
  final s = math.sin(math.pi * phase);
  return s * s;
}

enum CoveSubject { cove, pip, nori }

enum CoveDensity {
  original('Original', .56, 1 / 3),
  medium('Medium', .78, .5),
  full('Full', 1, 1);

  const CoveDensity(this.label, this.pipFraction, this.noriFraction);

  final String label;
  final double pipFraction, noriFraction;
}

enum CoveCheekMode {
  ribbons('Original ribbons'),
  volume('Volume undercoat'),
  visibility('Volume + guard hairs');

  const CoveCheekMode(this.label);
  final String label;
}
