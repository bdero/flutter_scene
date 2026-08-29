/// Terrain editing commands, the document side of the terrain tools.
///
/// A sculpting or painting stroke edits the live scene while the pointer is
/// down and lands here once on release, as one undoable transaction per
/// stroke. Region samples live in the payload pool, so a stroke over an
/// existing region is two payload-entry records (heights and control bytes,
/// old and new), leaving the component spec untouched.
///
/// TODO(terrain-rect-undo): payload records carry whole regions; a
/// rect-delta change record would shrink stroke undo memory at high region
/// resolutions.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:scene/scene.dart' hide NodeChange;

import 'change.dart';
import 'command.dart';
import 'params.dart';

/// The control value an untouched terrain sample holds, layer 0 with the
/// autoshader bit set. Mirrors `kDefaultControl` in flutter_scene's
/// terrain_control.dart, which this package cannot import.
const int _kDefaultControl = 1 << 26;

NodeSpec _requireNode(CommandContext ctx, LocalId id) {
  final node = ctx.document.nodes[id];
  if (node == null) throw CommandException('No node with id: ${id.toToken()}');
  return node;
}

ComponentSpec _requireTerrain(NodeSpec node) {
  final spec = node.components.where((c) => c.type == 'terrain').firstOrNull;
  if (spec == null) {
    throw CommandException('Node has no terrain component');
  }
  return spec;
}

ChangeRecord _componentsRecord(NodeSpec node, List<ComponentSpec> next) =>
    ChangeRecord(
      targetId: node.id,
      slot: ChangeSlot.components,
      oldValue: ComponentListChange(List.of(node.components)),
      newValue: ComponentListChange(next),
    );

Uint8List _requireRegionBytes(Object? value, int resolution, String what) {
  if (value is! String) {
    throw CommandException('Region $what must be base64 bytes');
  }
  final Uint8List bytes;
  try {
    bytes = base64Decode(value);
  } on FormatException {
    throw CommandException('Region $what is not valid base64');
  }
  if (bytes.lengthInBytes != resolution * resolution * 4) {
    throw CommandException(
      'Region $what holds ${bytes.lengthInBytes} bytes; a $resolution x '
      '$resolution region needs ${resolution * resolution * 4}',
    );
  }
  return bytes;
}

PayloadSpec _payloadSpec(
  LocalId id,
  Uint8List bytes,
  PayloadEncoding encoding,
) => PayloadSpec(id, encoding: encoding, length: bytes.length, bytes: bytes);

