import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart'
    show Aabb3, Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart';
import 'coat_light.dart';
import 'groom.dart';
import 'seal.dart';
import 'shore.dart';
import 'splash.dart';
import 'study_penguin.dart';

class Cove {
  Cove._(
    this._pip,
    this._water,
    this._sealFur,
    this._seal,
    EnvironmentMap studio,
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
    scene
      ..addRenderPass(_pip.coat)
      ..addRenderPass(_seal.coat);
    _seal.showCoat(ribbons: false);
    _floes = addShore(
      scene,
      _water,
    ).map((node) => (node: node, rest: node.position)).toList();
    _addSnow();
    _addTracks();
    _seal.node.name = 'Nori the seal';
    scene
      ..add(_pip.node)
      ..add(_seal.node)
      ..add(_splash.node);
    present(0);
  }

  static const _sealFiber = StrandFiberMaterial(
    longitudinalRoughness: .61,
    radialRoughness: .64,
    transmission: .69,
    medullaScatter: .24,
  );

  static const _penguinFiber = StrandFiberMaterial(
    longitudinalRoughness: .66,
    radialRoughness: .73,
    transmission: .58,
    medullaScatter: .35,
  );

  static Future<Cove> load() async {
    await Scene.initializeStaticResources();
    final sealFur = await loadFmatMaterial('assets/fur_strands.fmat');
    sealFur.parameters
      ..setFloat('use_vertex_pigment', 1)
      ..setFloat('fiber_roughness', _sealFiber.longitudinalRoughness)
      ..setFloat('fiber_radial_roughness', _sealFiber.radialRoughness)
      ..setFloat('fiber_transmission', _sealFiber.transmission)
      ..setFloat('fiber_ior', _sealFiber.indexOfRefraction)
      ..setFloat('fiber_cuticle_tilt', _sealFiber.cuticleTilt)
      ..setFloat('medulla_scatter', _sealFiber.medullaScatter);
    final studio = await EnvironmentMap.fromEquirectImageAsset(
      assetPath: 'assets/fur_strands/studio.exr',
    );
    return Cove._(
      await StudyPenguin.load(),
      await loadFmatMaterial('assets/ice_cove/lagoon.fmat'),
      sealFur,
      SealPup(
        await loadFurStrandBytes(),
        sealFur,
        await loadSealFlipperCards(),
        await loadFmatMaterial('assets/ice_cove/seal_face.fmat'),
      ),
      studio,
    );
  }

  static const duration = 10.0;
  static const _sealX = -.94, _sealZ = .29;
  static const _splashAt = 4.12;
  final Scene scene = Scene();
  final PerspectiveCamera camera = PerspectiveCamera(
    fovRadiansY: .50,
    fovFar: 66,
  );
  final PreprocessedMaterial _sealFur;
  final _coatMap = CoatOpacityMap(
    bounds: Aabb3.minMax(Vector3(-2.6, -.30, -2.6), Vector3(2.6, 2.45, 1.15)),
  );
  double? _lastCoatTime;
  double? _lastNoriDensity;
  final _lastCoatDirection = Vector3.zero();
  final PreprocessedMaterial _water;
  final StudyPenguin _pip;
  final SealPup _seal;
  final _splash = CoveSplash(_sealX, _sealZ);
  late final List<({Node node, Vector3 rest})> _floes;
  double _azimuth = -.08;
  double _elevation = .285;

  void orbit(double dx, double dy) {
    _azimuth = (_azimuth - dx * .006).clamp(-1.0, 1.0);
    _elevation = (_elevation + dy * .005).clamp(.19, .64);
  }

  void resetCamera() {
    _azimuth = -.08;
    _elevation = .285;
  }

  bool sealRibbons = false;
  bool sealTwoLayerResolve = false;

  CoveDensity density = CoveDensity.full;
  CoveSubject subject = CoveSubject.cove;
  bool slowTurn = false;
  bool adaptiveDensity = true;

