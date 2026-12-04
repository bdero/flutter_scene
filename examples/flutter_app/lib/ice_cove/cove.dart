import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Quaternion, Vector3, Vector4;

import '../fur_strands_geometry.dart';
import 'coat_light.dart';
import 'groom.dart';
import 'penguin.dart';
import 'seal.dart';

class Cove {
  Cove._(
    PreprocessedMaterial chickSkin,
    this._chickFur,
    this._undercoat,
    this._water,
    this._sealFur,
    MeshGeometry sealGroom,
    EnvironmentMap studio,
  ) : _pip = Penguin(
        chickSkin,
        _undercoat,
        _chickFur,
        detail: .56,
        tint: Vector3(1, 1, 1),
      ),
      _moss = Penguin(
        chickSkin,
        _undercoat,
        _chickFur,
        detail: .37,
        tint: Vector3(1.11, 1.04, .94),
      ),
      _seal = SealPup(sealGroom, _sealFur) {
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
    _buildTerrain();
    _pip.node.name = 'Pip the penguin';
    _moss.node.name = 'Moss the penguin';
    scene
      ..add(_pip.node)
      ..add(_moss.node)
      ..add(_seal.node);
    present(0);
  }

  static Future<Cove> load() async {
    await Scene.initializeStaticResources();
    final chickFur = await loadFmatMaterial('assets/fur_strands.fmat');
    chickFur.parameters.setFloat('use_vertex_pigment', 1);
    final sealFur = await loadFmatMaterial('assets/fur_strands.fmat');
    sealFur.parameters.setVec3('pigment', Vector3(.72, .62, .53));
    final studio = await EnvironmentMap.fromEquirectImageAsset(
      assetPath: 'assets/fur_strands/studio.exr',
    );
    final sealGroom = await loadFurStrands(stride: 3);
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
      studio,
    );
  }

  static const duration = 10.0;
  final Scene scene = Scene();
  final PerspectiveCamera camera = PerspectiveCamera(
    fovRadiansY: .50,
    fovFar: 42,
  );
  final PreprocessedMaterial _chickFur, _undercoat, _sealFur;
  final PreprocessedMaterial _water;
  final Penguin _pip, _moss;
  final SealPup _seal;
  double _azimuth = -.08;
  double _elevation = .365;

  void orbit(double dx, double dy) {
    _azimuth = (_azimuth - dx * .006).clamp(-1.0, 1.0);
    _elevation = (_elevation + dy * .005).clamp(.19, .64);
  }

  void resetCamera() {
    _azimuth = -.08;
    _elevation = .365;
  }

  bool coatLighting = true;
  bool fiberShading = true;
  bool subpixelCoverage = true;
  bool penguinCloseUp = false;

  void present(
    double elapsed, {
    double aspect = 1.4,
    double pixelHeight = 860,
    bool cameraMotion = true,
  }) {
    final t = elapsed % duration;
    final cycle = 2 * math.pi * t / duration;

    final stroll = _pulse(t, 1.20, 2.05) + _pulse(t, 7.30, 2.05);
    final follow = _pulse(t, 1.67, 1.61) + _pulse(t, 7.53, 1.75);
    final closer = smooth(1.20, 3.29, t) * (1 - smooth(7.24, 9.45, t));
    final answer = _pulse(t, 3.32, 2.25);
    final reply = _pulse(t, 4.12, 1.98);
    final sealWave = _pulse(t, 5.20, 2.75);
    final pipX = 1.30 - .31 * closer;
    final pipZ = .08 - .04 * closer;
    final mossX = -.25 + .042 * answer;
    final mossZ = -.44 + .092 * answer;
    final sealX = -1.53 + .061 * sealWave;
    const sealZ = .36;

    _pip.node
      ..position = Vector3(pipX, _heightAt(pipX, pipZ) - .006, pipZ)
      ..scale = Vector3.all(.88)
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), -.06 - .26 * closer);
    _pip.pose(
      t,
      offset: .33,
      steps: stroll,
      flap: .79 * reply,
      look: -.24 * closer,
    );

    _moss.node
      ..position = Vector3(mossX, _heightAt(mossX, mossZ) - .006, mossZ)
      ..scale = Vector3.all(.73)
      ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), .13 + .22 * closer);
    _moss.pose(
      t,
      offset: 2.16,
      steps: .62 * follow + .1 * answer,
      flap: answer,
      look: .13 * closer,
    );

    _seal.node
      ..position = Vector3(sealX, _heightAt(sealX, sealZ) - .024, sealZ)
      ..rotation = Quaternion.axisAngle(
        Vector3(0, 1, 0),
        .88 + .058 * sealWave,
      );
    _seal.pose(cycle, sealWave, -.48 + .17 * _pulse(t, 2.32, 5.48));

    _water.parameters.setFloat('phase', cycle);
    final azimuth = _azimuth + (cameraMotion ? .10 * math.sin(cycle - .5) : 0);
    final distance =
        (penguinCloseUp ? 5.27 : 10.35) *
        math.max(1.0, (penguinCloseUp ? 1.22 : 1.30) / aspect);
    final elevation = penguinCloseUp
        ? math.max(.15, _elevation - .145)
        : _elevation;
    final horizontal = distance * math.cos(elevation);
    final target = penguinCloseUp
        ? Vector3((pipX + mossX) * .5, 1.14, -.04)
        : Vector3(0, .35, 0);
    camera
      ..target = target
      ..position =
          target +
          Vector3(
            horizontal * math.sin(azimuth),
            distance * math.sin(elevation),
            horizontal * math.cos(azimuth),
          );

    final viewAxis = (camera.position - camera.target).normalized();
    final minimumWidth = subpixelCoverage
        ? 2 * distance * math.tan(.25) / math.max(1.0, pixelHeight)
        : 0.0;
    for (final fur in [_chickFur, _sealFur]) {
      fur.parameters
        ..setVec3('view_axis', viewAxis)
        ..setFloat('coat_lighting', coatLighting ? 1 : 0)
        ..setFloat('fiber_shading', fiberShading ? 1 : 0)
        ..setFloat('minimum_width', minimumWidth);
    }
    _undercoat.parameters.setFloat('shadow_strength', coatLighting ? 1 : 0);
  }

  static double _edge(double angle) =>
      1 + .055 * math.sin(3 * angle + .45) + .032 * math.sin(5 * angle - .9);

  static double _cap(double y, double x, double z) {
    final crest = y < 0 ? y : math.pow(y, .49).toDouble();
    return -.105 +
        .32 * crest +
        math.sin(x * 13 + z * 7) *
            math.cos(z * 12) *
            .019 *
            smooth(.05, .94, y);
  }

  static double _heightAt(double x, double z) {
    final u = x / 3.09;
    final v = (z + .54) / 1.69;
    final edge = _edge(math.atan2(v, u));
    final nx = u / edge;
    final nz = v / edge;
    return _cap(math.sqrt(math.max(0, 1 - nx * nx - nz * nz)), nx, nz);
  }

  void _buildTerrain() {
    final terrain = _material(Vector3.all(1), .87);
    void surface(String name, Geometry geometry, Material material) {
      scene.add(
        Node(name: name, mesh: Mesh(geometry, material))
          ..shadowCastingMode = ShadowCastingMode.off,
      );
    }

    surface(
      'Layered sea ice',
      ellipsoid(
        steps: 112,
        bands: 47,
        point: (d) {
          final edge = _edge(math.atan2(d.z, d.x) - .4);
          return Vector3(
            d.x * 3.41 * edge,
            -.398 + .32 * d.y,
            d.z * 2.30 * edge,
          );
        },
        normal: (d) => Vector3(d.x / 3.41, d.y / .32, d.z / 2.30).normalized(),
        pigment: (d) {
          final seam = math.sin(42 * d.y + math.sin(8 * d.z) + 1.6 * d.x);
          final frost = smooth(-.51, .38, d.y);
          return mix(Vector3(.065, .23, .31), Vector3(.26, .57, .65), frost) *
              (1 + .12 * seam);
        },
      ),
      terrain,
    );
    surface(
      'Tidal water',
      ellipsoid(
        steps: 104,
        bands: 44,
        point: (d) {
          final edge = _edge(math.atan2(d.z, d.x) - .4);
          return Vector3(
            d.x * 3.34 * edge,
            -.224 + d.y * .162,
            d.z * 2.23 * edge,
          );
        },
        normal: (d) => Vector3(d.x / 3.34, d.y / .33, d.z / 2.23).normalized(),
        pigment: (d) => Vector3.all(1),
      ),
      _water,
    );
    surface(
      'Snow bank',
      ellipsoid(
        steps: 116,
        bands: 62,
        point: (d) {
          final edge = _edge(math.atan2(d.z, d.x));
          return Vector3(
            3.09 * edge * d.x,
            _cap(d.y, d.x, d.z),
            -.54 + 1.69 * edge * d.z,
          );
        },
        normal: (d) => Vector3(d.x / 3.09, d.y / .38, d.z / 1.69).normalized(),
        pigment: (d) {
          final detail =
              math.sin(37 * d.x + 9 * d.z) * math.cos(33 * d.z - 10 * d.y);
          final shade =
              .94 + .041 * detail + .024 * math.cos(11 * d.x + 7 * d.z);
          final snow = Vector3(.82, .91, .94) * shade;
          return mix(Vector3(.23, .52, .64), snow, smooth(.05, .42, d.y));
        },
      ),
      terrain,
    );

    final snow = _material(Vector3(.72, .85, .90), .98);
    final sideSnow = _material(Vector3(.58, .77, .83), .96);
    final ice = _material(Vector3(.27, .59, .67), .72);
    final slate = _material(Vector3(.24, .40, .46), .91);
    final print = _material(Vector3(.59, .73, .80), .98);

    for (final (x, z, width, tall) in const [
      (2.43, -.91, .49, .24),
      (2.02, -1.35, .50, .33),
      (1.66, -1.68, .39, .21),
      (2.54, -.37, .30, .14),
      (-2.32, -1.12, .56, .26),
      (-1.92, -1.56, .40, .20),
      (-2.62, -.54, .29, .16),
      (.45, -1.77, .43, .14),
    ]) {
      _place(
        snow,
        x,
        _heightAt(x, z) - .038,
        z,
        Vector3(width, tall, width * .73),
      );
    }
    for (final (x, z, width, tall) in const [
      (-2.19, -.53, .27, .14),
      (-2.37, -.46, .22, .095),
      (2.11, -.96, .24, .21),
      (2.28, -.84, .17, .082),
      (-2.02, .38, .13, .065),
      (1.83, .83, .18, .076),
    ]) {
      final rock = _place(
        slate,
        x,
        _heightAt(x, z) - tall * .15,
        z,
        Vector3(width, tall, width * .62),
      );
      rock.rotation = Quaternion.axisAngle(
        Vector3(.44, .80, .38),
        .43 + x * .2,
      );
      _place(
        sideSnow,
        x + width * .04,
        _heightAt(x, z) + tall * .59,
        z - .02,
        Vector3(width * .86, tall * .40, width * .52),
      );
    }

    for (final (x, z, w) in const [
      (2.02, 1.13, .32),
      (1.73, 1.43, .16),
      (.92, 1.69, .25),
      (-.39, 1.89, .22),
      (-1.64, 1.44, .38),
      (-2.18, 1.10, .22),
    ]) {
      final floe = _place(ice, x, -.096, z, Vector3(w, .055, w * .71));
      floe.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), x * .57);
      _place(
        sideSnow,
        x - .012,
        -.063,
        z + .025,
        Vector3(w * .86, .034, w * .60),
      );
    }

    for (var index = 0; index < 6; index++) {
      final side = index.isEven ? 1.0 : -1.0;
      final x = .42 + side * .075 - index * .078;
      final z = .98 - index * .203;
      final y = _heightAt(x, z);
      final track = _place(print, x, y + .002, z, Vector3(.042, .006, .072));
      track.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), side * .21 - .24);
      for (var toe = -1; toe <= 1; toe++) {
        final px = x + toe * .028;
        final pz = z + .059 - toe.abs() * .004;
        _place(
          print,
          px,
          _heightAt(px, pz) + .001,
          pz,
          Vector3(.015, .005, .029),
        );
      }
    }
  }

  final _pebble = SphereGeometry(radius: 1, segments: 22, rings: 14);

  Node _place(Material material, double x, double y, double z, Vector3 size) {
    final node = Node(mesh: Mesh(_pebble, material))
      ..position = Vector3(x, y, z)
      ..scale = size
      ..shadowCastingMode = ShadowCastingMode.off;
    scene.add(node);
    return node;
  }

  void dispose() => scene.dispose();
}

double _pulse(double time, double start, double length) {
  final phase = ((time - start) / length).clamp(0, 1);
  final s = math.sin(math.pi * phase);
  return s * s;
}

PhysicallyBasedMaterial _material(Vector3 color, double roughness) =>
    PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(color.x, color.y, color.z, 1)
      ..roughnessFactor = roughness;