/// Creates a node carrying a fresh terrain with one starter region, so new
/// terrain is immediately visible and sculptable.
final createTerrain = CommandEntry(
  name: 'createTerrain',
  doc:
      'Create a terrain node with one flat starter region at the grid '
      'origin.',
  category: 'Terrain',
  paramSchema: const [
    ParamSpec(
      name: 'name',
      type: ParamType.string,
      label: 'Name',
      required: false,
    ),
    ParamSpec(
      name: 'parentId',
      type: ParamType.nodeRef,
      label: 'Parent',
      required: false,
    ),
    ParamSpec(
      name: 'regionSize',
      type: ParamType.number,
      label: 'Region size',
      required: false,
    ),
    ParamSpec(
      name: 'resolution',
      type: ParamType.integer,
      label: 'Resolution',
      required: false,
    ),
  ],
  execute: (ctx, params) {
    final parentId = optionalNodeId(params, 'parentId');
    if (parentId != null) _requireNode(ctx, parentId);
    final regionSizeParam = params['regionSize'];
    final regionSize = regionSizeParam is num
        ? regionSizeParam.toDouble()
        : 128.0;
    final resolution = optionalInt(params, 'resolution') ?? 257;
    if (resolution < 3 || ((resolution - 1) & (resolution - 2)) != 0) {
      throw CommandException(
        'resolution must be a power of two plus one, got $resolution',
      );
    }

    final count = resolution * resolution;
    final heights = Uint8List(count * 4);
    final control = Uint32List(count)..fillRange(0, count, _kDefaultControl);
    final heightsPayload = _payloadSpec(
      ctx.document.newId(),
      heights,
      PayloadEncoding.floats,
    );
    final controlPayload = _payloadSpec(
      ctx.document.newId(),
      control.buffer.asUint8List(),
      PayloadEncoding.bytes,
    );

    final node = NodeSpec(
      id: ctx.document.newId(),
      name: optionalString(params, 'name', orElse: 'Terrain')!,
    );
    node.components.add(
      ComponentSpec(
        'terrain',
        properties: {
          'regionSize': DoubleValue(regionSize),
          'resolution': IntValue(resolution),
          'regions': ListValue([
            MapValue({
              'x': const IntValue(0),
              'z': const IntValue(0),
              'heights': StringValue(heightsPayload.id.toToken()),
              'control': StringValue(controlPayload.id.toToken()),
            }),
          ]),
        },
      ),
    );

    ChangeRecord addPayload(PayloadSpec payload) => ChangeRecord(
      targetId: payload.id,
      slot: ChangeSlot.poolPayload,
      oldValue: const PayloadChange(null),
      newValue: PayloadChange(payload),
    );

    final roots = List.of(ctx.document.roots);
    return Transaction(
      name: 'Create terrain',
      records: [
        addPayload(heightsPayload),
        addPayload(controlPayload),
        ChangeRecord(
          targetId: node.id,
          slot: ChangeSlot.poolNode,
          oldValue: const NodeChange(null),
          newValue: NodeChange(node),
        ),
        if (parentId == null)
          ChangeRecord(
            targetId: ChangeRecord.rootsTarget,
            slot: ChangeSlot.roots,
            oldValue: IdListChange(roots),
            newValue: IdListChange([...roots, node.id]),
          )
        else
          ChangeRecord(
            targetId: parentId,
            slot: ChangeSlot.children,
            oldValue: IdListChange(
              List.of(ctx.document.nodes[parentId]!.children),
            ),
            newValue: IdListChange([
              ...ctx.document.nodes[parentId]!.children,
              node.id,
            ]),
          ),
      ],
    );
  },
);