  bool wetSeal = true;
  bool sealFaceShadows = true;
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
          .009 * _pipScale +
          (isSwinging ? lift * .169 : 0);
      final local = (world - _pip.node.position) / _pipScale;
      final c = math.cos(yaw);
      final s = math.sin(yaw);
      feet.add(
        Vector3(c * local.x - s * local.z, local.y, s * local.x + c * local.z),
      );
      footPitches.add(isSwinging ? .29 * lift * math.cos(swingU * math.pi) : 0);
    }
    final greeting = .99 * _pulse(t, 3.47, 2.27);
    _pip.pose(
      t,
      gaze: -.23 * _pulse(t, 3.95, 4.26),
      gait: sway,
      swing: lift,
      flap: greeting,
      feet: feet,
      footPitches: footPitches,
    );

    final rise = smooth(3.63, 4.45, t);
    final dive = smooth(8.10, 9.18, t);
    final surface = rise * (1 - dive);
    final elapsedSplash = t - _splashAt;
    final settle = math.max(0.0, t - 4.38);
    final bob =
        .105 * math.sin(settle * 11) * math.exp(-settle * 3.1) +
        .019 * math.sin(cycle * 3);
    final wave = _pulse(t, 4.67, 2.57);
    _seal.node
      ..visible = surface > .03
      ..position = Vector3(
        _sealX + .045 * math.sin(cycle) * surface,
        waterLevel - 1.68 + (1.63 + bob) * surface,
        _sealZ - .11 * (1 - surface),
      )
      ..scale = Vector3.all(.88)
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), .32);
    _seal.pose(cycle, wave, .10 + .14 * greeting);
    _splash.present(elapsedSplash);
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
      ..setFloat('ripple_strength', .42 + .38 * _pulse(t, 4, 1.8) + .14 * wave);
    final orbitAmount = slowTurn ? .68 : .10;
    final subjectAngle = switch (subject) {
      CoveSubject.cove => 0.0,
      CoveSubject.pip => -.19,
      CoveSubject.nori => .36,
    };
    final azimuth =
        _azimuth +
        subjectAngle +
        (cameraMotion ? orbitAmount * math.sin(cycle - .5) : 0);
    final closeUp = subject != CoveSubject.cove;
    final splashFocus = cameraMotion
        ? smooth(3.23, 4.25, t) * (1 - smooth(5.35, 7.19, t))
        : 0.0;
    final viewDistance = switch (subject) {
      CoveSubject.cove => 11.05 - 2.48 * splashFocus,
      CoveSubject.pip => 4.86,
      CoveSubject.nori => 4.12,
    };
    final distance =
        viewDistance * math.max(1.0, (closeUp ? .85 : 1.30) / aspect);
    final elevation = closeUp ? math.max(.20, _elevation - .17) : _elevation;
    final horizontal = distance * math.cos(elevation);
    final target = switch (subject) {
      CoveSubject.cove => Vector3(
        -.26 * splashFocus,
        .91,
        -.40 + .56 * splashFocus,
      ),
      CoveSubject.pip => Vector3(x, 1.05, z + .19),
      CoveSubject.nori => Vector3(_sealX + .10, .77, _sealZ + .16),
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

    final noriBudget = budget(Vector3(_sealX, .67, _sealZ), .60);
    _seal.density = noriBudget * density.noriFraction;
    _sealFur
      ..strandMinimumPixelWidth = subpixelCoverage ? 1.35 : 0
      ..parameters.setFloat('coverage_scale', 1 / math.sqrt(noriBudget));
    _sealFur.parameters
      ..setVec3('view_axis', (camera.position - camera.target).normalized())
      ..setFloat('coat_lighting', coatLighting ? 1 : 0)
      ..setFloat('fiber_shading', fiberShading ? 1 : 0)
      ..setFloat('cylinder_fibers', cylinderFibers ? 1 : 0)
      ..setFloat('stochastic_strands', stochasticCoverage ? 1 : 0);
    final key = scene.directionalLight;
    final useCylinder = fiberShading && cylinderFibers;
    _pip.coat
      ..fiberMaterial = useCylinder ? _penguinFiber : null
      ..lightDirection = -(key?.direction ?? -coatKeyAxis)
      ..keyIntensity = (key?.intensity ?? 0) * .43
      ..keyColor = key?.color ?? Vector3.all(1)
      ..useEnvironmentLighting = coatLighting
      ..multipleScatteringStrength = coatLighting ? .85 : 0
      ..ambientIntensity = scene.environmentIntensity * .42
      ..shadowStrength = coatLighting && key != null ? 1.65 : 0;
    _seal.coat
      ..frontLayerThickness = sealTwoLayerResolve ? .022 : 0
      ..fiberMaterial = useCylinder ? _sealFiber : null
      ..lightDirection = -(key?.direction ?? -coatKeyAxis)
      ..keyIntensity = (key?.intensity ?? 0) * .38
      ..keyColor = key?.color ?? Vector3.all(1)
      ..useEnvironmentLighting = coatLighting
      ..multipleScatteringStrength = coatLighting ? .85 : 0
      ..ambientIntensity = scene.environmentIntensity * .46
      ..shadowStrength = coatLighting && key != null ? 1.28 : 0;
    final wetness = wetSeal && _seal.node.visible
        ? .22 + .78 * math.max(1 - smooth(4.35, 7.72, t), dive)
        : 0.0;
    _seal.updateCoatResponse(
      wetness,
      receiveShadow: coatLighting && sealFaceShadows,
    );
    if (_seal.coat.enabled == sealRibbons) {
      _lastCoatTime = null;
      _seal.showCoat(ribbons: sealRibbons);
    }
    if (sealRibbons) _updateCoatLighting(t);
  }

  void _updateCoatLighting(double time) {
    final enabled = coatLighting && dynamicCoatLighting;
    _sealFur.parameters.setFloat('dynamic_coat', enabled ? 1 : 0);
    if (!enabled) return;
    final direction = scene.directionalLight?.direction ?? -coatKeyAxis;
    final updateInterval = adaptiveDensity && subject == CoveSubject.cove
        ? 1 / 10
        : 1 / 20;
    if (_lastCoatTime != null &&
        (time - _lastCoatTime!).abs() < updateInterval &&
        (_lastNoriDensity! - _seal.density).abs() < .035 &&
        _lastCoatDirection == direction) {
      return;
    }
    _coatMap.update([
      for (final node in _seal.coatStrands)
        (node: node, density: _seal.density),
    ], direction);
    _coatMap.bindTo(_sealFur);
    _lastCoatTime = time;
    _lastNoriDensity = _seal.density;
    _lastCoatDirection.setFrom(direction);
  }

  static const _pipScale = .75;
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
    final rest = StudyPenguin.footRest(foot);
    final side = rest.x * _pipScale;
    final forward = rest.z * _pipScale;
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
  original('Original', 1 / 3),
  medium('Medium', .5),
  full('Full', 1);

  const CoveDensity(this.label, this.noriFraction);

  final String label;
  final double noriFraction;
}
