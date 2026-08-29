/// The viewport's terrain tool: sculpting and painting strokes over a live
/// [TerrainComponent], committed to the document once per stroke.
///
/// A stroke edits the live terrain while the pointer is down (the store's
/// dirty rects give immediate visual feedback) and reports the touched
/// regions once on release; the viewport commits them through the
/// `setTerrainRegions` command, so a whole stroke is one undo step and a
/// stroke that touched nothing leaves no history entry.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

import '../inspector/property_editors.dart' show SliderNumberField;
import '../shell/editor_theme.dart';

/// What the armed terrain tool does to the ground under a stroke.
enum TerrainToolMode {
  /// Raise the ground; the alt modifier digs.
  raise,

  /// Pull samples toward their neighbours' average.
  smooth,

  /// Pull samples toward the height sampled at stroke start (or the
  /// explicit target).
  flatten,

  /// Paint the selected palette layer; the alt modifier hands texels back
  /// to the autoshader.
  paint,

  /// Punch holes; the alt modifier fills them back in.
  hole,
}

/// The sculpting tool's settings, held apart from the viewport so the
/// palette and the stroke read one brush and settings survive the viewport
/// closing.
class TerrainToolController extends ChangeNotifier {
  bool _active = false;
  TerrainToolMode _mode = TerrainToolMode.raise;
  double _radius = 8.0;
  double _strength = 4.0;
  double _falloff = 0.5;
  TerrainFalloffProfile _profile = TerrainFalloffProfile.smooth;
  int _paintLayer = 1;
  double? _minSlopeDegrees;
  double? _maxSlopeDegrees;

  /// Whether the tool takes the primary button instead of the gizmo.
  bool get active => _active;
  set active(bool value) {
    if (_active == value) return;
    _active = value;
    notifyListeners();
  }

  /// What a stroke does.
  TerrainToolMode get mode => _mode;
  set mode(TerrainToolMode value) {
    if (_mode == value) return;
    _mode = value;
    notifyListeners();
  }

  /// How far the brush reaches, in world units.
  double get radius => _radius;
  set radius(double value) {
    _radius = value.clamp(0.25, 256.0);
    notifyListeners();
  }

  /// How hard a stroke pushes, per second.
  double get strength => _strength;
  set strength(double value) {
    _strength = value;
    notifyListeners();
  }

  /// Where full strength ends, as a fraction of the radius.
  double get falloff => _falloff;
  set falloff(double value) {
    _falloff = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  /// The brush edge shape.
  TerrainFalloffProfile get profile => _profile;
  set profile(TerrainFalloffProfile value) {
    if (_profile == value) return;
    _profile = value;
    notifyListeners();
  }

  /// The palette layer [TerrainToolMode.paint] lays down.
  int get paintLayer => _paintLayer;
  set paintLayer(int value) {
    _paintLayer = value.clamp(0, 31);
    notifyListeners();
  }

  /// A slope mask on the brush, degrees, or null for no floor.
  double? get minSlopeDegrees => _minSlopeDegrees;
  set minSlopeDegrees(double? value) {
    _minSlopeDegrees = value;
    notifyListeners();
  }

  /// A slope mask on the brush, degrees, or null for no ceiling.
  double? get maxSlopeDegrees => _maxSlopeDegrees;
  set maxSlopeDegrees(double? value) {
    _maxSlopeDegrees = value;
    notifyListeners();
  }

  /// The engine brush for one dab, [inverted] by the alt modifier.
  TerrainBrush brush({bool inverted = false, double flattenTarget = 0}) =>
      TerrainBrush(
        kind: switch (_mode) {
          TerrainToolMode.raise => TerrainBrushKind.raise,
          TerrainToolMode.smooth => TerrainBrushKind.smooth,
          TerrainToolMode.flatten => TerrainBrushKind.flatten,
          _ => TerrainBrushKind.raise,
        },
        radius: _radius,
        strength: inverted && _mode == TerrainToolMode.raise
            ? -_strength
            : _strength,
        falloff: _falloff,
        profile: _profile,
        targetHeight: flattenTarget,
        minSlopeDegrees: _minSlopeDegrees,
        maxSlopeDegrees: _maxSlopeDegrees,
      );
}

/// One stroke over a live terrain, pointer down to pointer up.
class TerrainStroke {
  /// Begins a stroke on [terrain].
  TerrainStroke({required this.terrain});

  /// The live terrain being edited.
  final TerrainComponent terrain;

