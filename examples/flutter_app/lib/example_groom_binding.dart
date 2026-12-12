import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Material, Matrix4;
import 'package:flutter_scene/scene.dart';
import 'package:scene_groom/scene_groom.dart';
import 'package:vector_math/vector_math.dart'
    show Matrix4, Quaternion, Vector3, Vector4;

class ExampleGroomBinding extends StatefulWidget {
  const ExampleGroomBinding({super.key});

  @override
  State<ExampleGroomBinding> createState() => _ExampleGroomBindingState();
}

class _ExampleGroomBindingState extends State<ExampleGroomBinding> {
  GroomBindingStudy? _study;
  Object? _error;
  bool _orbit = false;
  bool _weighted = true;
  double _time = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final study = await GroomBindingStudy.load();
      if (!mounted) {
        study.scene.dispose();
        return;
      }
      setState(() => _study = study);
    } catch (error, stack) {
      debugPrint('Groom Binding failed: $error\n$stack');
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  void dispose() {
    _study?.scene.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final study = _study;
    if (study == null) {
      return Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : const Text('Could not load Groom Binding.'),
      );
    }
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        SceneView(
          study.scene,
          camera: study.camera,
          onTick: (_, dt) {
            if (!reduceMotion) _time += dt;
            study.present(_time, orbit: _orbit, weighted: _weighted);
          },
        ),
        Positioned(
          top: 16,
          left: 0,
          right: 0,
          child: Row(
            children: [
              const Expanded(child: Center(child: Text('Skinned ribbons'))),
              Expanded(
                child: Center(
                  child: Text(
                    _weighted ? 'Rigid weighted visibility' : 'Rigid ribbons',
                  ),
                ),
              ),
            ],
          ),
        ),
        Positioned(
          bottom: 14,
          left: 16,
          child: Wrap(
            spacing: 8,
            children: [
              FilterChip(
                label: const Text('Slow orbit'),
                selected: _orbit,
                onSelected: reduceMotion
                    ? null
                    : (value) => setState(() => _orbit = value),
              ),
              FilterChip(
                label: const Text('Weighted visibility control'),
                selected: _weighted,
                onSelected: (value) => setState(() => _weighted = value),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One groom and one substrate shared by two independently skinned instances.
class GroomBindingStudy {
  GroomBindingStudy._(PreprocessedMaterial fur) {
    final sample = _Swatch();
    final binding = GroomBinding.prepare(
      asset: sample.groom,
      triangles: sample.attachments,
      barycentrics: sample.barycentrics,
      surfaceTriangles: sample.triangles,
      surfaceJointIndices: sample.joints,
      surfaceJointWeights: sample.weights,
    );
    final substrate = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(.20, .082, .045, 1)
      ..roughnessFactor = .85;
    final bare = sample.surface;
    final skinned = sample.groom.buildGeometry(binding: binding);
    final rigid = sample.groom.buildGeometry();
    final left = _instance(-.66, bare, substrate);
    final right = _instance(.66, bare, substrate);
    left.root.add(Node(mesh: Mesh(skinned, fur))..skin = left.skin);
    _rightRibbon = Node(mesh: Mesh(rigid, fur));
    right.root.add(_rightRibbon);
    _visibility = StrandVisibilityPass(
      grooms: [
        StrandVisibilityGroom(
          anchor: right.root,
          offsets: sample.offsets,
          positions: sample.positions,
          radii: sample.radii,
          normals: sample.normals,
          pigment: sample.pigment,
        ),
      ],
      shadowResolution: 48,
      shadowDepthLayers: 24,
    );
    scene
      ..antiAliasingMode = AntiAliasingMode.taa
      ..addRenderPass(_visibility);
    present(0, orbit: false, weighted: true);
  }

  static Future<GroomBindingStudy> load() async {
    final fur = await loadFmatMaterial('assets/fur_strands.fmat');
    fur.parameters
      ..setVec3('pigment', Vector3(.69, .35, .18))
      ..setFloat('fiber_shading', 1);
    fur.strandMinimumPixelWidth = 1.15;
    return GroomBindingStudy._(fur);
  }

  final Scene scene = Scene();
  final OrthographicCamera camera = OrthographicCamera(
    position: Vector3(0, .35, 4),
    target: Vector3(0, .03, 0),
    projection: OrthographicProjection(size: const OrthographicSize.width(3)),
  );
  final List<Node> _hinges = [];
  late final Node _rightRibbon;
  late final StrandVisibilityPass _visibility;

  ({Node root, Skin skin}) _instance(
    double x,
    Geometry geometry,
    Material material,
  ) {
    final root = Node()..position = Vector3(x, 0, 0);
    final hinge = Node();
    final skin = Skin()
      ..joints.addAll([root, hinge])
      ..inverseBindMatrices.addAll([Matrix4.identity(), Matrix4.identity()]);
    root
      ..add(hinge)
      ..add(Node(mesh: Mesh(geometry, material))..skin = skin);
    _hinges.add(hinge);
    scene.add(root);
    return (root: root, skin: skin);
  }

  void present(double time, {required bool orbit, required bool weighted}) {
    final deformation = .89 * math.sin(time * 1.45);
    for (final hinge in _hinges) {
      hinge.rotation = Quaternion.axisAngle(Vector3(0, 0, 1), deformation);
    }
    final angle = orbit ? .38 * math.sin(time * .65) : 0.0;
    camera.position = Vector3(4 * math.sin(angle), .35, 4 * math.cos(angle));
    if (_visibility.enabled != weighted) {
      _visibility.enabled = weighted;
      _rightRibbon.visible = !weighted;
      scene.resetTemporalAntiAliasingHistory();
    } else {
      _rightRibbon.visible = !weighted;
    }
  }
}

class _Swatch {
  _Swatch() {
    const rows = 18, cols = 12;
    const vertexCount = (rows + 1) * (cols + 1);
    final vertexPositions = <Vector3>[];
    final packed = Float32List(vertexCount * 26);
    joints = Uint16List(vertexCount * 4);
    weights = Float32List(vertexCount * 4);
    final indices = <int>[];
    for (var y = 0; y <= rows; y++) {
      final v = y / rows;
      final upper = ((v - .32) / .40).clamp(0.0, 1.0);
      for (var x = 0; x <= cols; x++) {
        final u = x / cols;
        final point = Vector3(
          (u - .5) * (.58 + .14 * math.sin(v * math.pi)),
          (v - .5) * 1.20,
          -.23 * (u - .5) * (u - .5),
        );
        final vertex = vertexPositions.length;
        vertexPositions.add(point);
        joints[vertex * 4 + 1] = 1;
        weights[vertex * 4] = 1 - upper;
        weights[vertex * 4 + 1] = upper;
        final base = vertex * 26;
        packed.setAll(base, point.storage);
        packed.setAll(
          base + 3,
          Vector3(.46 * (u - .5), 0, 1).normalized().storage,
        );
        packed.setAll(base + 6, [u, v]);
        packed.setAll(base + 10, [1, 1, 1, 1]);
        packed[base + 14] = 1;
        packed[base + 17] = 1;
        packed[base + 19] = 1;
        packed.setRange(base + 22, base + 26, weights, vertex * 4);
        if (x == cols || y == rows) continue;
        final top = vertex + cols + 1;
        indices.addAll([vertex, vertex + 1, top, vertex + 1, top + 1, top]);
      }
    }
    triangles = Uint32List.fromList(indices);
    surface = SkinnedGeometry()
      ..uploadVertexData(packed, vertexCount, Uint16List.fromList(indices));

    const strandsPerTriangle = 14;
    const pointCount = 4;
    final strandCount = indices.length ~/ 3 * strandsPerTriangle;
    offsets = Uint32List(strandCount + 1);
    positions = Float32List(strandCount * pointCount * 3);
    normals = Float32List(positions.length);
    pigment = Float32List(positions.length);
    radii = Float32List(strandCount * pointCount);
    final rng = math.Random(86);
    for (var face = 0; face < indices.length ~/ 3; face++) {
      final a = vertexPositions[indices[face * 3]];
      final b = vertexPositions[indices[face * 3 + 1]];
      final c = vertexPositions[indices[face * 3 + 2]];
      for (var i = 0; i < strandsPerTriangle; i++) {
        final r = math.sqrt(rng.nextDouble());
        final t = rng.nextDouble();
        final bary = Vector3(1 - r, r * (1 - t), r * t);
        final root = a * bary.x + b * bary.y + c * bary.z;
        final curve = attachments.length;
        attachments.add(face);
        barycentrics.add(bary);
        offsets[curve] = curve * pointCount;
        final length = .035 + .045 * rng.nextDouble();
        final width = .00085 + .00075 * rng.nextDouble();
        for (var i = 0; i < pointCount; i++) {
          final h = i / (pointCount - 1);
          final p = curve * pointCount + i;
          positions.setAll(p * 3, [
            root.x + root.x * length * h * 1.4,
            root.y + length * h * h,
            root.z + length * h * (1 - h * .33),
          ]);
          normals[p * 3 + 2] = 1;
          pigment.setAll(p * 3, [.69, .35, .18]);
          radii[p] = width * (1 - h);
        }
      }
    }
    offsets.last = radii.length;
    groom = GroomAsset(
      offsets: offsets,
      positions: positions,
      radii: radii,
      normals: normals,
      attributes: {
        'light_depth': MeshAttributeData(
          Float32List(positions.length),
          components: 3,
        ),
      },
    );
  }

  final attachments = <int>[];
  final barycentrics = <Vector3>[];
  late final SkinnedGeometry surface;
  late final GroomAsset groom;
  late final Uint32List offsets, triangles;
  late final Uint16List joints;
  late final Float32List positions, radii, weights, normals, pigment;
}
