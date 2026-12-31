// A BeamComponent's traced path through glass, mirrors and panes, the light
// it keeps where it lands, and how god rays draw it.
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/components/beam_component.dart';
// ignore: implementation_imports
import 'package:scene3d/src/god_rays.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

PhysicallyBasedMaterial _matte() => PhysicallyBasedMaterial()
  ..baseColorFactor = Vector4(1, 1, 1, 1)
  ..roughnessFactor = 1.0
  ..metallicFactor = 0.0;

final _glassDefinition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {PhysicallyBasedFeature.transmission},
);

// Clear glass with some thickness to bend through.
PhysicallyBasedMaterial _glass() =>
    PhysicallyBasedMaterial(definition: _glassDefinition)
      ..baseColorFactor = Vector4(1, 1, 1, 1)
      ..transmission = 1.0
      ..thickness = 1.0
      ..ior = 1.5;

Node _box(Vector3 size, Vector3 at, Material material) => Node(
  localTransform: Matrix4.translation(at),
  mesh: Mesh(CuboidGeometry(size), material),
);

// A node at [from] whose beam leaves along [toward].
Node _beamNode(Vector3 from, Vector3 toward, BeamComponent beam) {
  beam.direction = toward;
  return Node(localTransform: Matrix4.translation(from))..addComponent(beam);
}

// Lets the components load, then ticks the scene once.
Future<void> _tick(Scene scene) async {
  await Future<void>.delayed(Duration.zero);
  scene.update(1 / 60);
}

Vector3 _heading(BeamSegment segment) =>
    (segment.end - segment.start)..normalize();

// The red channel of the view along -Z from (0, 1, 5), by row then column.
Future<List<List<int>>> _render(Scene scene) async {
  late ByteData bytes;
  // A new pipeline's first frames can be empty.
  for (var frame = 0; frame < 6; frame++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      PerspectiveCamera(position: Vector3(0, 1, 5), target: Vector3(0, 1, 0)),
      ui.Canvas(recorder),
      viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
      pixelRatio: 1.0,
    );
    final image = await recorder.endRecording().toImage(_size, _size);
    bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    image.dispose();
  }
  return [
    for (var row = 0; row < _size; row++)
      [
        for (var column = 0; column < _size; column++)
          bytes.getUint8((row * _size + column) * 4),
      ],
  ];
}