  final Set<TerrainRegionCoord> _touched = {};
  bool _sampledFlattenTarget = false;
  double _flattenTarget = 0;

  /// Whether any dab changed the ground.
  bool get touched => _touched.isNotEmpty;

  /// Applies one dab at terrain-local [point] for [deltaSeconds] of stroke.
  void dab(
    TerrainToolController tool,
    vm.Vector3 point,
    double deltaSeconds, {
    bool inverted = false,
  }) {
    // Flatten levels toward the height under the first dab, the eyedropper
    // artists expect.
    if (tool.mode == TerrainToolMode.flatten && !_sampledFlattenTarget) {
      _flattenTarget = terrain.heightAt(point.x, point.z) ?? 0;
      _sampledFlattenTarget = true;
    }
    final data = terrain.data;
    final before = data.revision;
    switch (tool.mode) {
      case TerrainToolMode.raise:
      case TerrainToolMode.smooth:
      case TerrainToolMode.flatten:
        sculptTerrain(
          data,
          brush: tool.brush(inverted: inverted, flattenTarget: _flattenTarget),
          x: point.x,
          z: point.z,
          deltaSeconds: deltaSeconds,
        );
      case TerrainToolMode.paint:
        if (inverted) {
          paintTerrainAutoshader(
            data,
            brush: tool.brush(),
            autoshader: true,
            x: point.x,
            z: point.z,
          );
        } else {
          paintTerrainLayer(
            data,
            brush: tool.brush(),
            layer: tool.paintLayer,
            x: point.x,
            z: point.z,
            deltaSeconds: deltaSeconds,
          );
        }
      case TerrainToolMode.hole:
        paintTerrainHole(
          data,
          brush: tool.brush(),
          hole: !inverted,
          x: point.x,
          z: point.z,
        );
    }
    if (data.revision == before) return;
    // The dirty rects belong to the terrain component's per-frame drain; the
    // stroke only records which regions changed, read before the drain runs.
    _touched.addAll(data.dirtyRegionCoords);
  }

  /// The touched regions' samples, encoded as the `setTerrainRegions`
  /// command takes them.
  Map<String, Object?> encodedRegions() => {
    for (final coord in _touched)
      if (terrain.data.region(coord) case final region?)
        '${coord.x},${coord.z}': {
          'heights': base64Encode(region.heightsToBytes()),
          'control': base64Encode(region.controlToBytes()),
        },
  };
}

/// The live terrain on [node] or its children, or null when there is none.
/// Terrain region render nodes hang under the terrain node, so a viewport
/// hit on one resolves to the parent's component.
TerrainComponent? terrainOf(Node? node) {
  var current = node;
  while (current != null) {
    final terrain = current.getComponent<TerrainComponent>();
    if (terrain != null) return terrain;
    current = current.parent;
  }
  return null;
}

/// The floating brush palette shown while the terrain tool is armed. Sits
/// over the viewport because a brush is adjusted mid-stroke, between dabs.
class TerrainBrushPalette extends StatelessWidget {
  /// Shows and edits [tool].
  const TerrainBrushPalette({
    required this.tool,
    this.layerNames = const [],
    super.key,
  });

  /// The tool whose brush this edits.
  final TerrainToolController tool;

  /// The palette layer names, for the paint-layer picker.
  final List<String> layerNames;

  static const _modes = <(TerrainToolMode, IconData, String)>[
    (TerrainToolMode.raise, Icons.landscape, 'Raise, alt digs'),
    (TerrainToolMode.smooth, Icons.blur_on, 'Smooth'),
    (TerrainToolMode.flatten, Icons.vertical_align_center, 'Flatten'),
    (TerrainToolMode.paint, Icons.brush, 'Paint, alt restores autoshader'),
    (TerrainToolMode.hole, Icons.cut, 'Hole, alt fills'),
  ];

