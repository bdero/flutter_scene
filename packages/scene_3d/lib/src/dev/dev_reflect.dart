import 'package:scene/scene.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/components/instanced_mesh_component.dart';
import 'package:scene_3d/src/components/mesh_component.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/component_schema.dart';
import 'package:scene_3d/src/fscene/realize/realize.dart'
    show defaultComponentRegistry;
import 'package:scene_3d/src/node.dart';

import 'dev_error.dart';
import 'dev_json.dart';

/// The name a client sees for [component]'s type.
@internal
String componentTypeName(Component component) =>
    component.runtimeType.toString();

/// The registered codec that reads and writes [component], or null.
@internal
ComponentCodec? codecOf(Component component) {
  // Their codecs write geometry and materials into a document, which is far
  // too much work for a look at a node.
  if (component is MeshComponent || component is InstancedMeshComponent) {
    return null;
  }
  final registry = defaultComponentRegistry();
  ComponentCodec? claimed;
  for (final type in registry.types) {
    final codec = registry.codecFor(type);
    if (codec == null) continue;
    if (codec.componentType == component.runtimeType) return codec;
    if (claimed == null &&
        codec.componentType == Component &&
        codec.claims(component)) {
      claimed = codec;
    }
  }
  return claimed;
}

/// Every declared property of [component] with its current value, defaults
/// filled in. Null when the codec cannot serialize it.
@internal
Map<String, PropertyValue>? componentProperties(
  Component component,
  ComponentCodec codec,
) {
  final ComponentSpec? spec;
  try {
    spec = codec.serialize(component, SerializeContext(SceneDocument()));
  } catch (_) {
    return null;
  }
  if (spec == null) return null;
  final properties = <String, PropertyValue>{};
  for (final def in codec.propertySchema) {
    final value = spec.properties[def.name] ?? def.defaultValue;
    if (value != null) properties[def.name] = value;
  }
  for (final entry in spec.properties.entries) {
    properties.putIfAbsent(entry.key, () => entry.value);
  }
  properties.remove('enabled');
  return properties;
}

String _idToken(LocalId id) => id.toToken();

/// One component of a node as JSON.
@internal
Map<String, Object?> componentJson(Component component, int index) {
  final type = componentTypeName(component);
  final codec = codecOf(component);
  final properties = codec == null
      ? null
      : componentProperties(component, codec);
  if (codec == null || properties == null) {
    return {
      'index': index,
      'type': type,
      'enabled': component.enabled,
      'reflectable': false,
      if (component is MeshComponent)
        'primitives': [
          for (final primitive in component.mesh.primitives)
            {
              'geometry': primitive.geometry.runtimeType.toString(),
              'material': primitive.material.runtimeType.toString(),
            },
        ],
    };
  }
  return {
    'index': index,
    'type': type,
    'schema': codec.type,
    'enabled': component.enabled,
    'properties': {
      for (final entry in properties.entries)
        entry.key: encodePropertyValue(entry.value, _idToken),
    },
  };
}

/// The component of [node] that [selector] names, an index into the node's
/// components or a type name (the class or the schema type, any case).
@internal
Component resolveComponent(Node node, Object? selector) {
  final components = node.getComponents<Component>().toList();
  final index = selector is int
      ? selector
      : selector is double && selector == selector.roundToDouble()
      ? selector.toInt()
      : selector is String
      ? int.tryParse(selector)
      : null;
  if (index != null) {
    if (index >= 0 && index < components.length) return components[index];
    throw SceneDevException(
      SceneDevException.notFound,
      'No component $index. The node has ${components.length}.',
    );
  }
  if (selector is! String) {
    throw SceneDevException(
      SceneDevException.invalidArgument,
      '"component" must be a type name or an index.',
    );
  }
  final wanted = selector.toLowerCase();
  final matches = <int>[];
  for (var i = 0; i < components.length; i++) {
    final component = components[i];
    if (componentTypeName(component).toLowerCase() == wanted ||
        codecOf(component)?.type.toLowerCase() == wanted) {
      matches.add(i);
    }
  }
  if (matches.length == 1) return components[matches.single];
  if (matches.isEmpty) {
    throw SceneDevException(
      SceneDevException.notFound,
      'No component "$selector" on the node.',
      hint: components.isEmpty
          ? 'The node has no components.'
          : 'It has ${components.map(componentTypeName).join(', ')}.',
    );
  }
  throw SceneDevException(
    SceneDevException.ambiguous,
    '${matches.length} components match "$selector".',
    hint: 'Pass an index, one of ${matches.join(', ')}.',
    details: {'candidates': matches},
  );
}

const Set<String> _tags = {
  'b',
  'i',
  'd',
  's',
  'v2',
  'v3',
  'v4',
  'q',
  'm4',
  'c',
  'rref',
  'nref',
  'list',
  'map',
};

/// The typed value [json] holds for the property [def]. Takes plain JSON
/// (`2.5`, `[1, 0, 0]`) or the tagged form inspect prints (`{"d": 2.5}`).
@internal
PropertyValue propertyValueFromJson(ComponentPropertyDef def, Object? json) {
  if (json is Map && json.length == 1 && _tags.contains(json.keys.first)) {
    try {
      return decodePropertyValue(json);
    } catch (error) {
      throw SceneDevException(
        SceneDevException.invalidArgument,
        'Value for "${def.name}" does not decode. $error',
      );
    }
  }
  Never wrong(String wanted) => throw SceneDevException(
    SceneDevException.invalidArgument,
    '"${def.name}" is ${def.kind.name} and takes $wanted, got $json.',
  );
  List<double> list(int length, [int? alternate]) {
    final values = numberList(json);
    if (values == null ||
        (values.length != length && values.length != alternate)) {
      wrong('a list of $length numbers');
    }
    return values;
  }

  switch (def.kind) {
    case ComponentPropertyKind.boolean:
      return json is bool ? BoolValue(json) : wrong('true or false');
    case ComponentPropertyKind.integer:
      if (json is int) return IntValue(json);
      if (json is double && json == json.roundToDouble()) {
        return IntValue(json.toInt());
      }
      wrong('a whole number');
    case ComponentPropertyKind.number:
      return json is num ? DoubleValue(json.toDouble()) : wrong('a number');
    case ComponentPropertyKind.string:
    case ComponentPropertyKind.assetRef:
      if (json is! String) wrong('a string');
      final options = def.options;
      if (options != null && !options.contains(json)) {
        wrong('one of ${options.join(', ')}');
      }
      return StringValue(json);
    case ComponentPropertyKind.vec2:
      final v = list(2);
      return Vec2Value(Vector2(v[0], v[1]));
    case ComponentPropertyKind.vec3:
      final v = list(3);
      return Vec3Value(Vector3(v[0], v[1], v[2]));
    case ComponentPropertyKind.vec4:
      final v = list(4);
      return Vec4Value(Vector4(v[0], v[1], v[2], v[3]));
    case ComponentPropertyKind.quaternion:
      final v = list(4);
      return QuaternionValue(Quaternion(v[0], v[1], v[2], v[3]));
    case ComponentPropertyKind.matrix4:
      return Matrix4Value(Matrix4.fromList(list(16)));
    case ComponentPropertyKind.color:
      final v = list(4, 3);
      return ColorValue(v[0], v[1], v[2], v.length == 4 ? v[3] : 1.0);
    default:
      wrong('the tagged form inspect prints');
  }
}