// A black wall behind the origin, and a beam crossing the view from the left
// just above eye level.
Scene _beamAcrossView(BeamComponent beam, {bool godRays = true}) {
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..add(
      _box(
        Vector3(40, 40, 0.1),
        Vector3(0, 0, -3),
        UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
      ),
    )
    ..add(_beamNode(Vector3(-20, 1.05, 0), Vector3(1, 0, 0), beam));
  scene.godRays
    ..enabled = godRays
    ..anisotropy = 0.0
    ..density = 1.0
    ..intensity = 1.0;
  return scene;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('refractBeam', () {
    test('follows the law of refraction on the way in', () {
      final incident = Vector3(1, -1, 0)..normalize();
      final bent = refractBeam(incident, Vector3(0, 1, 0), 1 / 1.5)!;
      expect(bent.length, closeTo(1.0, 1e-6));
      // sin(in) = 1.5 * sin(out).
      expect(bent.x, closeTo(incident.x / 1.5, 1e-6));
      expect(bent.y, lessThan(0));
    });

    test('is undone on the way out', () {
      final incident = Vector3(1, -1, 0)..normalize();
      final inside = refractBeam(incident, Vector3(0, 1, 0), 1 / 1.5)!;
      final outside = refractBeam(inside, Vector3(0, 1, 0), 1.5)!;
      expect(outside.x, closeTo(incident.x, 1e-6));
      expect(outside.y, closeTo(incident.y, 1e-6));
    });

    test('gives way to reflection past the critical angle', () {
      // 60 degrees from the normal, inside glass whose critical angle is 42.
      final incident = Vector3(
        math.sin(math.pi / 3),
        -math.cos(math.pi / 3),
        0,
      );
      expect(refractBeam(incident, Vector3(0, 1, 0), 1.5), isNull);
      final back = reflectBeam(incident, Vector3(0, 1, 0));
      expect(back.x, closeTo(incident.x, 1e-6));
      expect(back.y, closeTo(-incident.y, 1e-6));
    });
  });

  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.preload();
  });

  test('materials decide what a beam does at a surface', () {
    expect(beamSurfaceResponse(_matte()), BeamSurfaceResponse.stop);
    expect(beamSurfaceResponse(_glass()), BeamSurfaceResponse.refract);
    // Thin-walled glass has nothing to bend through.
    expect(
      beamSurfaceResponse(_glass()..thickness = 0.0),
      BeamSurfaceResponse.pass,
    );
    expect(
      beamSurfaceResponse(
        _matte()
          ..metallicFactor = 1.0
          ..roughnessFactor = 0.05,
      ),
      BeamSurfaceResponse.reflect,
    );
    expect(
      beamSurfaceResponse(
        _matte()
          ..alphaMode = AlphaMode.blend
          ..baseColorFactor = Vector4(1, 1, 1, 0.5),
      ),
      BeamSurfaceResponse.pass,
    );
  }, skip: noGpu);

  test(
    'a beam bends into a glass slab and leaves it on its old heading',
    () async {
      final glass = _glass()..baseColorFactor = Vector4(0.5, 1.0, 0.25, 1.0);
      final floor = _box(Vector3(20, 0.2, 20), Vector3(0, -3, 0), _matte());
      final beam = BeamComponent(intensity: 2.0);
      final scene = Scene()
        ..add(_box(Vector3(8, 1, 8), Vector3.zero(), glass))
        ..add(floor)
        ..add(_beamNode(Vector3(-1, 3, 0), Vector3(1, -2, 0), beam));
      await _tick(scene);

      expect(beam.segments, hasLength(3));
      final into = _heading(beam.segments[0]);
      final through = _heading(beam.segments[1]);
      final out = _heading(beam.segments[2]);
      // Enters the top face at y = 0.5 and leaves the bottom one at -0.5.
      expect(beam.segments[0].end.y, closeTo(0.5, 1e-4));
      expect(beam.segments[1].end.y, closeTo(-0.5, 1e-3));
      // Steeper inside, by the law of refraction.
      expect(through.x, closeTo(into.x / 1.5, 1e-4));
      expect(out.x, closeTo(into.x, 1e-4));
      expect(out.y, closeTo(into.y, 1e-4));
      // Tinted once, on the way in.
      expect(beam.segments[0].power, Vector3(2, 2, 2));
      expect(beam.segments[2].power.x, closeTo(1.0, 1e-6));
      expect(beam.segments[2].power.y, closeTo(2.0, 1e-6));
      expect(beam.segments[2].power.z, closeTo(0.5, 1e-6));
      expect(beam.hit?.node, same(floor));
      scene.dispose();
    },
    skip: noGpu,
  );

  test('a smooth metal mirrors a beam', () async {
    final mirror = _matte()
      ..metallicFactor = 1.0
      ..roughnessFactor = 0.05;
    final beam = BeamComponent(maxDistance: 10);
    final scene = Scene()
      ..add(_box(Vector3(8, 0.2, 8), Vector3(0, -0.1, 0), mirror))
      ..add(_beamNode(Vector3(-2, 2, 0), Vector3(1, -1, 0), beam));
    await _tick(scene);

    expect(beam.segments, hasLength(2));
    final back = _heading(beam.segments[1]);
    expect(back.x, closeTo(math.sqrt1_2, 1e-4));
    expect(back.y, closeTo(math.sqrt1_2, 1e-4));
    // Nothing stopped it, so it ran out its reach.
    expect(beam.hit, isNull);
    final travelled =
        (beam.segments[0].end - beam.segments[0].start).length +
        (beam.segments[1].end - beam.segments[1].start).length;
    expect(travelled, closeTo(10.0, 1e-3));
    scene.dispose();
  }, skip: noGpu);

  test('a beam passes a translucent pane and ignores its own node', () async {
    final pane = _matte()
      ..alphaMode = AlphaMode.blend
      ..baseColorFactor = Vector4(1, 1, 1, 0.25);
    final wall = _box(Vector3(0.2, 8, 8), Vector3(4, 0, 0), _matte());
    final beam = BeamComponent(intensity: 4.0);
    final source = _beamNode(Vector3(-2, 0, 0), Vector3(1, 0, 0), beam)
      // A housing around the emitter must not stop it.
      ..add(Node(mesh: Mesh(CuboidGeometry(Vector3.all(0.5)), _matte())));
    final scene = Scene()
      ..add(_box(Vector3(0.1, 4, 4), Vector3(1, 0, 0), pane))
      ..add(wall)
      ..add(source);
    await _tick(scene);

    expect(beam.hit?.node, same(wall));
    expect(_heading(beam.segments.last).x, closeTo(1.0, 1e-6));
    // Through both faces of the pane, a quarter blocked at each.
    expect(beam.segments.last.power.x, closeTo(4.0 * 0.75 * 0.75, 1e-5));
    scene.dispose();
  }, skip: noGpu);

  test(
    'a beam that is not traced every frame waits to be marked dirty',
    () async {
      final wall = _box(Vector3(0.2, 8, 8), Vector3(4, 0, 0), _matte());
      final beam = BeamComponent(traceEveryFrame: false);
      final scene = Scene()
        ..add(wall)
        ..add(_beamNode(Vector3(0, 0, 0), Vector3(1, 0, 0), beam));
      await _tick(scene);
      expect(beam.hit?.node, same(wall));

      final nearer = _box(Vector3(0.2, 8, 8), Vector3(2, 0, 0), _matte());
      scene.add(nearer);
      scene.update(1 / 60);
      expect(beam.hit?.node, same(wall));
      beam.markDirty();
      scene.update(1 / 60);
      expect(beam.hit?.node, same(nearer));
      scene.dispose();
    },
    skip: noGpu,
  );

  test('a beam keeps a light where it lands', () async {
    final wall = _box(Vector3(0.2, 8, 8), Vector3(4, 0, 0), _matte());
    final beam = BeamComponent(color: Vector3(1, 0, 0), intensity: 5.0);
    final source = _beamNode(Vector3(0, 0, 0), Vector3(1, 0, 0), beam);
    final scene = Scene()
      ..add(wall)
      ..add(source);
    await _tick(scene);
    final lights = source.internalRenderScene!.pointLights;
    expect(lights, hasLength(1));
    expect(lights.single.worldPosition.x, closeTo(3.9, 0.05));
    expect(lights.single.light.color, Vector3(1, 0, 0));
    expect(lights.single.light.intensity, greaterThan(0));

    // Nothing to land on.
    wall.visible = false;
    scene.update(1 / 60);
    expect(lights, isEmpty);
    wall.visible = true;
    scene.update(1 / 60);
    expect(lights, hasLength(1));
    beam.landingLight = 0.0;
    scene.update(1 / 60);
    expect(lights, isEmpty);
    scene.dispose();
  }, skip: noGpu);

  test('packBeamSegments lays out each stretch in three texels', () async {
    final beam = BeamComponent(
      intensity: 2.0,
      radius: 0.02,
      glow: 3.0,
      glowRadius: 0.7,
      maxDistance: 5,
    );
    final scene = Scene()
      ..add(_beamNode(Vector3(1, 2, 3), Vector3(1, 0, 0), beam));
    await _tick(scene);
    final data = Float32List(kMaxBeamSegments * 12);
    expect(GodRaysPass.packBeamSegments([beam], data), 1);
    expect(data.sublist(0, 4), [1, 2, 3, closeTo(0.02, 1e-7)]);
    expect(data.sublist(4, 8), [6, 2, 3, closeTo(0.7, 1e-7)]);
    expect(data.sublist(8, 12), [2, 2, 2, 3]);
    beam.enabled = false;
    expect(GodRaysPass.packBeamSegments([beam], data), 0);
    scene.dispose();
  }, skip: noGpu);

  test('god rays draw a beam as a thin line in the air', () async {
    final rows = await _render(
      _beamAcrossView(BeamComponent(intensity: 2.0, glow: 0.0)),
    );
    // Just above eye level, all the way across.
    expect(rows[15][4], greaterThan(60));
    expect(rows[15][16], greaterThan(60));
    expect(rows[15][27], greaterThan(60));
    // And nowhere else.
    expect(rows[11][16], lessThan(8));
    expect(rows[20][16], lessThan(8));
  }, skip: noGpu);

  test('a beam needs god rays to show in the air', () async {
    final rows = await _render(
      _beamAcrossView(BeamComponent(intensity: 2.0), godRays: false),
    );
    expect(rows[15][16], lessThan(8));
  }, skip: noGpu);

  test('geometry in front of a beam hides it', () async {
    final scene = _beamAcrossView(BeamComponent(intensity: 2.0, glow: 0.0))
      // Covers the left half of the view, nearer than the beam.
      ..add(
        _box(
          Vector3(4, 4, 0.1),
          Vector3(-2, 1, 3),
          UnlitMaterial()..baseColorFactor = Vector4(0, 0, 0, 1),
        ),
      );
    final rows = await _render(scene);
    expect(rows[15][6], lessThan(8));
    expect(rows[15][26], greaterThan(60));
  }, skip: noGpu);

  test('the glow spreads light around the core', () async {
    final bare = await _render(
      _beamAcrossView(BeamComponent(intensity: 2.0, glow: 0.0)),
    );
    final glowing = await _render(
      _beamAcrossView(
        BeamComponent(intensity: 2.0, glow: 100.0, glowRadius: 0.8),
      ),
    );
    // Three rows off the core, about 0.45 world units.
    expect(bare[12][16], lessThan(8));
    expect(glowing[12][16], greaterThan(bare[12][16] + 15));
    // And gone ten rows off, about 1.35 units, past the glow radius.
    expect(glowing[5][16], lessThan(8));
  }, skip: noGpu);

  test('the landing light brightens the surface a beam ends on', () async {
    Scene build(double landingLight) {
      final scene = Scene()
        ..environment = EnvironmentMap.empty()
        ..add(_box(Vector3(40, 40, 0.1), Vector3(0, 0, -3), _matte()))
        ..add(
          _beamNode(
            Vector3(0, 1, 4),
            Vector3(0, 0, -1),
            BeamComponent(intensity: 40.0, landingLight: landingLight),
          ),
        );
      return scene;
    }

    final dark = await _render(build(0.0));
    final lit = await _render(build(1.0));
    expect(dark[16][16], lessThan(8));
    expect(lit[16][16], greaterThan(40));
    // A small pool of light, not the whole wall.
    expect(lit[2][2], lessThan(lit[16][16] ~/ 3));
  }, skip: noGpu);
}