/// Writes region sample data on a terrain component, the commit a stroke
/// makes on pointer release.
///
/// `regions` maps `"x,z"` coordinate keys to either `{heights, control}`
/// base64 blobs (add or replace the region) or null (remove it). A stroke
/// over existing regions replaces payload bytes in place and never touches
/// the component spec, so its undo footprint is exactly the touched
/// regions' bytes.
final setTerrainRegions = CommandEntry(
  name: 'setTerrainRegions',
  doc:
      'Write terrain region samples: add, replace, or remove regions by '
      '"x,z" key. The write a sculpt or paint stroke commits.',
  category: 'Terrain',
  paramSchema: const [
    ParamSpec(name: 'nodeId', type: ParamType.nodeRef, label: 'Node'),
    ParamSpec(name: 'regions', type: ParamType.propertyMap, label: 'Regions'),
  ],
  execute: (ctx, params) {
    final id = requireNodeId(params, 'nodeId');
    final node = _requireNode(ctx, id);
    final spec = _requireTerrain(node);
    final updates = params['regions'];
    if (updates is! Map || updates.isEmpty) {
      throw CommandException('regions must be a non-empty map keyed by "x,z"');
    }
    final resolutionValue = spec.properties['resolution'];
    final resolution = resolutionValue is IntValue
        ? resolutionValue.value
        : 513;

    // The current regions list, keyed by coordinate.
    final regionEntries = <String, MapValue>{};
    final regionOrder = <String>[];
    final regionsValue = spec.properties['regions'];
    if (regionsValue is ListValue) {
      for (final entry in regionsValue.values) {
        if (entry is! MapValue) continue;
        final x = entry.values['x'];
        final z = entry.values['z'];
        if (x is! IntValue || z is! IntValue) continue;
        final key = '${x.value},${z.value}';
        regionEntries[key] = entry;
        regionOrder.add(key);
      }
    }

    final records = <ChangeRecord>[];
    var listChanged = false;

    ChangeRecord payloadRecord(LocalId payloadId, PayloadSpec? next) =>
        ChangeRecord(
          targetId: payloadId,
          slot: ChangeSlot.poolPayload,
          oldValue: PayloadChange(ctx.document.payload(payloadId)),
          newValue: PayloadChange(next),
        );

    LocalId? tokenId(PropertyValue? token) {
      if (token is! StringValue) return null;
      try {
        return LocalId.parse(token.value);
      } on FormatException {
        return null;
      }
    }

    for (final entry in updates.entries) {
      final key = entry.key as String;
      final parts = key.split(',');
      if (parts.length != 2 ||
          int.tryParse(parts[0]) == null ||
          int.tryParse(parts[1]) == null) {
        throw CommandException('Region key must be "x,z", got "$key"');
      }
      final existing = regionEntries[key];
      final value = entry.value;
      if (value == null) {
        if (existing == null) continue;
        final heightsId = tokenId(existing.values['heights']);
        final controlId = tokenId(existing.values['control']);
        if (heightsId != null) records.add(payloadRecord(heightsId, null));
        if (controlId != null) records.add(payloadRecord(controlId, null));
        regionEntries.remove(key);
        regionOrder.remove(key);
        listChanged = true;
        continue;
      }
      if (value is! Map) {
        throw CommandException(
          'Region "$key" must be {heights, control} or null',
        );
      }
      final heights = _requireRegionBytes(
        value['heights'],
        resolution,
        'heights',
      );
      final control = _requireRegionBytes(
        value['control'],
        resolution,
        'control',
      );
      if (existing != null) {
        final heightsId = tokenId(existing.values['heights']);
        final controlId = tokenId(existing.values['control']);
        if (heightsId == null || controlId == null) {
          throw CommandException('Region "$key" has malformed payload refs');
        }
        records
          ..add(
            payloadRecord(
              heightsId,
              _payloadSpec(heightsId, heights, PayloadEncoding.floats),
            ),
          )
          ..add(
            payloadRecord(
              controlId,
              _payloadSpec(controlId, control, PayloadEncoding.bytes),
            ),
          );
      } else {
        final heightsPayload = _payloadSpec(
          ctx.document.newId(),
          heights,
          PayloadEncoding.floats,
        );
        final controlPayload = _payloadSpec(
          ctx.document.newId(),
          control,
          PayloadEncoding.bytes,
        );
        records
          ..add(payloadRecord(heightsPayload.id, heightsPayload))
          ..add(payloadRecord(controlPayload.id, controlPayload));
        regionEntries[key] = MapValue({
          'x': IntValue(int.parse(parts[0])),
          'z': IntValue(int.parse(parts[1])),
          'heights': StringValue(heightsPayload.id.toToken()),
          'control': StringValue(controlPayload.id.toToken()),
        });
        regionOrder.add(key);
        listChanged = true;
      }
    }

    if (listChanged) {
      final updated = ComponentSpec(
        spec.type,
        properties: {
          ...spec.properties,
          'regions': ListValue([
            for (final key in regionOrder) regionEntries[key]!,
          ]),
        },
      );
      records.add(
        _componentsRecord(node, [
          for (final c in node.components)
            if (c.type != 'terrain') c else updated,
        ]),
      );
    }

    if (records.isEmpty) {
      return Transaction(name: 'Edit terrain', records: const []);
    }
    return Transaction(name: 'Edit terrain', records: records);
  },
);

/// The terrain command set, registered alongside the built-ins.
final List<CommandEntry> terrainCommands = [createTerrain, setTerrainRegions];
