import 'package:scene/scene.dart' show SceneDocument;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/light.dart' show ShadowCastingMode;
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/scene.dart';

import 'dev_command.dart';
import 'dev_error.dart';
import 'dev_identity.dart';
import 'dev_json.dart';
import 'dev_reflect.dart';
import 'dev_service.dart';

/// The argument every method that addresses a scene takes.
const SceneDevArgument sceneArgument = SceneDevArgument(
  'scene',
  SceneDevArgumentType.json,
  summary: 'A scene index or id such as #2. Defaults to the newest scene.',
);

/// The methods that read and edit the scene graph.
List<SceneDevMethod> sceneMethods(SceneDevService service) => [
  SceneDevMethod(
    'scenes',
    summary: 'The live scenes and the mounted views that show them.',
    handler: (args) async => _scenes(service),
  ),
  SceneDevMethod(
    'tree',
    summary:
        'The node tree as indented text and as JSON. Ids it prints address '
        'nodes in every other method.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'root',
        SceneDevArgumentType.string,
        summary: 'Selector of the node to start at. Defaults to the root.',
      ),
      SceneDevArgument(
        'depth',
        SceneDevArgumentType.integer,
        summary:
            'Levels below the start to list. Defaults to 4, or to all of '
            'them with a filter.',
      ),
      SceneDevArgument(
        'filter',
        SceneDevArgumentType.string,
        summary:
            'Keeps nodes whose name or component types contain this, any '
            'case, with their ancestors.',
      ),
      SceneDevArgument(
        'hidden',
        SceneDevArgumentType.boolean,
        summary: 'Whether to list invisible nodes. Defaults to true.',
      ),
      SceneDevArgument(
        'limit',
        SceneDevArgumentType.integer,
        summary: 'Most nodes to list. Defaults to 500.',
      ),
    ],
    handler: (args) async => _tree(service, args),
  ),
  SceneDevMethod(
    'inspect',
    summary:
        'One node in full, its transform, bounds, flags and each '
        "component's properties.",
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'node',
        SceneDevArgumentType.string,
        required: true,
        summary: 'Selector, one of #12, /Name/Child or @0/3/1.',
      ),
    ],
    handler: (args) async {
      final target = service.nodeOf(args);
      return inspectNode(service, target.scene, target.node);
    },
  ),
  SceneDevMethod(
    'set',
    summary:
        'Sets a node property (name, visible, position, rotation, scale, '
        'layers, shadowCastingMode, receivesShadows) or, with component, one '
        'property of a component.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'node',
        SceneDevArgumentType.string,
        required: true,
        summary: 'Selector of the node.',
      ),
      SceneDevArgument(
        'component',
        SceneDevArgumentType.json,
        summary: 'A component type name or its index on the node.',
      ),
      SceneDevArgument(
        'property',
        SceneDevArgumentType.string,
        required: true,
        summary: 'The property to set.',
      ),
      SceneDevArgument(
        'value',
        SceneDevArgumentType.json,
        required: true,
        summary:
            'The new value. Rotation takes [x, y, z, w] or Euler degrees '
            '[x, y, z]. Component values take plain JSON or the tagged '
            'form inspect prints.',
      ),
    ],
    handler: (args) async => _set(service, args),
  ),
];

int _countNodes(Node node) {
  var count = 1;
  for (final child in node.children) {
    count += _countNodes(child);
  }
  return count;
}

Map<String, Object?> _scenes(SceneDevService service) {
  final scenes = service.scenes;
  final views = service.host?.views ?? const [];
  return {
    'scenes': [
      for (var i = 0; i < scenes.length; i++)
        {
          'index': i,
          'id': service.ids.ofScene(scenes[i]),
          'nodes': _countNodes(scenes[i].root),
          'ready': Scene.isReadyToRender,
          'frames': scenes[i].renderStats.frameCount,
          'views': [
            for (var v = 0; v < views.length; v++)
              if (identical(views[v].scene, scenes[i])) v,
          ],
        },
    ],
    'host': service.host != null,
    'views': [
      for (var v = 0; v < views.length; v++)
        {
          'index': v,
          'scene': service.ids.ofScene(views[v].scene),
          'width': views[v].width,
          'height': views[v].height,
          'pixelRatio': views[v].pixelRatio,
          'origin': [views[v].originX, views[v].originY],
          'capturable': views[v].captureBlocker == null,
        },
    ],
  };
}

List<String> _componentTypes(Node node) => [
  for (final component in node.getComponents<Component>())
    componentTypeName(component),
];

final class _TreeWalk {
  _TreeWalk(this.service, this.filter, this.hidden, this.limit);

