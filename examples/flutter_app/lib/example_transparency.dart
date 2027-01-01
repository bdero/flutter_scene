// Two blend modes that take sorting off the app's hands. The three glass
// panes cross each other, so no draw order is right for all of them. Sorted
// blending shows a seam where the order flips, and the order-independent
// mode blends them the same from every side. The ghost overlaps itself, and
// the depth pre-pass mode keeps its far side from showing through its near
// one.

import 'dart:math' as math;

import 'package:flutter/material.dart' hide Material;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'example_overlay.dart';
import 'example_panel.dart';
import 'example_settings.dart';

class ExampleTransparency extends StatefulWidget {
  const ExampleTransparency({super.key});

  @override
  State<ExampleTransparency> createState() => _ExampleTransparencyState();
}

class _ExampleTransparencyState extends State<ExampleTransparency> {
  final Scene scene = Scene();
  final Node _panes = Node();
  final Node _ghostGroup = Node();
  final List<PhysicallyBasedMaterial> _glass = [];
  final List<Material> _ghost = [];
  bool loaded = false;
  Object? _loadError;

  bool _orderIndependent = true;
  bool _depthPrepass = true;
  double _ghostOpacity = 0.45;

  @override
  void initState() {
    super.initState();
    const tints = [(0.95, 0.25, 0.2), (0.2, 0.75, 0.35), (0.2, 0.4, 0.95)];
    for (var i = 0; i < tints.length; i++) {
      final (r, g, b) = tints[i];
      final material = PhysicallyBasedMaterial()
        ..baseColorFactor = vm.Vector4(r, g, b, 0.5)
        ..roughnessFactor = 0.2
        ..alphaMode = AlphaMode.blend
        ..vertexColorWeight = 0.0;
      _glass.add(material);
      // Each pane is turned a third of the way round the same axis, so all
      // three cross along it.
      _panes.add(
        Node(mesh: Mesh(CuboidGeometry(vm.Vector3(2.6, 1.8, 0.02)), material))
          ..localTransform = vm.Matrix4.rotationY(i * math.pi / 3),
      );
    }
    _panes.localTransform = vm.Matrix4.translation(vm.Vector3(-1.8, 1.2, 0));
    scene.add(_panes);

    final floor = PhysicallyBasedMaterial()
      ..baseColorFactor = vm.Vector4(0.8, 0.8, 0.78, 1)
      ..roughnessFactor = 0.8
      ..vertexColorWeight = 0.0;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 14, depth: 14), floor)));
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(intensity: 3.0, castsShadow: true),
          vm.Vector3(-0.4, -1.0, -0.5),
        ),
      ),
    );
    _applyModes();
    _load();
  }

  Future<void> _load() async {
    try {
      final dash = await loadScene('assets_src/dash.glb');
      if (!mounted) return;
      dash.createAnimationClip(dash.findAnimationByName('Walk')!)
        ..loop = true
        ..play();
      _collectMaterials(dash);
      _ghostGroup
        ..add(dash)
        ..localTransform = vm.Matrix4.translation(vm.Vector3(1.8, 0, 0));
      scene.add(_ghostGroup);
      _applyModes();
      setState(() => loaded = true);
    } catch (error, stackTrace) {
      debugPrint('Transparency could not load: $error\n$stackTrace');
      if (mounted) setState(() => _loadError = error);
    }
  }

  void _collectMaterials(Node node) {
    final mesh = node.mesh;
    if (mesh != null) {
      for (final primitive in mesh.primitives) {
        _ghost.add(primitive.material);
      }
    }
    node.children.forEach(_collectMaterials);
  }

  void _applyModes() {
    for (final material in _glass) {
      material.blending = _orderIndependent
          ? MaterialBlending.orderIndependent
          : MaterialBlending.normal;
    }
    for (final material in _ghost) {
      material.blending = _depthPrepass
          ? MaterialBlending.depthPrepass
          : MaterialBlending.normal;
      if (material is PhysicallyBasedMaterial) {
        final color = material.baseColorFactor;
        material
          ..alphaMode = AlphaMode.blend
          // The fade is all in the color factor, so nothing is cut away.
          ..alphaCutoff = 0.0
          ..baseColorFactor = vm.Vector4(
            color.x,
            color.y,
            color.z,
            _ghostOpacity,
          );
      }
    }
  }

  @override
  void dispose() {
    scene.removeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final loadError = _loadError;
    if (loadError != null) {
      return ExampleLoadFailureCard(
        title: 'Transparency could not load',
        detail: '$loadError',
      );
    }
    if (!loaded) {
      return const Center(child: CircularProgressIndicator());
    }
    return Stack(
      children: [
        Positioned.fill(
          child: SceneView(
            scene,
            camera: PerspectiveCamera(
              position: vm.Vector3(0, 2.6, 7.5),
              target: vm.Vector3(0, 1.1, 0),
            ),
            onTick: (elapsed, deltaSeconds) {
              final turn = elapsed.inMicroseconds / 1e6 * 0.5;
              _panes.localTransform =
                  vm.Matrix4.translation(vm.Vector3(-1.8, 1.2, 0)) *
                  vm.Matrix4.rotationY(turn);
              _panes.markBoundsDirty();
              _ghostGroup.localTransform =
                  vm.Matrix4.translation(vm.Vector3(1.8, 0, 0)) *
                  vm.Matrix4.rotationY(-turn);
              _ghostGroup.markBoundsDirty();
              exampleSettings.applyTo(scene);
            },
          ),
        ),
        ExampleOverlay.bottomLeftPanel(
          child: ExamplePanelCard(
            icon: Icons.layers_outlined,
            title: 'Transparency',
            maxBodyHeight: 260,
            body: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Order-independent glass',
                    style: TextStyle(color: Colors.white),
                  ),
                  value: _orderIndependent,
                  onChanged: (v) => setState(() {
                    _orderIndependent = v;
                    _applyModes();
                  }),
                ),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Depth pre-pass on the ghost',
                    style: TextStyle(color: Colors.white),
                  ),
                  value: _depthPrepass,
                  onChanged: (v) => setState(() {
                    _depthPrepass = v;
                    _applyModes();
                  }),
                ),
                Row(
                  children: [
                    const SizedBox(
                      width: 110,
                      child: Text(
                        'Ghost opacity',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    Expanded(
                      child: Slider(
                        value: _ghostOpacity,
                        min: 0.1,
                        max: 0.9,
                        onChanged: (v) => setState(() {
                          _ghostOpacity = v;
                          _applyModes();
                        }),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
