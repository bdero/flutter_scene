/// Document-side terrain brush commands, the agent and scripting path.
///
/// The viewport tool edits the live terrain and commits `setTerrainRegions`;
/// these commands instead decode the document's own region payloads, run the
/// same brush engine over them, and emit the payload records directly, so an
/// agent can sculpt and paint through `run_command` with no viewport at all.
/// Registered onto the editor session's registry (they need the engine's
/// brush code, which the headless core cannot depend on).
library;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/realize/component_codec.dart'
    show RealizeContext;
// ignore: implementation_imports
import 'package:scene_3d/src/fscene/realize/terrain_codec.dart'
    show TerrainCodec;
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:scene/scene.dart' as doc show LocalId, PayloadSpec;
import 'package:scene/scene.dart' hide NodeChange, LocalId, PayloadSpec;

/// Applies one brush stroke to a terrain node's ground, document-side.
final terrainBrushStroke = CommandEntry(
  name: 'terrainBrushStroke',
  doc:
      'Sculpt or paint a terrain with one brush stroke at terrain-local '
      '(x, z): mode raise (negative strength digs), smooth, flatten, paint '
      '(layer index), hole, or unhole. Optional falloff (0..1), profile '
      '(smooth, linear, sphere, tip), seconds, targetHeight, and '
      'minSlopeDegrees/maxSlopeDegrees brush masks.',
  category: 'Terrain',
  paramSchema: const [
    ParamSpec(name: 'nodeId', type: ParamType.nodeRef, label: 'Node'),
    ParamSpec(name: 'mode', type: ParamType.string, label: 'Mode'),
    ParamSpec(name: 'x', type: ParamType.number, label: 'X'),
    ParamSpec(name: 'z', type: ParamType.number, label: 'Z'),
    ParamSpec(name: 'radius', type: ParamType.number, label: 'Radius'),
    ParamSpec(
      name: 'strength',
      type: ParamType.number,
      label: 'Strength',
      required: false,
    ),
    ParamSpec(
      name: 'falloff',
      type: ParamType.number,
      label: 'Falloff',
      required: false,
    ),
    ParamSpec(
      name: 'profile',
      type: ParamType.string,
      label: 'Profile',
      required: false,
    ),
    ParamSpec(
      name: 'layer',
      type: ParamType.integer,
      label: 'Layer',
      required: false,
    ),
    ParamSpec(
      name: 'seconds',
      type: ParamType.number,
      label: 'Seconds',
      required: false,
    ),
    ParamSpec(
      name: 'targetHeight',
      type: ParamType.number,
      label: 'Target height',
      required: false,
    ),
    ParamSpec(
      name: 'minSlopeDegrees',
      type: ParamType.number,
      label: 'Min slope',
      required: false,
    ),
    ParamSpec(
      name: 'maxSlopeDegrees',
      type: ParamType.number,
      label: 'Max slope',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final nodeId = requireNodeId(params, 'nodeId');
    final node = ctx.document.nodes[nodeId];
    if (node == null) {
      throw CommandException('No node with id: ${nodeId.toToken()}');
    }
    final spec = node.components.where((c) => c.type == 'terrain').firstOrNull;
    if (spec == null) {
      throw CommandException('Node has no terrain component');
    }

    double number(String key, double fallback) {
      final value = params[key];
      return value is num ? value.toDouble() : fallback;
    }

    double? optionalNumber(String key) {
      final value = params[key];
      return value is num ? value.toDouble() : null;
    }

    final mode = requireString(params, 'mode');
    final x = number('x', 0);
    final z = number('z', 0);
    final profile = switch (optionalString(params, 'profile')) {
      'linear' => TerrainFalloffProfile.linear,
      'sphere' => TerrainFalloffProfile.sphere,
      'tip' => TerrainFalloffProfile.tip,
      _ => TerrainFalloffProfile.smooth,
    };
    final brush = TerrainBrush(
      kind: switch (mode) {
        'smooth' => TerrainBrushKind.smooth,
        'flatten' => TerrainBrushKind.flatten,
        _ => TerrainBrushKind.raise,
      },
      radius: number('radius', 8),
      strength: number('strength', 4),
      falloff: number('falloff', 0.5),
      profile: profile,
      targetHeight: number('targetHeight', 0),
      minSlopeDegrees: optionalNumber('minSlopeDegrees'),
      maxSlopeDegrees: optionalNumber('maxSlopeDegrees'),
    );
    final seconds = number('seconds', 1);

    // Realize the terrain from the document (GPU-free while unattached), run
    // the brush over it, and write the touched regions' bytes back as
    // payload records at their existing ids.
    final terrain =
        TerrainCodec().realize(spec, RealizeContext(ctx.document))
            as TerrainComponent?;
    if (terrain == null) {
      throw CommandException('Terrain component failed to realize');
    }
    final data = terrain.data;
    // Realization marked every region dirty; clear that so the touched set
    // below is exactly what the brush changed.
    data.consumeDirtyRects();
    switch (mode) {
      case 'raise':
      case 'smooth':
      case 'flatten':
        sculptTerrain(data, brush: brush, x: x, z: z, deltaSeconds: seconds);
      case 'paint':
        final layer = optionalInt(params, 'layer');
        if (layer == null) {
          throw CommandException('paint mode needs a layer index');
        }
        paintTerrainLayer(
          data,
          brush: brush,
          layer: layer,
          x: x,
          z: z,
          deltaSeconds: seconds,
        );
      case 'unpaint':
        paintTerrainAutoshader(
          data,
          brush: brush,
          autoshader: true,
          x: x,
          z: z,
        );
      case 'hole':
        paintTerrainHole(data, brush: brush, hole: true, x: x, z: z);
      case 'unhole':
        paintTerrainHole(data, brush: brush, hole: false, x: x, z: z);
      default:
        throw CommandException(
          'Unknown mode "$mode"; expected raise, smooth, flatten, paint, '
          'unpaint, hole, or unhole',
        );
    }

    final touched = data.consumeDirtyRects().keys.toSet();
    if (touched.isEmpty) {
      return Transaction(name: 'Terrain brush', records: const []);
    }

    // The spec's regions list maps coordinates to payload tokens.
    final tokens = <String, (doc.LocalId, doc.LocalId)>{};
    final regionsValue = spec.properties['regions'];
    if (regionsValue is ListValue) {
      for (final entry in regionsValue.values) {
        if (entry is! MapValue) continue;
        final rx = entry.values['x'];
        final rz = entry.values['z'];
        final heights = entry.values['heights'];
        final control = entry.values['control'];
        if (rx is! IntValue ||
            rz is! IntValue ||
            heights is! StringValue ||
            control is! StringValue) {
          continue;
        }
        tokens['${rx.value},${rz.value}'] = (
          doc.LocalId.parse(heights.value),
          doc.LocalId.parse(control.value),
        );
      }
    }

    final records = <ChangeRecord>[];
    for (final coord in touched) {
      final ids = tokens['${coord.x},${coord.z}'];
      final region = data.region(coord);
      if (ids == null || region == null) continue;
      final (heightsId, controlId) = ids;
      final heightsBytes = region.heightsToBytes();
      final controlBytes = region.controlToBytes();
      records
        ..add(
          ChangeRecord(
            targetId: heightsId,
            slot: ChangeSlot.poolPayload,
            oldValue: PayloadChange(ctx.document.payload(heightsId)),
            newValue: PayloadChange(
              doc.PayloadSpec(
                heightsId,
                encoding: PayloadEncoding.floats,
                length: heightsBytes.length,
                bytes: heightsBytes,
              ),
            ),
          ),
        )
        ..add(
          ChangeRecord(
            targetId: controlId,
            slot: ChangeSlot.poolPayload,
            oldValue: PayloadChange(ctx.document.payload(controlId)),
            newValue: PayloadChange(
              doc.PayloadSpec(
                controlId,
                encoding: PayloadEncoding.bytes,
                length: controlBytes.length,
                bytes: controlBytes,
              ),
            ),
          ),
        );
    }
    return Transaction(name: 'Terrain brush', records: records);
  },
);

/// Registers the editor-side terrain commands onto [registry].
void registerTerrainEditorCommands(CommandRegistry registry) {
  registry.register(terrainBrushStroke);
}