  static const _profiles = <(TerrainFalloffProfile, String)>[
    (TerrainFalloffProfile.smooth, 'Smooth'),
    (TerrainFalloffProfile.linear, 'Linear'),
    (TerrainFalloffProfile.sphere, 'Sphere'),
    (TerrainFalloffProfile.tip, 'Tip'),
  ];

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: tool,
      builder: (context, _) => Container(
        width: 216,
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: BoxDecoration(
          color: editorPanelColor.withValues(alpha: 0.95),
          border: Border.all(color: editorLineColor),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Terrain', style: editorBodyText),
            const SizedBox(height: 8),
            Row(
              children: [
                for (final (mode, icon, tip) in _modes)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Tooltip(
                      message: tip,
                      child: InkWell(
                        onTap: () => tool.mode = mode,
                        child: Container(
                          width: 30,
                          height: 26,
                          decoration: BoxDecoration(
                            color: tool.mode == mode
                                ? editorAccentColor
                                : editorRaisedColor,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Icon(
                            icon,
                            size: 15,
                            color: tool.mode == mode
                                ? editorSurfaceColor
                                : editorTextColor,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            SliderNumberField(
              label: 'Size',
              value: tool.radius,
              min: 0.25,
              max: 64,
              fractionDigits: 2,
              onPreview: (_) {},
              onCommit: (value) => tool.radius = value,
            ),
            SliderNumberField(
              label: 'Strength',
              value: tool.strength,
              min: 0.1,
              max: 20,
              fractionDigits: 2,
              onPreview: (_) {},
              onCommit: (value) => tool.strength = value,
            ),
            SliderNumberField(
              label: 'Falloff',
              value: tool.falloff,
              min: 0,
              max: 1,
              fractionDigits: 2,
              onPreview: (_) {},
              onCommit: (value) => tool.falloff = value,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Text('Edge', style: editorDetailText),
                const SizedBox(width: 8),
                Expanded(
                  child: DropdownButton<TerrainFalloffProfile>(
                    value: tool.profile,
                    isExpanded: true,
                    isDense: true,
                    style: editorBodyText,
                    dropdownColor: editorPanelColor,
                    items: [
                      for (final (profile, label) in _profiles)
                        DropdownMenuItem(value: profile, child: Text(label)),
                    ],
                    onChanged: (value) {
                      if (value != null) tool.profile = value;
                    },
                  ),
                ),
              ],
            ),
            if (tool.mode == TerrainToolMode.paint) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Text('Layer', style: editorDetailText),
                  const SizedBox(width: 8),
                  Expanded(
                    child: DropdownButton<int>(
                      value: tool.paintLayer.clamp(
                        0,
                        math.max(0, layerNames.length - 1),
                      ),
                      isExpanded: true,
                      isDense: true,
                      style: editorBodyText,
                      dropdownColor: editorPanelColor,
                      items: [
                        for (var i = 0; i < layerNames.length; i++)
                          DropdownMenuItem(
                            value: i,
                            child: Text(
                              layerNames[i].isEmpty
                                  ? 'Layer $i'
                                  : layerNames[i],
                            ),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) tool.paintLayer = value;
                      },
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Draws the brush's footprint on the ground, a ring following the terrain
/// surface rather than a circle on the glass, so slopes and perspective do
/// not lie about where the stroke will land. The inner ring marks where
/// falloff begins.
class TerrainBrushCursorPainter extends CustomPainter {
  /// Draws the brush centred on terrain-local [center].
  TerrainBrushCursorPainter({
    required this.center,
    required this.radius,
    required this.falloff,
    required this.terrain,
    required this.project,
    required this.color,
  });

  /// Where the pointer meets the ground, terrain-local.
  final vm.Vector3 center;

  /// The brush radius in world units.
  final double radius;

  /// The falloff fraction, for the inner ring.
  final double falloff;

  /// The terrain the ring follows.
  final TerrainComponent terrain;

  /// Maps a terrain-local point into the view, or null when off screen.
  final Offset? Function(vm.Vector3 point) project;

  /// The ring color.
  final Color color;

  static const _segments = 48;

  @override
  void paint(Canvas canvas, Size size) {
    void ring(double r, double opacity, double width) {
      if (r <= 0) return;
      final path = Path();
      var started = false;
      for (var i = 0; i <= _segments; i++) {
        final angle = i / _segments * 2 * math.pi;
        final x = center.x + math.cos(angle) * r;
        final z = center.z + math.sin(angle) * r;
        final y = terrain.heightAt(x, z) ?? center.y;
        final point = project(vm.Vector3(x, y, z));
        // A ring crossing behind the camera draws in pieces rather than
        // joined across the screen by a stray chord.
        if (point == null) {
          started = false;
          continue;
        }
        if (!started) {
          path.moveTo(point.dx, point.dy);
          started = true;
        } else {
          path.lineTo(point.dx, point.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color.withValues(alpha: opacity),
      );
    }

    ring(radius, 0.9, 1.5);
    ring(radius * falloff.clamp(0.0, 1.0), 0.35, 1);
  }

  @override
  bool shouldRepaint(TerrainBrushCursorPainter old) =>
      old.center != center ||
      old.radius != radius ||
      old.falloff != falloff ||
      old.color != color;
}