  final SceneDevService service;
  final String? filter;
  final bool hidden;
  final int limit;
  final StringBuffer text = StringBuffer();
  int listed = 0;
  bool truncated = false;

  bool _matches(Node node, List<String> types) {
    final wanted = filter;
    if (wanted == null) return true;
    if (node.name.toLowerCase().contains(wanted)) return true;
    return types.any((type) => type.toLowerCase().contains(wanted));
  }

  // The node as JSON, or null when the filter drops its whole subtree.
  Map<String, Object?>? build(Node node, int depth) {
    if (!hidden && !node.visible) return null;
    final types = _componentTypes(node);
    final children = <Map<String, Object?>>[];
    if (depth > 0) {
      for (final child in node.children) {
        final json = build(child, depth - 1);
        if (json != null) children.add(json);
      }
    }
    if (children.isEmpty && !_matches(node, types)) return null;
    return {
      'id': service.ids.of(node),
      'name': node.name,
      'visible': node.visible,
      'components': types,
      'childCount': node.children.length,
      if (depth > 0) 'children': children,
    };
  }

  // Writes one line per node, and cuts the JSON where the limit lands.
  void render(Map<String, Object?> node, int indent) {
    listed++;
    final name = node['name']! as String;
    final types = node['components']! as List<String>;
    final count = node['childCount']! as int;
    text
      ..write('  ' * indent)
      ..write('#${node['id']}')
      ..write(name.isEmpty ? ' (unnamed)' : ' $name');
    if (types.isNotEmpty) text.write(' [${types.join(', ')}]');
    if (node['visible'] == false) text.write(' (hidden)');
    if (count > 0) text.write(' ($count ${count == 1 ? 'child' : 'children'})');
    text.writeln();
    final children = node['children'] as List<Map<String, Object?>>?;
    if (children == null) return;
    for (var i = 0; i < children.length; i++) {
      if (listed >= limit) {
        truncated = true;
        children.removeRange(i, children.length);
        return;
      }
      render(children[i], indent + 1);
    }
  }
}

Map<String, Object?> _tree(SceneDevService service, SceneDevArgs args) {
  final scene = service.sceneOf(args);
  final start = args.has('root')
      ? service.nodeOf(args, key: 'root').node
      : scene.root;
  final filter = args.string('filter')?.toLowerCase();
  final depth = args.integer('depth') ?? (filter == null ? 4 : 1 << 20);
  if (depth < 0) {
    throw const SceneDevException(
      SceneDevException.invalidArgument,
      'tree: "depth" must be 0 or more.',
    );
  }
  final walk = _TreeWalk(
    service,
    filter == null || filter.isEmpty ? null : filter,
    args.boolean('hidden') ?? true,
    args.integer('limit') ?? 500,
  );
  final root = walk.build(start, depth);
  if (root != null) walk.render(root, 0);
  return {
    'scene': service.ids.ofScene(scene),
    'root': root,
    'nodes': walk.listed,
    'truncated': walk.truncated,
    'text': walk.text.toString().trimRight(),
  };
}

/// Everything `inspect` reports about [node].
Map<String, Object?> inspectNode(
  SceneDevService service,
  Scene scene,
  Node node,
) {
  final rotation = node.rotation;
  final world = node.globalTransform;
  final bounds = node.combinedWorldBounds;
  final components = node.getComponents<Component>().toList();
  return {
    'id': service.ids.of(node),
    'scene': service.ids.ofScene(scene),
    'name': node.name,
    'path': namePathOf(scene.root, node),
    'indexPath': indexPathOf(scene.root, node),
    'parent': node.parent == null ? null : service.ids.of(node.parent!),
    'childCount': node.children.length,
    'visible': node.visible,
    'visibleInTree': node.internalEffectiveVisible,
    'position': vec3Json(node.position),
    'rotation': {
      'quaternion': quaternionJson(rotation),
      'eulerDegrees': eulerDegreesJson(rotation),
    },
    'scale': vec3Json(node.scale),
    'worldPosition': vec3Json(world.getTranslation()),
    'worldBounds': bounds == null
        ? null
        : {'min': vec3Json(bounds.min), 'max': vec3Json(bounds.max)},
    'layers': node.layers,
    'shadows': {
      'casting': node.shadowCastingMode.name,
      'receives': node.receivesShadows,
      'static': node.shadowStatic,
    },
    'components': [
      for (var i = 0; i < components.length; i++)
        componentJson(components[i], i),
    ],
  };
}

Never _wrongValue(String property, String wanted, Object? value) =>
    throw SceneDevException(
      SceneDevException.invalidArgument,
      'set: "$property" takes $wanted, got $value.',
    );

Quaternion _rotationFromJson(Object? value) {
  var json = value;
  if (json is Map && json.length == 1) {
    final key = json.keys.first;
    final list = numberList(json.values.first);
    if (key == 'eulerDegrees' && list?.length == 3) json = list;
    if (key == 'quaternion' && list?.length == 4) json = list;
  }
  final list = numberList(json);
  if (list != null && list.length == 4) {
    final q = Quaternion(list[0], list[1], list[2], list[3]);
    if (q.length2 == 0) _wrongValue('rotation', 'a nonzero quaternion', value);
    return q..normalize();
  }
  if (list != null && list.length == 3) {
    return quaternionFromEulerDegrees(Vector3(list[0], list[1], list[2]));
  }
  _wrongValue('rotation', '[x, y, z, w] or Euler degrees [x, y, z]', value);
}

Vector3 _vec3FromJson(String property, Object? value, {bool uniform = false}) {
  if (uniform && value is num) return Vector3.all(value.toDouble());
  final list = numberList(value);
  if (list == null || list.length != 3) {
    _wrongValue(property, '[x, y, z]', value);
  }
  return Vector3(list[0], list[1], list[2]);
}

Map<String, Object?> _set(SceneDevService service, SceneDevArgs args) {
  final target = service.nodeOf(args);
  final node = target.node;
  final property = args.string('property')!;
  final value = args.raw('value');
  if (args.has('component')) {
    _setComponent(node, args.raw('component'), property, value);
  } else {
    _setNode(node, property, value);
  }
  return {'node': inspectNode(service, target.scene, node)};
}

void _setNode(Node node, String property, Object? value) {
  bool boolean() =>
      value is bool ? value : _wrongValue(property, 'true or false', value);
  // Each assignment goes through the node's setter, which marks the scene
  // pre-pass and asks for a repaint.
  switch (property) {
    case 'name':
      if (value is! String) _wrongValue(property, 'a string', value);
      node.name = value;
    case 'visible':
      node.visible = boolean();
    case 'position':
      node.position = _vec3FromJson(property, value);
    case 'rotation':
      node.rotation = _rotationFromJson(value);
    case 'scale':
      node.scale = _vec3FromJson(property, value, uniform: true);
    case 'layers':
      if (value is! int) _wrongValue(property, 'a whole number', value);
      node.layers = value;
    case 'shadowCastingMode':
      final mode = ShadowCastingMode.values
          .where((mode) => mode.name == value)
          .firstOrNull;
      if (mode == null) {
        _wrongValue(
          property,
          'one of ${ShadowCastingMode.values.map((m) => m.name).join(', ')}',
          value,
        );
      }
      node.shadowCastingMode = mode;
    case 'receivesShadows':
      node.receivesShadows = boolean();
    default:
      throw SceneDevException(
        SceneDevException.notFound,
        'A node has no property "$property".',
        hint:
            'Node properties are name, visible, position, rotation, scale, '
            'layers, shadowCastingMode and receivesShadows. Pass component '
            'to set a component property.',
      );
  }
}

void _setComponent(
  Node node,
  Object? selector,
  String property,
  Object? value,
) {
  final component = resolveComponent(node, selector);
  final type = componentTypeName(component);
  if (property == 'enabled') {
    if (value is! bool) {
      final unwrapped = value is Map ? value['b'] : null;
      if (unwrapped is! bool) _wrongValue(property, 'true or false', value);
      component.enabled = unwrapped;
    } else {
      component.enabled = value;
    }
    _changed(node);
    return;
  }
  final codec = codecOf(component);
  if (codec == null) {
    throw SceneDevException(
      SceneDevException.unsupported,
      '$type has no registered codec, so its properties cannot be set.',
      hint: 'Register a ComponentCodec for it, or expose a SceneDevCommand.',
    );
  }
  final def = codec.propertySchema
      .where((d) => d.name == property || d.formerNames.contains(property))
      .firstOrNull;
  if (def == null) {
    throw SceneDevException(
      SceneDevException.notFound,
      '$type has no property "$property".',
      hint:
          'It has enabled, '
          '${codec.propertySchema.map((d) => d.name).join(', ')}.',
    );
  }
  final typed = propertyValueFromJson(def, value);
  final written = codec.writeLiveProperty(
    component,
    def.name,
    typed,
    RealizeContext(SceneDocument()),
  );
  if (!written) {
    throw SceneDevException(
      SceneDevException.unsupported,
      '$type.$property cannot be written on a live component.',
      hint: 'Its codec declares no live write for it.',
    );
  }
  _changed(node);
}

// A component write does not go through a node setter, so tell the pre-pass
// and the repaint signal here.
void _changed(Node node) {
  node.markPrePassDirty();
  node.internalRenderScene?.notifySceneMutated();
}
