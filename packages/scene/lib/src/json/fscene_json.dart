import 'dart:convert';
import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import 'package:scene/src/id.dart';
import 'package:scene/src/json/canonical.dart';
import 'package:scene/src/json/jsonc.dart';
import 'package:scene/src/json/property_json.dart';
import 'package:scene/src/property_value.dart';
import 'package:scene/src/scene_document.dart';
import 'package:scene/src/specs.dart';

/// The format feature flags this build understands. A document that lists a
/// feature outside this set in its `featuresRequired` is refused.
/// {@category Serialization}
const Set<String> supportedFeatures = {
  'skinning',
  'prefabInstances',
  'streaming',
  'renderTextures',
};

/// Upgrades a raw decoded document one version forward (version `N` to
/// `N + 1`). Indexed by source version in the migration list.
/// {@category Serialization}
typedef FsceneMigration =
    Map<String, dynamic> Function(Map<String, dynamic> json);

// Indexed by source version. Version 0 has no supported migration.
final List<FsceneMigration> _builtInMigrations = [
  (json) => throw const FsceneVersionException(
    'Document version 0 cannot be migrated',
  ),
  _migrateV1ToV2,
  // 2 -> 3 changed writer conventions only (delta-serialized component
  // properties, nested audio attenuation); version 2 documents read as-is.
  (json) => json,
  // 3 -> 4 added the additive geometry morphTargets spec; version 3
  // documents read as-is. The version exists so a version-3 reader refuses
  // a morph-bearing document instead of silently dropping the deltas.
  (json) => json,
  // 4 -> 5 standardized model-space front-face winding to Counter-Clockwise
  // (CCW). Version 4 documents flag geometry with legacyWinding so its
  // triangles are reversed during realization.
  _migrateV4ToV5,
  // 5 -> 6 migrated the engine coordinate system from left-handed (+Z forward)
  // to right-handed (-Z forward). Version 5 documents reflect node transforms,
  // bounds, and directional vectors across Z in the JSON manifest, flag
  // binary geometry, skin, and animation payloads with legacyLeftHanded so
  // their buffers are reflected during realization, and mirror every
  // environment resource (environmentMirrorZ) so image and procedural skies
  // keep their place relative to the reflected content.
  _migrateV5ToV6,
  // 6 -> 7 moved the document-level animations pool into animationClip
  // resources and synthesized a root animationPlayer component so playback
  // attachment is explicit.
  _migrateV6ToV7,
];

num _negateNum(num value) => value == 0 ? 0 : -value;

List<dynamic> _reflectVec3ZList(List<dynamic> raw) {
  if (raw.length < 3 || raw[2] is! num) return raw;
  final copy = List<dynamic>.of(raw);
  copy[2] = _negateNum(raw[2] as num);
  return copy;
}

List<dynamic> _reflectQuatXYList(List<dynamic> raw) {
  if (raw.length < 4 || raw[0] is! num || raw[1] is! num) return raw;
  final copy = List<dynamic>.of(raw);
  copy[0] = _negateNum(raw[0] as num);
  copy[1] = _negateNum(raw[1] as num);
  return copy;
}

List<dynamic> _reflectMatrix4ZList(List<dynamic> raw) {
  if (raw.length != 16) return raw;
  final copy = List<dynamic>.of(raw);
  for (final index in const [2, 6, 8, 9, 11, 14]) {
    final entry = copy[index];
    if (entry is num) copy[index] = _negateNum(entry);
  }
  return copy;
}

void _reflectTaggedVec3Z(Map<dynamic, dynamic> props, String key) {
  final entry = props[key];
  if (entry is Map && entry['v3'] is List) {
    props[key] = {'v3': _reflectVec3ZList(entry['v3'] as List)};
  }
}

void _reflectTaggedQuatXY(Map<dynamic, dynamic> props, String key) {
  final entry = props[key];
  if (entry is Map && entry['q'] is List) {
    props[key] = {'q': _reflectQuatXYList(entry['q'] as List)};
  }
}

void _reflectTaggedMatrix4Z(Map<dynamic, dynamic> props, String key) {
  final entry = props[key];
  if (entry is Map && entry['m4'] is List) {
    props[key] = {'m4': _reflectMatrix4ZList(entry['m4'] as List)};
  }
}

// A revolute axis reflects as an axial vector, (-x, -y, z). The mirror
// conjugates a rotation by angle t about axis a into one by t about
// (-x, -y, z), so limits and motor velocity keep their values.
List<dynamic> _reflectAxialZList(List<dynamic> raw) {
  if (raw.length < 3 || raw[0] is! num || raw[1] is! num) return raw;
  final copy = List<dynamic>.of(raw);
  copy[0] = _negateNum(raw[0] as num);
  copy[1] = _negateNum(raw[1] as num);
  return copy;
}

// The generic joint degrees of freedom whose sign flips when its basis is
// conjugated across Z. The basis keeps x and y but negates z, so motion along
// z reverses, and so does rotation about x and y.
const Set<String> _genericJointFlippedAxesV5 = {
  'linearZ',
  'angularX',
  'angularY',
};

Object? _deepCopyJson(Object? value) => switch (value) {
  Map() => {for (final e in value.entries) e.key: _deepCopyJson(e.value)},
  List() => [for (final e in value) _deepCopyJson(e)],
  _ => value,
};

// Rewrites a generic joint override that targets one field inside a flipped
// degree of freedom (`axes.<axis>.lowerLimit` and deeper). A lone limit moves
// to the opposite bound, negated; a motor target negates. Returns whether the
// override was one of these.
bool _migrateGenericJointOverrideV5ToV6(
  Map<dynamic, dynamic> ov,
  List<String> parts,
) {
  // parts: ['components', 'genericJoint', 'axes', axis, field, ...]
  if (parts.length < 5 || parts[1] != 'genericJoint' || parts[2] != 'axes') {
    return false;
  }
  if (!_genericJointFlippedAxesV5.contains(parts[3])) return false;
  final value = ov['value'];
  if (value is! Map) return false;
  final field = parts[4];
  if (parts.length == 5 && (field == 'lowerLimit' || field == 'upperLimit')) {
    if (_taggedNum(value) == null) return false;
    final other = field == 'lowerLimit' ? 'upperLimit' : 'lowerLimit';
    ov['path'] = [...parts.sublist(0, 4), other].join('.');
    ov['value'] = _negateTaggedNum(value);
    return true;
  }
  if (field == 'motor') {
    final copy = _deepCopyJson(value) as Map;
    if (parts.length == 5 && copy['map'] is Map) {
      final motor = copy['map'] as Map;
      for (final key in const ['targetPosition', 'targetVelocity']) {
        final entry = motor[key];
        if (_taggedNum(entry) != null) {
          motor[key] = _negateTaggedNum(entry as Map);
        }
      }
      ov['value'] = copy;
      return true;
    }
    if (parts.length == 6 &&
        (parts[5] == 'targetPosition' || parts[5] == 'targetVelocity') &&
        _taggedNum(value) != null) {
      ov['value'] = _negateTaggedNum(value);
      return true;
    }
  }
  return false;
}

// The codec reads joint numbers tagged as doubles (`d`) or ints (`i`).
num? _taggedNum(Object? entry) => switch (entry) {
  {'d': final num value} => value,
  {'i': final num value} => value,
  _ => null,
};

// The negation of a tagged number, keeping its tag.
Map<String, Object> _negateTaggedNum(Map<dynamic, dynamic> entry) =>
    entry['i'] is num
    ? {'i': _negateNum(entry['i'] as num)}
    : {'d': _negateNum(entry['d'] as num)};

// Negates one degree of freedom's config: the limits swap and negate, and the
// motor's target position and velocity negate.
void _negateJointAxisConfig(Object? configTagged) {
  if (configTagged is! Map) return;
  final config = configTagged['map'];
  if (config is! Map) return;
  if (config.containsKey('lowerLimit') || config.containsKey('upperLimit')) {
    final lower = config['lowerLimit'];
    final upper = config['upperLimit'];
    // An absent bound decodes as 0.
    config['lowerLimit'] = _taggedNum(upper) != null
        ? _negateTaggedNum(upper as Map)
        : {'d': 0.0};
    config['upperLimit'] = _taggedNum(lower) != null
        ? _negateTaggedNum(lower as Map)
        : {'d': 0.0};
  }
  final motor = config['motor'];
  if (motor is Map && motor['map'] is Map) {
    final motorMap = motor['map'] as Map;
    for (final key in const ['targetPosition', 'targetVelocity']) {
      final entry = motorMap[key];
      if (_taggedNum(entry) != null) {
        motorMap[key] = _negateTaggedNum(entry as Map);
      }
    }
  }
}

void _migrateGenericJointAxesV5ToV6(Object? axesTagged) {
  if (axesTagged is! Map || axesTagged['map'] is! Map) return;
  final axes = axesTagged['map'] as Map;
  for (final name in _genericJointFlippedAxesV5) {
    _negateJointAxisConfig(axes[name]);
  }
}

void _migratePhysicsShapeV5ToV6(Object? shapeTagged) {
  if (shapeTagged is! Map) return;
  final shapeMap = shapeTagged['map'];
  if (shapeMap is! Map) return;
  final kindEntry = shapeMap['kind'];
  if (kindEntry is Map) {
    final kind = kindEntry['s'];
    if (kind == 'convexHull' || kind == 'triMesh' || kind == 'heightField') {
      shapeMap['legacyLeftHanded'] = {'b': true};
      // Format 6 names a heightfield's footprint and height multiplier,
      // which format 5 packed into one `scale` with the same values.
      final scale = kind == 'heightField' ? shapeMap.remove('scale') : null;
      if (scale is Map &&
          scale['v3'] is List &&
          (scale['v3'] as List).length == 3) {
        final v = scale['v3'] as List;
        shapeMap['size'] = {
          'v2': [v[0], v[2]],
        };
        shapeMap['heightScale'] = {'d': v[1]};
      }
    } else if (kind == 'compound') {
      final childrenEntry = shapeMap['children'];
      if (childrenEntry is Map && childrenEntry['list'] is List) {
        for (final child in childrenEntry['list'] as List) {
          if (child is Map && child['map'] is Map) {
            final childMap = child['map'] as Map;
            _reflectTaggedMatrix4Z(childMap, 'localPose');
            _migratePhysicsShapeV5ToV6(childMap['shape']);
          }
        }
      }
    }
  }
}

const Set<String> _jointTypesV5 = {
  'fixedJoint',
  'sphericalJoint',
  'revoluteJoint',
  'prismaticJoint',
  'genericJoint',
};

const Set<String> _emitterTypesV5 = {'particleEmitter', 'meshParticleEmitter'};

/// The reflected form of a prefab override's tagged [value] at
/// `components.<type>.<path...>`, or null when the property carries no Z
/// component. Mirrors the property table in [_migrateComponentV5ToV6].
// TODO(legacy-left-handed): an override inside a collider `shape` (deeper
// than the whole shape, such as one compound child's pose) is left as
// authored; migrate it by path like the joint limit overrides.
Map<String, dynamic>? _reflectOverrideValueV5ToV6(
  String type,
  List<String> path,
  Map<dynamic, dynamic> value,
) {
  if (path.isEmpty) return null;
  final prop = path.first;
  bool vec3() => path.length == 1 && value['v3'] is List;
  bool quat() => path.length == 1 && value['q'] is List;
  bool mat4() => path.length == 1 && value['m4'] is List;
  Map<String, dynamic> v3() => {'v3': _reflectVec3ZList(value['v3'] as List)};
  Map<String, dynamic> q() => {'q': _reflectQuatXYList(value['q'] as List)};
  Map<String, dynamic> m4() => {
    'm4': _reflectMatrix4ZList(value['m4'] as List),
  };
  if (type == 'directionalLight' && prop == 'localDirection' && vec3()) {
    return v3();
  }
  if (type == 'spotLight' && prop == 'direction' && vec3()) return v3();
  if (type == 'collider' && prop == 'localPose' && mat4()) return m4();
  if (type == 'collider' &&
      prop == 'shape' &&
      path.length == 1 &&
      value['map'] is Map) {
    final copy = _deepCopyJson(value) as Map;
    _migratePhysicsShapeV5ToV6(copy);
    return copy.cast<String, dynamic>();
  }
  if (type == 'physicsWorld' && prop == 'gravity' && vec3()) return v3();
  if (type == 'characterController' && prop == 'up' && vec3()) return v3();
  if (_jointTypesV5.contains(type)) {
    const anchors = {
      'localAnchorA',
      'localAnchorB',
      'localAxisA',
      'localAxisB',
    };
    if ((prop == 'localAxisA' || prop == 'localAxisB') &&
        type == 'revoluteJoint' &&
        vec3()) {
      return {'v3': _reflectAxialZList(value['v3'] as List)};
    }
    if (anchors.contains(prop) && vec3()) return v3();
    if ((prop == 'localBasisA' || prop == 'localBasisB') && quat()) return q();
    if (type == 'genericJoint' && prop == 'axes') {
      // Limit overrides deeper than one axis are rewritten in place by
      // _migrateGenericJointOverrideV5ToV6.
      final copy = _deepCopyJson(value) as Map;
      if (path.length == 1) {
        _migrateGenericJointAxesV5ToV6(copy);
        return copy.cast<String, dynamic>();
      }
      if (path.length == 2 && _genericJointFlippedAxesV5.contains(path[1])) {
        _negateJointAxisConfig(copy);
        return copy.cast<String, dynamic>();
      }
    }
  }
  if (type == 'splat' && prop == 'crop') {
    if (path.length == 1 && value['map'] is Map) {
      final copy = _deepCopyJson(value) as Map;
      _reflectTaggedMatrix4Z(copy['map'] as Map, 'box');
      return copy.cast<String, dynamic>();
    }
    if (path.length == 2 && path[1] == 'box' && value['m4'] is List) {
      return m4();
    }
  }
  if (_emitterTypesV5.contains(type)) {
    if (prop == 'gravity' && vec3()) return v3();
    if (prop == 'shape' &&
        path.length == 2 &&
        path[1] == 'direction' &&
        value['v3'] is List) {
      return v3();
    }
    if (prop == 'modules' &&
        path.length == 3 &&
        (path[2] == 'acceleration' || path[2] == 'scroll') &&
        value['v3'] is List) {
      return v3();
    }
    // Whole containers: the shape, the module list, or one module.
    final isContainer =
        (prop == 'shape' && path.length == 1 && value['map'] is Map) ||
        (prop == 'modules' && path.length == 1 && value['list'] is List) ||
        (prop == 'modules' && path.length == 2 && value['map'] is Map);
    if (isContainer) {
      final copy = (_deepCopyJson(value) as Map).cast<String, dynamic>();
      if (prop == 'shape') {
        _migrateEmitterShapeV5ToV6(copy);
      } else if (path.length == 1) {
        _migrateEmitterModulesV5ToV6(copy);
      } else {
        _migrateEmitterModuleV5ToV6(copy);
      }
      return copy;
    }
  }
  return null;
}

void _migrateEmitterShapeV5ToV6(Object? shapeTagged) {
  if (shapeTagged is Map && shapeTagged['map'] is Map) {
    _reflectTaggedVec3Z(shapeTagged['map'] as Map, 'direction');
  }
}

void _migrateEmitterModuleV5ToV6(Object? moduleTagged) {
  if (moduleTagged is Map && moduleTagged['map'] is Map) {
    final module = moduleTagged['map'] as Map;
    _reflectTaggedVec3Z(module, 'acceleration');
    _reflectTaggedVec3Z(module, 'scroll');
  }
}

void _migrateEmitterModulesV5ToV6(Object? modulesTagged) {
  if (modulesTagged is Map && modulesTagged['list'] is List) {
    for (final module in modulesTagged['list'] as List) {
      _migrateEmitterModuleV5ToV6(module);
    }
  }
}

void _migrateComponentV5ToV6(Object? comp) {
  if (comp is! Map) return;
  final type = comp['type'];
  var props = comp['properties'];
  // A default revolute joint is written without properties, but its default
  // axis still needs the reflection below.
  if (props == null && type == 'revoluteJoint') {
    props = comp['properties'] = <String, dynamic>{};
  }
  if (props is! Map) return;
  switch (type) {
    case 'directionalLight':
      _reflectTaggedVec3Z(props, 'localDirection');
    case 'spotLight':
      _reflectTaggedVec3Z(props, 'direction');
    case 'collider':
      _reflectTaggedMatrix4Z(props, 'localPose');
      _migratePhysicsShapeV5ToV6(props['shape']);
    case 'physicsWorld':
      _reflectTaggedVec3Z(props, 'gravity');
    case 'characterController':
      _reflectTaggedVec3Z(props, 'up');
    case 'fixedJoint':
    case 'sphericalJoint':
    case 'revoluteJoint':
    case 'prismaticJoint':
    case 'genericJoint':
      _reflectTaggedVec3Z(props, 'localAnchorA');
      _reflectTaggedVec3Z(props, 'localAnchorB');
      if (type == 'revoluteJoint') {
        // An absent axis is the codec default (1, 0, 0), written out so it
        // can take the reflection.
        for (final key in const ['localAxisA', 'localAxisB']) {
          final entry = props[key];
          final raw = entry is Map && entry['v3'] is List
              ? entry['v3'] as List
              : const [1.0, 0.0, 0.0];
          props[key] = {'v3': _reflectAxialZList(raw)};
        }
      } else {
        _reflectTaggedVec3Z(props, 'localAxisA');
        _reflectTaggedVec3Z(props, 'localAxisB');
      }
      _reflectTaggedQuatXY(props, 'localBasisA');
      _reflectTaggedQuatXY(props, 'localBasisB');
      if (type == 'genericJoint') {
        _migrateGenericJointAxesV5ToV6(props['axes']);
      }
    case 'splat':
      // The splat data is stored left-handed and reflects at load, so its
      // crop box, which lives in the set's local space, reflects with it.
      props['legacyLeftHanded'] = {'b': true};
      final crop = props['crop'];
      if (crop is Map && crop['map'] is Map) {
        _reflectTaggedMatrix4Z(crop['map'] as Map, 'box');
      }
    case 'particleEmitter':
    case 'meshParticleEmitter':
      _reflectTaggedVec3Z(props, 'gravity');
      _migrateEmitterShapeV5ToV6(props['shape']);
      _migrateEmitterModulesV5ToV6(props['modules']);
  }
}

Map<String, dynamic> _migrateV5ToV6(Map<String, dynamic> json) {
  final resources = json['resources'];
  if (resources is Map) {
    for (final res in resources.values) {
      if (res is! Map) continue;
      final kind = res['kind'];
      if (kind == 'geometry') {
        // Procedural geometry is flagged too, so it rebuilds as the format 5
        // builders shaped it.
        if (res['vertices'] != null || res['procedural'] != null) {
          res['legacyLeftHanded'] = true;
        }
        final bounds = res['bounds'];
        if (bounds is Map) {
          final min = bounds['min'];
          final max = bounds['max'];
          if (min is List &&
              min.length >= 3 &&
              max is List &&
              max.length >= 3 &&
              min[2] is num &&
              max[2] is num) {
            final newMin = List<dynamic>.of(min);
            final newMax = List<dynamic>.of(max);
            newMin[2] = _negateNum(max[2] as num);
            newMax[2] = _negateNum(min[2] as num);
            bounds['min'] = newMin;
            bounds['max'] = newMax;
          }
        }
      } else if (kind == 'environment') {
        // The shaders apply the environment transform to every environment
        // and skybox sample, so one mirror covers equirect images, the studio
        // default, and procedural skies (whose sun directions therefore stay
        // as authored).
        res['environmentMirrorZ'] = true;
      }
    }
  }

  final nodes = json['nodes'];
  if (nodes is Map) {
    for (final node in nodes.values) {
      if (node is! Map) continue;
      final transform = node['transform'];
      if (transform is Map) {
        final trs = transform['trs'];
        if (trs is Map) {
          if (trs['t'] is List) {
            trs['t'] = _reflectVec3ZList(trs['t'] as List);
          }
          if (trs['r'] is List) {
            trs['r'] = _reflectQuatXYList(trs['r'] as List);
          }
        } else if (transform['matrix'] is List) {
          transform['matrix'] = _reflectMatrix4ZList(
            transform['matrix'] as List,
          );
        }
      }
      final components = node['components'];
      if (components is List) {
        for (final comp in components) {
          _migrateComponentV5ToV6(comp);
        }
      }
      final instance = node['instance'];
      if (instance is Map) {
        final overrides = instance['overrides'];
        if (overrides is List) {
          for (final ov in overrides) {
            if (ov is! Map) continue;
            final path = ov['path'];
            final value = ov['value'];
            if (value is! Map) continue;
            if (path == 'transform.trs.t' && value['v3'] is List) {
              ov['value'] = {'v3': _reflectVec3ZList(value['v3'] as List)};
            } else if (path == 'transform.trs.r' && value['q'] is List) {
              ov['value'] = {'q': _reflectQuatXYList(value['q'] as List)};
            } else if (path == 'transform.matrix' && value['m4'] is List) {
              ov['value'] = {'m4': _reflectMatrix4ZList(value['m4'] as List)};
            } else if (path is String && path.startsWith('components.')) {
              final parts = path.split('.');
              if (_migrateGenericJointOverrideV5ToV6(ov, parts)) continue;
              if (parts.length >= 3) {
                final reflected = _reflectOverrideValueV5ToV6(
                  parts[1],
                  parts.sublist(2),
                  value,
                );
                if (reflected != null) ov['value'] = reflected;
              }
            }
          }
        }
        final addedComponents = instance['addedComponents'];
        if (addedComponents is List) {
          for (final comp in addedComponents) {
            _migrateComponentV5ToV6(comp);
          }
        }
        final memberComponents = instance['memberComponents'];
        if (memberComponents is List) {
          for (final mc in memberComponents) {
            if (mc is Map) _migrateComponentV5ToV6(mc['component']);
          }
        }
      }
    }
  }

  final skins = json['skins'];
  if (skins is Map) {
    for (final skin in skins.values) {
      if (skin is Map) {
        skin['legacyLeftHanded'] = true;
      }
    }
  }

  final animations = json['animations'];
  if (animations is Map) {
    for (final anim in animations.values) {
      if (anim is Map) {
        anim['legacyLeftHanded'] = true;
      }
    }
  }

  final editor = json['editor'];
  if (editor is Map) {
    final camera = editor['camera'];
    if (camera is Map) {
      if (camera['target'] is List) {
        camera['target'] = _reflectVec3ZList(camera['target'] as List);
      }
      // The orbit eye sits at target + (sin a, ., cos a) * r, so the
      // reflected eye is azimuth pi - a (wrapped to [-pi, pi)). An absent
      // azimuth decodes as 0, so it migrates too.
      final authored = camera['azimuth'];
      var azimuth = math.pi - (authored is num ? authored.toDouble() : 0.0);
      azimuth -= 2 * math.pi * ((azimuth + math.pi) / (2 * math.pi)).floor();
      camera['azimuth'] = azimuth;
    }
  }

  return json;
}

Map<String, dynamic> _migrateV6ToV7(Map<String, dynamic> json) {
  final animations = json['animations'];
  json.remove('animations');
  if (animations is! Map || animations.isEmpty) return json;

  final resources = json['resources'] is Map
      ? Map<String, dynamic>.from(json['resources'] as Map)
      : <String, dynamic>{};
  final nodes = json['nodes'] is Map ? json['nodes'] as Map : const {};

  String nameOf(Object? nodeKey) {
    final node = nodes[nodeKey];
    if (node is Map) return node['name'] as String? ?? '';
    return '';
  }

  final clipKeys = <String>[];
  for (final entry in animations.entries) {
    final key = entry.key as String;
    final animation = entry.value;
    if (animation is! Map) continue;
    final tracks = <Map<String, dynamic>>[];
    for (final channel in (animation['channels'] as List? ?? const [])) {
      if (channel is! Map) continue;
      final property = switch (channel['property']) {
        'translation' => AnimationTrackProperties.translation,
        'rotation' => AnimationTrackProperties.rotation,
        'scale' => AnimationTrackProperties.scale,
        _ => AnimationTrackProperties.weights,
      };
      tracks.add({
        if (channel['target'] != null) 'target': channel['target'],
        'path': channel['targetName'] as String? ?? nameOf(channel['target']),
        'property': property,
        'data': {
          'kind': 'sampled',
          ..._sampledCurveV6(channel),
          // Format 5 transform payloads were left-handed; the v6 migration
          // flagged the whole animation, and the flag now rides each track.
          if (animation['legacyLeftHanded'] == true) 'legacyLeftHanded': true,
        },
      });
    }
    // Pointer channels (visibility, lights, material factors) became path
    // tracks.
    for (final channel in (animation['pathChannels'] as List? ?? const [])) {
      if (channel is! Map) continue;
      tracks.add({
        if (channel['target'] != null) 'target': channel['target'],
        'path': channel['targetName'] as String? ?? nameOf(channel['target']),
        'property': AnimationTrackProperties.path(channel['path'] as String),
        'data': {'kind': 'sampled', ..._sampledCurveV6(channel)},
      });
    }
    resources[key] = {
      'kind': 'animationClip',
      if ((animation['name'] as String? ?? '').isNotEmpty)
        'name': animation['name'],
      'tracks': tracks,
    };
    clipKeys.add(key);
  }
  json['resources'] = resources;

  // Attachment became explicit; keep migrated clips playable by giving the
  // first root a player listing them (autoplay stays off).
  final roots = json['roots'] as List? ?? const [];
  if (clipKeys.isNotEmpty && roots.isNotEmpty) {
    final rootNode = nodes[roots.first];
    if (rootNode is Map) {
      final components = rootNode['components'] is List
          ? List<Object?>.from(rootNode['components'] as List)
          : <Object?>[];
      components.add({
        'type': 'animationPlayer',
        'properties': {
          'clips': {
            'list': [
              for (final key in clipKeys) {'rref': key},
            ],
          },
        },
      });
      rootNode['components'] = components;
    }
  }
  return json;
}

// The sampled curve fields of a format 6 channel: its payloads and how it
// interpolates. Pointer channels written before interpolation marked a held
// channel `step`.
Map<String, dynamic> _sampledCurveV6(Map<dynamic, dynamic> channel) {
  final interpolation =
      channel['interpolation'] ?? (channel['step'] == true ? 'step' : null);
  return {
    'timeline': channel['timeline'],
    'keyframes': channel['keyframes'],
    if (interpolation != null) 'interpolation': interpolation,
    if (channel['inTangents'] != null) 'inTangents': channel['inTangents'],
    if (channel['outTangents'] != null) 'outTangents': channel['outTangents'],
  };
}

Map<String, dynamic> _migrateV4ToV5(Map<String, dynamic> json) {
  final resources = json['resources'];
  if (resources is Map) {
    for (final res in resources.values) {
      // Non-indexed geometry is flagged too, so the format 6 reflection's own
      // winding reversal cancels against it.
      if (res is Map && res['kind'] == 'geometry' && res['vertices'] != null) {
        res['legacyWinding'] = true;
      }
    }
  }
  return json;
}

Map<String, dynamic> _migrateV1ToV2(Map<String, dynamic> json) {
  final stageValue = json['stage'];
  if (stageValue is! Map) {
    throw const FsceneFormatException('Document stage must be an object');
  }
  final stage = Map<String, dynamic>.from(stageValue);
  final handedness = stage['handedness'] as String? ?? 'right';
  if (handedness != 'left') {
    throw const FsceneVersionException(
      'Right-handed version 1 documents cannot be migrated. Re-import the '
      'source glTF.',
    );
  }
  final nodesValue = json['nodes'];
  if (nodesValue is Map &&
      nodesValue.values.any(
        (node) => node is Map && node['excludeWindingParity'] == true,
      )) {
    throw const FsceneVersionException(
      'Version 1 documents using excludeWindingParity cannot be migrated. '
      'Re-import the source glTF.',
    );
  }
  stage
    ..remove('upAxis')
    ..remove('unitsPerMeter')
    ..remove('handedness');
  return Map<String, dynamic>.from(json)..['stage'] = stage;
}

/// Thrown when a `.fscene` document is malformed.
/// {@category Serialization}
class FsceneFormatException implements Exception {
  /// Creates a format exception with the given [message].
  const FsceneFormatException(this.message);

  /// What is wrong with the document.
  final String message;

  @override
  String toString() => 'FsceneFormatException: $message';
}

/// Thrown when a document's version cannot be loaded (newer than supported,
/// or missing a migration step).
/// {@category Serialization}
class FsceneVersionException implements Exception {
  /// Creates a version exception with the given [message].
  const FsceneVersionException(this.message);

  /// What went wrong with the version.
  final String message;

  @override
  String toString() => 'FsceneVersionException: $message';
}

/// Thrown when a document requires a format feature this build does not
/// support.
/// {@category Serialization}
class FsceneUnsupportedFeatureException implements Exception {
  /// Creates an exception naming the unsupported [feature].
  const FsceneUnsupportedFeatureException(this.feature);

  /// The required feature this build does not support.
  final String feature;

  @override
  String toString() =>
      'FsceneUnsupportedFeatureException: required feature "$feature" '
      'is not supported';
}

/// Serializes [doc] to canonical `.fscene` JSON text.
/// {@category Serialization}
String writeFscene(SceneDocument doc) => canonicalJson(encodeDocument(doc));

/// Parses a `.fscene` document from [source].
///
/// Accepts a JSONC superset on read (`//` and `/* */` comments, trailing
/// commas), runs the version migration chain, then decodes. Pass [migrations]
/// to override the built-in chain (for tests). Unknown fields are ignored.
/// {@category Serialization}
SceneDocument readFscene(String source, {List<FsceneMigration>? migrations}) =>
    decodeDocument(
      migrateFscene(parseFsceneJson(source), migrations: migrations),
    );

/// The raw JSON tree of a `.fscene` document, comments and trailing commas
/// allowed, at whatever version it was written.
Map<String, dynamic> parseFsceneJson(String source) {
  final decoded = jsonDecode(stripJsonc(source));
  if (decoded is! Map) {
    throw const FsceneFormatException('Top-level value must be an object');
  }
  return Map<String, dynamic>.from(decoded);
}

/// Runs the version migration chain over a raw decoded [json] document,
/// upgrading it to [currentFsceneVersion]. Throws [FsceneVersionException]
/// for a newer-than-supported version or a missing migration step.
/// {@category Serialization}
Map<String, dynamic> migrateFscene(
  Map<String, dynamic> json, {
  List<FsceneMigration>? migrations,
}) {
  final steps = migrations ?? _builtInMigrations;
  final encodedVersion = json['fscene'];
  if (encodedVersion is! int) {
    throw const FsceneVersionException('Document has no format version');
  }
  var version = encodedVersion;
  if (version > currentFsceneVersion) {
    throw FsceneVersionException(
      'Document version $version is newer than supported $currentFsceneVersion',
    );
  }
  while (version < currentFsceneVersion) {
    if (version >= steps.length) {
      throw FsceneVersionException('No migration from version $version');
    }
    json = steps[version](json);
    version++;
    json['fscene'] = version;
  }
  return json;
}

//-----------------------------------------------------------------------------
// Encode
//-----------------------------------------------------------------------------

/// Encodes [doc] as a JSON tree (maps, lists, and primitives).
/// {@category Serialization}
Map<String, dynamic> encodeDocument(SceneDocument doc) {
  final prefixes = _buildPrefixMap(doc);
  String idKey(LocalId id) => '${prefixes[id] ?? 'id'}:${id.toToken()}';

  final json = <String, dynamic>{
    'fscene': doc.formatVersion,
    'documentId': doc.documentId.toToken(),
  };
  if (doc.featuresUsed.isNotEmpty) {
    json['featuresUsed'] = doc.featuresUsed.toList()..sort();
  }
  if (doc.featuresRequired.isNotEmpty) {
    json['featuresRequired'] = doc.featuresRequired.toList()..sort();
  }
  if (doc.generator != null) json['generator'] = doc.generator;
  if (doc.payloadSource != null) json['payloadSource'] = doc.payloadSource;
  json['stage'] = encodeStage(doc.stage, idKey);
  if (doc.resources.isNotEmpty) {
    json['resources'] = _encodeIdMap(
      doc.resources,
      idKey,
      (r) => _encodeResource(r, idKey),
    );
  }
  json['nodes'] = _encodeIdMap(doc.nodes, idKey, (n) => _encodeNode(n, idKey));
  json['roots'] = [for (final id in doc.roots) idKey(id)];
  if (doc.skins.isNotEmpty) {
    json['skins'] = _encodeIdMap(
      doc.skins,
      idKey,
      (s) => _encodeSkin(s, idKey),
    );
  }
  if (doc.payloads.isNotEmpty) {
    json['payloads'] = _encodeIdMap(doc.payloads, idKey, _encodePayload);
  }
  if (doc.views.isNotEmpty) {
    json['views'] = [for (final view in doc.views) _encodeView(view, idKey)];
  }
  final editor = doc.editor;
  if (editor != null) {
    final camera = editor.camera;
    json['editor'] = {
      if (camera != null)
        'camera': {
          'azimuth': camera.azimuth,
          'elevation': camera.elevation,
          'radius': camera.radius,
          'target': _vec3Json(camera.target),
          if (camera.orthographic) 'orthographic': true,
          ...camera.unknown,
        },
      if (editor.selection.isNotEmpty)
        'selection': [for (final id in editor.selection) idKey(id)],
      ...editor.unknown,
    };
  }
  json.addAll(doc.unknown);
  return json;
}

Map<String, dynamic> _encodeView(
  RenderViewSpec view,
  String Function(LocalId) idKey,
) => {
  'camera': idKey(view.cameraNode),
  if (view.target != null) 'target': idKey(view.target!),
  if (view.layerMask != 0xFFFFFFFF) 'layerMask': view.layerMask,
  if (view.order != 0) 'order': view.order,
  if (view.antiAliasingMode != null) 'antiAliasing': view.antiAliasingMode,
  if (view.renderScale != null) 'renderScale': view.renderScale,
  if (view.filterQuality != null) 'filterQuality': view.filterQuality,
  ...view.unknown,
};

Map<LocalId, String> _buildPrefixMap(SceneDocument doc) {
  final prefixes = <LocalId, String>{};
  for (final id in doc.nodes.keys) {
    prefixes[id] = 'n';
  }
  for (final r in doc.resources.values) {
    prefixes[r.id] = switch (r) {
      GeometryResource() => 'geo',
      MaterialResource() => 'mat',
      TextureResource() => 'tex',
      RenderTextureResource() => 'rt',
      EnvironmentResource() => 'env',
      AnimationClipResource() => 'clip',
      BoneMapResource() => 'bmap',
      AnimationStateMachineResource() => 'sm',
      SequenceResource() => 'seq',
    };
  }
  for (final id in doc.skins.keys) {
    prefixes[id] = 'skin';
  }
  for (final id in doc.payloads.keys) {
    prefixes[id] = 'chunk';
  }
  return prefixes;
}

Map<String, dynamic> _encodeIdMap<V>(
  Map<LocalId, V> map,
  String Function(LocalId) idKey,
  Object Function(V) encode,
) {
  final entries = map.entries.toList()
    ..sort((a, b) => a.key.toToken().compareTo(b.key.toToken()));
  return {for (final e in entries) idKey(e.key): encode(e.value)};
}

String _tokenIdKey(LocalId id) => id.toToken();

/// Encodes [s] to its canonical JSON map (also used to compare stages for
/// equality in the scene diff). [idKey] keys the environment-resource
/// reference; the diff uses the default raw-token form.
/// {@category Serialization}
Map<String, dynamic> encodeStage(
  StageMetadata s, [
  String Function(LocalId) idKey = _tokenIdKey,
]) => {
  if (s.environmentRef != null) 'environmentRef': idKey(s.environmentRef!),
  if (s.antiAliasingMode != 'auto') 'antiAliasing': s.antiAliasingMode,
  if (s.renderScale != 1.0) 'renderScale': s.renderScale,
  if (s.filterQuality != 'medium') 'filterQuality': s.filterQuality,
  ...s.unknown,
};

/// Encodes the look fields shared by the stage (the global base) and each
/// environment volume. They are the image-based-lighting environment, its
/// intensity and reflection size, exposure, tone mapping, the skybox, and sky
/// lighting.
Map<String, dynamic> _encodeLook({
  required String Function(LocalId) idKey,
  required EnvironmentSpec environment,
  required double environmentIntensity,
  required double exposure,
  required String toneMapping,
  required double agxWhite,
  required double agxContrast,
  required double environmentRotationY,
  required bool environmentMirrorZ,
  required int? radianceCubeSize,
  required SkyboxSpec? skybox,
  required SkyEnvironmentSpec? skyEnvironment,
  required EnvironmentEffectsSpec effects,
  required bool overridesEffects,
}) => {
  'environment': switch (environment) {
    StudioEnvironment() => {'type': 'studio', ...environment.unknown},
    AssetEnvironment(:final asset) => {
      'type': 'asset',
      'ref': asset.key,
      ...environment.unknown,
    },
    PayloadEnvironment(:final payload) => {
      'type': 'payload',
      'payload': idKey(payload),
      ...environment.unknown,
    },
    ConstantEnvironment(:final color) => {
      'type': 'constant',
      'color': _vec3Json(color),
      ...environment.unknown,
    },
    EmptyEnvironment() => {'type': 'empty', ...environment.unknown},
  },
  'environmentIntensity': environmentIntensity,
  'exposure': exposure,
  'toneMapping': toneMapping,
  if (agxWhite != 16.29) 'agxWhite': agxWhite,
  if (agxContrast != 1.25) 'agxContrast': agxContrast,
  if (environmentRotationY != 0.0) 'environmentRotationY': environmentRotationY,
  if (environmentMirrorZ) 'environmentMirrorZ': true,
  if (radianceCubeSize != null) 'radianceCubeSize': radianceCubeSize,
  if (overridesEffects) 'effects': _encodeEnvironmentEffects(effects),
  if (skybox != null)
    'skybox': {
      'source': encodeSkySource(skybox.source),
      'intensity': skybox.intensity,
      ...skybox.unknown,
    },
  if (skyEnvironment != null)
    'skyEnvironment': {
      'source': encodeSkySource(skyEnvironment.source),
      'refresh': skyEnvironment.refresh,
      'intervalSeconds': skyEnvironment.intervalSeconds,
      'faceResolution': skyEnvironment.faceResolution,
      'equirectWidth': skyEnvironment.equirectWidth,
      if (skyEnvironment.sunLight != null)
        'sunLight': _encodeSunLight(skyEnvironment.sunLight!),
      ...skyEnvironment.unknown,
    },
};

Map<String, dynamic> _encodeSunLight(SunLightSpec s) => {
  if (!s.castsShadow) 'castsShadow': false,
  if (s.intensityScale != 1.0) 'intensityScale': s.intensityScale,
  if (s.priority != 0) 'priority': s.priority,
  if (!s.cacheStaticShadows) 'cacheStaticShadows': false,
  if (s.shadowSoftness != 0.08) 'shadowSoftness': s.shadowSoftness,
  if (s.shadowMaxDistance != 150.0) 'shadowMaxDistance': s.shadowMaxDistance,
  if (s.shadowCascadeCount != 4) 'shadowCascadeCount': s.shadowCascadeCount,
  if (s.shadowMapResolution != 1024)
    'shadowMapResolution': s.shadowMapResolution,
  if (s.shadowDepthBias != 0.02) 'shadowDepthBias': s.shadowDepthBias,
  if (s.shadowNormalBias != 0.02) 'shadowNormalBias': s.shadowNormalBias,
  if (s.shadowFadeRange != 2.0) 'shadowFadeRange': s.shadowFadeRange,
  if (s.shadowCascadeSplitLambda != 0.6)
    'shadowCascadeSplitLambda': s.shadowCascadeSplitLambda,
  if (s.shadowAmbientStrength != 0.0)
    'shadowAmbientStrength': s.shadowAmbientStrength,
  if (s.shadowFilter != 'rotatedPoisson') 'shadowFilter': s.shadowFilter,
  if (s.contactShadows) 'contactShadows': true,
  if (s.contactShadowDistance != 0.3)
    'contactShadowDistance': s.contactShadowDistance,
  if (s.angularRadius != 0.005) 'angularRadius': s.angularRadius,
  if (s.shadowCasterFaces != 'front') 'shadowCasterFaces': s.shadowCasterFaces,
  ...s.unknown,
};

Map<String, dynamic> _encodeEnvironmentEffects(EnvironmentEffectsSpec e) {
  final colorGrading = <String, dynamic>{
    if (e.colorGradingEnabled) 'enabled': true,
    if (e.brightness != 1.0) 'brightness': e.brightness,
    if (e.contrast != 1.0) 'contrast': e.contrast,
    if (e.saturation != 1.0) 'saturation': e.saturation,
    if (e.temperature != 0.0) 'temperature': e.temperature,
    if (e.tint != 0.0) 'tint': e.tint,
    if (e.lift != Vector3.zero()) 'lift': _vec3Json(e.lift),
    if (e.gamma != Vector3.all(1.0)) 'gamma': _vec3Json(e.gamma),
    if (e.gain != Vector3.all(1.0)) 'gain': _vec3Json(e.gain),
    if (e.colorGradingLut != null) 'lut': e.colorGradingLut!.key,
    if (e.colorGradingLutBlend != 1.0) 'lutBlend': e.colorGradingLutBlend,
  };
  final bloom = <String, dynamic>{
    if (e.bloomEnabled) 'enabled': true,
    if (e.bloomThreshold != 1.0) 'threshold': e.bloomThreshold,
    if (e.bloomIntensity != 0.15) 'intensity': e.bloomIntensity,
    if (e.bloomScatter != 0.7) 'scatter': e.bloomScatter,
  };
  final lensFlare = <String, dynamic>{
    if (e.lensFlareEnabled) 'enabled': true,
    if (e.lensFlareIntensity != 1.0) 'intensity': e.lensFlareIntensity,
    if (e.lensFlareGhostCount != 4) 'ghostCount': e.lensFlareGhostCount,
    if (e.lensFlareGhostSpacing != 0.3) 'ghostSpacing': e.lensFlareGhostSpacing,
    if (e.lensFlareHaloRadius != 0.35) 'haloRadius': e.lensFlareHaloRadius,
    if (e.lensFlareHaloIntensity != 1.0)
      'haloIntensity': e.lensFlareHaloIntensity,
    if (e.lensFlareChromaticAberration != 0.005)
      'chromaticAberration': e.lensFlareChromaticAberration,
  };
  final vignette = <String, dynamic>{
    if (e.vignetteEnabled) 'enabled': true,
    if (e.vignetteIntensity != 0.5) 'intensity': e.vignetteIntensity,
    if (e.vignetteRadius != 0.75) 'radius': e.vignetteRadius,
    if (e.vignetteSmoothness != 0.5) 'smoothness': e.vignetteSmoothness,
  };
  final chromaticAberration = <String, dynamic>{
    if (e.chromaticAberrationEnabled) 'enabled': true,
    if (e.chromaticAberrationIntensity != 0.2)
      'intensity': e.chromaticAberrationIntensity,
  };
  final filmGrain = <String, dynamic>{
    if (e.filmGrainEnabled) 'enabled': true,
    if (e.filmGrainIntensity != 0.3) 'intensity': e.filmGrainIntensity,
  };
  final ao = <String, dynamic>{
    if (e.ambientOcclusionEnabled) 'enabled': true,
    if (e.ambientOcclusionMethod != 'obscurance')
      'method': e.ambientOcclusionMethod,
    if (e.ambientOcclusionRadius != 0.33) 'radius': e.ambientOcclusionRadius,
    if (e.ambientOcclusionIntensity != 1.0)
      'intensity': e.ambientOcclusionIntensity,
    if (e.ambientOcclusionBias != 0.07) 'bias': e.ambientOcclusionBias,
    if (e.ambientOcclusionPower != 1.5) 'power': e.ambientOcclusionPower,
    if (e.ambientOcclusionDetail != 0.5) 'detail': e.ambientOcclusionDetail,
    if (e.ambientOcclusionHorizonAngle != 0.06)
      'horizonAngle': e.ambientOcclusionHorizonAngle,
    if (e.ambientOcclusionDirectLightAffect != 0.0)
      'directLightAffect': e.ambientOcclusionDirectLightAffect,
    if (e.ambientOcclusionMultiBounce != 0.0)
      'multiBounce': e.ambientOcclusionMultiBounce,
    if (e.ambientOcclusionSampleCount != 16)
      'sampleCount': e.ambientOcclusionSampleCount,
    if (e.ambientOcclusionSliceCount != 3)
      'sliceCount': e.ambientOcclusionSliceCount,
    if (e.ambientOcclusionStepsPerSlice != 3)
      'stepsPerSlice': e.ambientOcclusionStepsPerSlice,
    if (e.ambientOcclusionVisibilityBitmask) 'visibilityBitmask': true,
    if (e.ambientOcclusionThickness != 0.5)
      'thickness': e.ambientOcclusionThickness,
    if (e.ambientOcclusionThicknessHeuristic != 0.004)
      'thicknessHeuristic': e.ambientOcclusionThicknessHeuristic,
    if (e.ambientOcclusionBentNormals) 'bentNormals': true,
    if (e.ambientOcclusionIndirectLight != 0.0)
      'indirectLight': e.ambientOcclusionIndirectLight,
    if (!e.ambientOcclusionHalfResolution) 'halfResolution': false,
    if (e.ambientOcclusionDepthMipChain) 'depthMipChain': true,
    if (e.ambientOcclusionSpecularMode != 'none')
      'specularMode': e.ambientOcclusionSpecularMode,
  };
  final ssr = <String, dynamic>{
    if (e.screenSpaceReflectionsEnabled) 'enabled': true,
    if (e.screenSpaceReflectionsIntensity != 1.0)
      'intensity': e.screenSpaceReflectionsIntensity,
    if (e.screenSpaceReflectionsMaxDistance != 24.4)
      'maxDistance': e.screenSpaceReflectionsMaxDistance,
    if (e.screenSpaceReflectionsThickness != 0.46)
      'thickness': e.screenSpaceReflectionsThickness,
    if (e.screenSpaceReflectionsRelativeThickness != 0.02)
      'relativeThickness': e.screenSpaceReflectionsRelativeThickness,
    if (e.screenSpaceReflectionsStride != 9.0)
      'stride': e.screenSpaceReflectionsStride,
    if (e.screenSpaceReflectionsMaxSteps != 90)
      'maxSteps': e.screenSpaceReflectionsMaxSteps,
    if (e.screenSpaceReflectionsBlur != 0.3)
      'blur': e.screenSpaceReflectionsBlur,
    if (e.screenSpaceReflectionsDistanceFadeStart != 0.0)
      'distanceFadeStart': e.screenSpaceReflectionsDistanceFadeStart,
    if (e.screenSpaceReflectionsResolutionScale != 1.0)
      'resolutionScale': e.screenSpaceReflectionsResolutionScale,
  };
  final gi = <String, dynamic>{
    if (e.globalIlluminationEnabled) 'enabled': true,
    if (e.globalIlluminationVolumeMode != 'followCamera')
      'volumeMode': e.globalIlluminationVolumeMode,
    if (e.globalIlluminationResolution != Vector3(16, 8, 16))
      'resolution': _vec3Json(e.globalIlluminationResolution),
    if (e.globalIlluminationExtents != Vector3(20, 10, 20))
      'extents': _vec3Json(e.globalIlluminationExtents),
    if (e.globalIlluminationIntensity != 1.0)
      'intensity': e.globalIlluminationIntensity,
    if (e.globalIlluminationHysteresis != 0.95)
      'hysteresis': e.globalIlluminationHysteresis,
    if (e.globalIlluminationShadowBias != 0.3)
      'shadowBias': e.globalIlluminationShadowBias,
    if (e.globalIlluminationVisibility != 0.7)
      'visibility': e.globalIlluminationVisibility,
    if (e.globalIlluminationVisibilityBias != 0.08)
      'visibilityBias': e.globalIlluminationVisibilityBias,
    if (e.globalIlluminationProbeUpdateBudget != 0)
      'probeUpdateBudget': e.globalIlluminationProbeUpdateBudget,
    if (e.globalIlluminationInjectionResolution != 'eighth')
      'injectionResolution': e.globalIlluminationInjectionResolution,
    if (e.globalIlluminationFireflyClamp != 8.0)
      'fireflyClamp': e.globalIlluminationFireflyClamp,
    if (e.globalIlluminationEmissiveBoost != 1.0)
      'emissiveBoost': e.globalIlluminationEmissiveBoost,
    if (e.globalIlluminationUpdateWhenIdleOnly) 'updateWhenIdleOnly': true,
    if (e.globalIlluminationBakeOnly) 'bakeOnly': true,
  };
  final fog = <String, dynamic>{
    if (e.fogEnabled) 'enabled': true,
    if (e.fogMode != 'exponential') 'mode': e.fogMode,
    if (e.fogColor != Vector3(0.6, 0.7, 0.8)) 'color': _vec3Json(e.fogColor),
    if (e.fogSkyColorInfluence != 0.0)
      'skyColorInfluence': e.fogSkyColorInfluence,
    if (e.fogDensity != 0.02) 'density': e.fogDensity,
    if (e.fogStart != 0.0) 'start': e.fogStart,
    if (e.fogEnd != 200.0) 'end': e.fogEnd,
    if (e.fogMaxOpacity != 1.0) 'maxOpacity': e.fogMaxOpacity,
    if (e.fogCutoffDistance != 0.0) 'cutoffDistance': e.fogCutoffDistance,
    if (e.fogHeight != 0.0) 'height': e.fogHeight,
    if (e.fogHeightFalloff != 0.0) 'heightFalloff': e.fogHeightFalloff,
    if (e.fogSunInScatter != 0.0) 'sunInScatter': e.fogSunInScatter,
    if (e.fogSunInScatterExponent != 8.0)
      'sunInScatterExponent': e.fogSunInScatterExponent,
  };
  final godRays = <String, dynamic>{
    if (e.godRaysEnabled) 'enabled': true,
    if (e.godRaysIntensity != 1.0) 'intensity': e.godRaysIntensity,
    if (e.godRaysDensity != 0.5) 'density': e.godRaysDensity,
    if (e.godRaysAnisotropy != 0.7) 'anisotropy': e.godRaysAnisotropy,
    if (e.godRaysStepCount != 24) 'stepCount': e.godRaysStepCount,
    if (e.godRaysMaxDistance != 200.0) 'maxDistance': e.godRaysMaxDistance,
    if (e.godRaysJitter != 1.0) 'jitter': e.godRaysJitter,
    if (e.godRaysColor != Vector3.all(1.0)) 'color': _vec3Json(e.godRaysColor),
  };
  final dof = <String, dynamic>{
    if (e.depthOfFieldEnabled) 'enabled': true,
    if (e.depthOfFieldFocusDistance != 10.0)
      'focusDistance': e.depthOfFieldFocusDistance,
    if (e.depthOfFieldFStop != 2.8) 'fStop': e.depthOfFieldFStop,
    if (e.depthOfFieldFocalLength != 0.0)
      'focalLength': e.depthOfFieldFocalLength,
    if (e.depthOfFieldSensorHeight != 0.024)
      'sensorHeight': e.depthOfFieldSensorHeight,
    if (e.depthOfFieldBlurScale != 1.0) 'blurScale': e.depthOfFieldBlurScale,
    if (e.depthOfFieldMaxForegroundBlur != 24.0)
      'maxForegroundBlur': e.depthOfFieldMaxForegroundBlur,
    if (e.depthOfFieldMaxBackgroundBlur != 32.0)
      'maxBackgroundBlur': e.depthOfFieldMaxBackgroundBlur,
    if (e.depthOfFieldBladeCount != 0) 'bladeCount': e.depthOfFieldBladeCount,
    if (e.depthOfFieldBladeRotation != 0.0)
      'bladeRotation': e.depthOfFieldBladeRotation,
    if (e.depthOfFieldBladeCurvature != 0.0)
      'bladeCurvature': e.depthOfFieldBladeCurvature,
    if (e.depthOfFieldQuality != 'medium') 'quality': e.depthOfFieldQuality,
  };
  final autoExposure = <String, dynamic>{
    if (e.autoExposureEnabled) 'enabled': true,
    if (e.autoExposureStrength != 0.55) 'strength': e.autoExposureStrength,
    if (e.autoExposureCompensation != 0.0)
      'compensation': e.autoExposureCompensation,
    if (e.autoExposureMinEv != -4.0) 'minEv': e.autoExposureMinEv,
    if (e.autoExposureMaxEv != 4.0) 'maxEv': e.autoExposureMaxEv,
    if (e.autoExposureSpeedUp != 3.0) 'speedUp': e.autoExposureSpeedUp,
    if (e.autoExposureSpeedDown != 1.0) 'speedDown': e.autoExposureSpeedDown,
  };
  final taa = <String, dynamic>{
    if (e.temporalAntiAliasingEnabled) 'enabled': true,
    if (e.temporalAntiAliasingMinimumCurrentWeight != 0.15)
      'minimumCurrentWeight': e.temporalAntiAliasingMinimumCurrentWeight,
    if (e.temporalAntiAliasingVarianceGamma != 1.2)
      'varianceGamma': e.temporalAntiAliasingVarianceGamma,
    if (e.temporalAntiAliasingSharpness != 0.15)
      'sharpness': e.temporalAntiAliasingSharpness,
    if (e.temporalAntiAliasingJitterSequenceLength != 11)
      'jitterSequenceLength': e.temporalAntiAliasingJitterSequenceLength,
    if (e.temporalAntiAliasingJitterScale != 0.46)
      'jitterScale': e.temporalAntiAliasingJitterScale,
    if (e.temporalAntiAliasingObjectMotion) 'objectMotion': true,
    if (e.temporalAntiAliasingSkinnedMotion) 'skinnedMotion': true,
  };
  final smaa = <String, dynamic>{
    if (e.smaaThreshold != 0.1) 'threshold': e.smaaThreshold,
    if (e.smaaMaxSearchSteps != 16) 'maxSearchSteps': e.smaaMaxSearchSteps,
    if (e.smaaMaxDiagonalSearchSteps != 8)
      'maxDiagonalSearchSteps': e.smaaMaxDiagonalSearchSteps,
    if (e.smaaCornerRounding != 25.0) 'cornerRounding': e.smaaCornerRounding,
  };
  return {
    if (colorGrading.isNotEmpty || e.unknownInGroups['colorGrading'] != null)
      'colorGrading': {...colorGrading, ...?e.unknownInGroups['colorGrading']},
    if (bloom.isNotEmpty || e.unknownInGroups['bloom'] != null)
      'bloom': {...bloom, ...?e.unknownInGroups['bloom']},
    if (lensFlare.isNotEmpty || e.unknownInGroups['lensFlare'] != null)
      'lensFlare': {...lensFlare, ...?e.unknownInGroups['lensFlare']},
    if (vignette.isNotEmpty || e.unknownInGroups['vignette'] != null)
      'vignette': {...vignette, ...?e.unknownInGroups['vignette']},
    if (chromaticAberration.isNotEmpty ||
        e.unknownInGroups['chromaticAberration'] != null)
      'chromaticAberration': {
        ...chromaticAberration,
        ...?e.unknownInGroups['chromaticAberration'],
      },
    if (filmGrain.isNotEmpty || e.unknownInGroups['filmGrain'] != null)
      'filmGrain': {...filmGrain, ...?e.unknownInGroups['filmGrain']},
    if (ao.isNotEmpty || e.unknownInGroups['ambientOcclusion'] != null)
      'ambientOcclusion': {...ao, ...?e.unknownInGroups['ambientOcclusion']},
    if (ssr.isNotEmpty || e.unknownInGroups['screenSpaceReflections'] != null)
      'screenSpaceReflections': {
        ...ssr,
        ...?e.unknownInGroups['screenSpaceReflections'],
      },
    if (gi.isNotEmpty || e.unknownInGroups['globalIllumination'] != null)
      'globalIllumination': {
        ...gi,
        ...?e.unknownInGroups['globalIllumination'],
      },
    if (taa.isNotEmpty || e.unknownInGroups['temporalAntiAliasing'] != null)
      'temporalAntiAliasing': {
        ...taa,
        ...?e.unknownInGroups['temporalAntiAliasing'],
      },
    if (smaa.isNotEmpty || e.unknownInGroups['smaa'] != null)
      'smaa': {...smaa, ...?e.unknownInGroups['smaa']},
    if (fog.isNotEmpty || e.unknownInGroups['fog'] != null)
      'fog': {...fog, ...?e.unknownInGroups['fog']},
    if (godRays.isNotEmpty || e.unknownInGroups['godRays'] != null)
      'godRays': {...godRays, ...?e.unknownInGroups['godRays']},
    if (dof.isNotEmpty || e.unknownInGroups['depthOfField'] != null)
      'depthOfField': {...dof, ...?e.unknownInGroups['depthOfField']},
    if (autoExposure.isNotEmpty || e.unknownInGroups['autoExposure'] != null)
      'autoExposure': {...autoExposure, ...?e.unknownInGroups['autoExposure']},
    ...e.unknown,
  };
}

/// Encodes a sky source spec to its canonical JSON form (also used to key
/// realized sky sources for sharing).
/// {@category Serialization}
Object encodeSkySource(SkySourceSpec source) => switch (source) {
  EnvironmentSkySpec(:final blurriness) => {
    'type': 'environment',
    'blurriness': blurriness,
    ...source.unknown,
  },
  FmatSkySpec(:final asset, :final properties) => {
    'type': 'fmat',
    'ref': asset.key,
    if (properties.isNotEmpty)
      'properties': {
        for (final e in properties.entries)
          e.key: encodePropertyValue(e.value, (id) => id.toToken()),
      },
    ...source.unknown,
  },
  GradientSkySpec s => {
    'type': 'gradient',
    'zenithColor': _vec3Json(s.zenithColor),
    'horizonColor': _vec3Json(s.horizonColor),
    'groundColor': _vec3Json(s.groundColor),
    'sunDirection': _vec3Json(s.sunDirection),
    'sunColor': _vec3Json(s.sunColor),
    'sunSharpness': s.sunSharpness,
    ...s.unknown,
  },
  PhysicalSkySpec s => {
    'type': 'physical',
    'sunDirection': _vec3Json(s.sunDirection),
    'sunAngularRadius': s.sunAngularRadius,
    'rayleighCoefficient': s.rayleighCoefficient,
    'rayleighColor': _vec3Json(s.rayleighColor),
    'mieCoefficient': s.mieCoefficient,
    'mieEccentricity': s.mieEccentricity,
    'mieColor': _vec3Json(s.mieColor),
    'turbidity': s.turbidity,
    'groundColor': _vec3Json(s.groundColor),
    'energy': s.energy,
    ...s.unknown,
  },
};

List<double> _vec3Json(Vector3 v) => [v.x, v.y, v.z];

/// Encodes a single resource spec the same way [encodeScene] does, for
/// canonical-form comparison (the reload diff uses this to detect resource
/// content changes).
/// {@category Serialization}
Object encodeResource(ResourceSpec r, String Function(LocalId) idKey) =>
    _encodeResource(r, idKey);

Object _encodeResource(ResourceSpec r, String Function(LocalId) idKey) {
  switch (r) {
    case GeometryResource(
      :final vertices,
      :final indices,
      :final procedural,
      :final bounds,
      :final morphTargets,
      :final legacyWinding,
      :final legacyLeftHanded,
    ):
      return {
        'kind': 'geometry',
        if (vertices != null) 'vertices': idKey(vertices),
        if (indices != null) 'indices': idKey(indices),
        if (procedural != null) 'procedural': _encodeProcedural(procedural),
        if (bounds != null)
          'bounds': {
            'min': [bounds.min.x, bounds.min.y, bounds.min.z],
            'max': [bounds.max.x, bounds.max.y, bounds.max.z],
            ...bounds.unknown,
          },
        if (r.topology != 'triangle') 'topology': r.topology,
        if (morphTargets != null)
          'morphTargets': {
            'deltas': idKey(morphTargets.deltas),
            'targetCount': morphTargets.targetCount,
            if (morphTargets.hasNormalDeltas) 'normals': true,
            if (morphTargets.hasTangentDeltas) 'tangents': true,
            if (morphTargets.targetNames.isNotEmpty)
              'names': morphTargets.targetNames,
            if (morphTargets.defaultWeights.isNotEmpty)
              'weights': morphTargets.defaultWeights,
            ...morphTargets.unknown,
          },
        if (legacyWinding) 'legacyWinding': true,
        if (legacyLeftHanded) 'legacyLeftHanded': true,
        ...r.unknown,
      };
    case TextureResource(:final payload, :final asset, :final content):
      return {
        'kind': 'texture',
        if (payload != null) 'payload': idKey(payload),
        if (asset != null) 'ref': asset.key,
        if (content != 'color') 'content': content,
        ...r.unknown,
      };
    case RenderTextureResource(
      :final width,
      :final height,
      :final update,
      :final intervalMilliseconds,
      :final filter,
      :final wrap,
    ):
      return {
        'kind': 'renderTexture',
        'width': width,
        'height': height,
        if (update != 'everyFrame') 'update': update,
        if (intervalMilliseconds != null)
          'intervalMilliseconds': intervalMilliseconds,
        if (filter != 'linear') 'filter': filter,
        if (wrap != 'clampToEdge') 'wrap': wrap,
        ...r.unknown,
      };
    case MaterialResource(
      :final type,
      :final name,
      :final properties,
      :final asset,
    ):
      return {
        'kind': 'material',
        'type': type,
        if (name.isNotEmpty) 'name': name,
        if (asset != null) 'ref': asset.key,
        if (properties.isNotEmpty)
          'properties': {
            for (final e in properties.entries)
              e.key: encodePropertyValue(e.value, idKey),
          },
        ...r.unknown,
      };
    case AnimationClipResource():
      return _encodeAnimationClip(r, idKey);
    case BoneMapResource(:final name, :final entries):
      return {
        'kind': 'boneMap',
        if (name.isNotEmpty) 'name': name,
        'entries': {for (final e in entries.entries) e.key: e.value},
        ...r.unknown,
      };
    case AnimationStateMachineResource():
      return _encodeStateMachine(r, idKey);
    case SequenceResource():
      return encodeSequence(r, idKey);
    case EnvironmentResource():
      return {
        'kind': 'environment',
        if (r.name.isNotEmpty) 'name': r.name,
        ..._encodeLook(
          idKey: idKey,
          environment: r.environment,
          environmentIntensity: r.environmentIntensity,
          exposure: r.exposure,
          toneMapping: r.toneMapping,
          agxWhite: r.agxWhite,
          agxContrast: r.agxContrast,
          environmentRotationY: r.environmentRotationY,
          environmentMirrorZ: r.environmentMirrorZ,
          radianceCubeSize: r.radianceCubeSize,
          skybox: r.skybox,
          skyEnvironment: r.skyEnvironment,
          effects: r.effects,
          overridesEffects: r.overridesEffects,
        ),
        ...r.unknown,
      };
  }
}

/// Encodes a single node the same way [encodeDocument] does, for a caller
/// that needs one node's authored form (the read protocol hands a prefab
/// instance's delta over this way rather than encoding it a second time).
/// {@category Serialization}
Map<String, dynamic> encodeNode(NodeSpec n, String Function(LocalId) idKey) =>
    _encodeNode(n, idKey);

Map<String, dynamic> _encodeNode(NodeSpec n, String Function(LocalId) idKey) {
  return {
    if (n.name.isNotEmpty) 'name': n.name,
    'transform': _encodeTransform(n.transform),
    if (n.children.isNotEmpty)
      'children': [for (final c in n.children) idKey(c)],
    if (n.components.isNotEmpty)
      'components': [for (final c in n.components) _encodeComponent(c, idKey)],
    if (n.layers != 1) 'layers': n.layers,
    if (n.skin != null) 'skin': idKey(n.skin!),
    if (n.instance != null) 'instance': _encodeInstance(n.instance!, idKey),
    if (!n.visible) 'visible': false,
    if (n.shadowCastingMode != 'on') 'shadowCasting': n.shadowCastingMode,
    if (!n.receivesShadows) 'receivesShadows': false,
    if (n.renderOrder != 0) 'renderOrder': n.renderOrder,
    ...n.unknown,
  };
}

Map<String, dynamic> _encodeTransform(TransformSpec t) => switch (t) {
  MatrixTransform(:final matrix) => {
    'matrix': matrix.storage.toList(),
    ...t.unknown,
  },
  TrsTransform(:final translation, :final rotation, :final scale) => {
    'trs': {
      't': [translation.x, translation.y, translation.z],
      'r': [rotation.x, rotation.y, rotation.z, rotation.w],
      's': [scale.x, scale.y, scale.z],
    },
    ...t.unknown,
  },
};

Map<String, dynamic> _encodeComponent(
  ComponentSpec c,
  String Function(LocalId) idKey,
) => {
  'type': c.type,
  if (c.properties.isNotEmpty)
    'properties': {
      for (final e in c.properties.entries)
        e.key: encodePropertyValue(e.value, idKey),
    },
  ...c.unknown,
};

Map<String, dynamic> _encodeInstance(
  PrefabInstanceSpec p,
  String Function(LocalId) idKey,
) => {
  'source': p.source.key,
  if (p.load != LoadPolicy.eager) 'load': p.load.name,
  if (p.overrides.isNotEmpty)
    'overrides': [
      for (final o in p.overrides)
        {
          'target': idKey(o.target),
          'path': o.path,
          'value': encodePropertyValue(o.value, idKey),
          ...o.unknown,
        },
    ],
  if (p.attachments.isNotEmpty)
    'attachments': [
      for (final a in p.attachments)
        {
          'node': idKey(a.node),
          if (a.parent != null) 'parent': idKey(a.parent!),
          ...a.unknown,
        },
    ],
  if (p.removedNodes.isNotEmpty)
    'removedNodes': [for (final id in p.removedNodes) idKey(id)],
  if (p.addedComponents.isNotEmpty)
    'addedComponents': [
      for (final c in p.addedComponents) _encodeComponent(c, idKey),
    ],
  if (p.removedComponentTypes.isNotEmpty)
    'removedComponentTypes': p.removedComponentTypes,
  if (p.memberComponents.isNotEmpty)
    'memberComponents': [
      for (final mc in p.memberComponents)
        {
          'member': idKey(mc.member),
          'component': _encodeComponent(mc.component, idKey),
          ...mc.unknown,
        },
    ],
  ...p.unknown,
};

Map<String, dynamic> _encodeSkin(SkinSpec s, String Function(LocalId) idKey) =>
    {
      'joints': [for (final j in s.joints) idKey(j)],
      'inverseBindMatrices': idKey(s.inverseBindMatrices),
      if (s.skeleton != null) 'skeleton': idKey(s.skeleton!),
      if (s.legacyLeftHanded) 'legacyLeftHanded': true,
      ...s.unknown,
    };

Map<String, dynamic> _encodeAnimationClip(
  AnimationClipResource clip,
  String Function(LocalId) idKey,
) => {
  'kind': 'animationClip',
  if (clip.name.isNotEmpty) 'name': clip.name,
  'frameRate': [clip.frameRate.numerator, clip.frameRate.denominator],
  if (clip.duration != null) 'duration': clip.duration,
  if (clip.loop != AnimationLoopMode.loop) 'loop': clip.loop.name,
  'tracks': [for (final t in clip.tracks) _encodeTrack(t, idKey)],
  if (clip.events.isNotEmpty)
    'events': [
      for (final e in clip.events)
        {
          'f': e.frame,
          'name': e.name,
          if (e.payload != null) 'payload': e.payload,
          ...e.unknown,
        },
    ],
  ...clip.unknown,
};

Map<String, dynamic> _encodeTrack(
  AnimationTrackSpec t,
  String Function(LocalId) idKey,
) => {
  if (t.target != null) 'target': idKey(t.target!),
  if (t.targetPath.isNotEmpty) 'path': t.targetPath,
  'property': t.property,
  if (t.muted) 'muted': true,
  if (t.locked) 'locked': true,
  'data': switch (t.data) {
    SampledTrackData(
      :final timeline,
      :final keyframes,
      :final interpolation,
      :final inTangents,
      :final outTangents,
      :final legacyLeftHanded,
    ) =>
      {
        'kind': 'sampled',
        'timeline': idKey(timeline),
        'keyframes': idKey(keyframes),
        if (interpolation != AnimationInterpolation.linear)
          'interpolation': interpolation.name,
        if (inTangents != null) 'inTangents': idKey(inTangents),
        if (outTangents != null) 'outTangents': idKey(outTangents),
        if (legacyLeftHanded) 'legacyLeftHanded': true,
        ...t.data.unknown,
      },
    KeyframedTrackData(:final lanes) => {
      'kind': 'keyframed',
      'lanes': [for (final lane in lanes) _encodeLane(lane, idKey)],
      ...t.data.unknown,
    },
  },
  ...t.unknown,
};

String _encodeInterp(AnimationKeyInterp i) => switch (i) {
  AnimationKeyInterp.autoClamped => 'auto',
  AnimationKeyInterp.linear => 'linear',
  AnimationKeyInterp.constant => 'constant',
  AnimationKeyInterp.bezier => 'bezier',
};

Map<String, dynamic> _encodeLane(
  AnimationCurveLane lane,
  String Function(LocalId) idKey,
) => switch (lane) {
  ScalarCurveLane(lane: final name, :final keys) => {
    if (name.isNotEmpty) 'lane': name,
    'keys': [
      for (final k in keys)
        {
          'f': k.frame,
          'v': k.v,
          if (k.interp != AnimationKeyInterp.autoClamped)
            'i': _encodeInterp(k.interp),
          if (k.inTangent != null) 'tin': [k.inTangent!.df, k.inTangent!.dv],
          if (k.outTangent != null)
            'tout': [k.outTangent!.df, k.outTangent!.dv],
          ...k.unknown,
        },
    ],
    ...lane.unknown,
  },
  RotationCurveLane(:final keys) => {
    'kind': 'rotation',
    'keys': [
      for (final k in keys)
        {
          'f': k.frame,
          'q': [k.q.x, k.q.y, k.q.z, k.q.w],
          if (k.interp != AnimationKeyInterp.autoClamped)
            'i': _encodeInterp(k.interp),
          if (k.inTangent != null) 'tin': [k.inTangent!.df, k.inTangent!.dv],
          if (k.outTangent != null)
            'tout': [k.outTangent!.df, k.outTangent!.dv],
          ...k.unknown,
        },
    ],
    ...lane.unknown,
  },
  DiscreteCurveLane(:final keys) => {
    'kind': 'discrete',
    'keys': [
      for (final k in keys)
        {'f': k.frame, 'v': encodePropertyValue(k.value, idKey), ...k.unknown},
    ],
    ...lane.unknown,
  },
};

Object _rawConditionValue(PropertyValue value) => switch (value) {
  BoolValue(:final value) => value,
  DoubleValue(:final value) => value,
  IntValue(:final value) => value,
  _ => true,
};

PropertyValue _conditionValue(Object? raw) => switch (raw) {
  bool v => BoolValue(v),
  num v => DoubleValue(v.toDouble()),
  _ => const BoolValue(true),
};

Map<String, dynamic> _encodeStateMachine(
  AnimationStateMachineResource m,
  String Function(LocalId) idKey,
) => {
  'kind': 'stateMachine',
  'version': AnimationStateMachineResource.dataVersion,
  if (m.name.isNotEmpty) 'name': m.name,
  if (m.parameters.isNotEmpty)
    'parameters': [
      for (final p in m.parameters)
        {
          'name': p.name,
          'kind': p.kind,
          if (p.defaultValue != null)
            'default': _rawConditionValue(p.defaultValue!),
          ...p.unknown,
        },
    ],
  'states': [
    for (final s in m.states)
      {
        'name': s.name,
        if (s.clip != null) 'clip': idKey(s.clip!),
        if (s.speed != 1.0) 'speed': s.speed,
        if (s.parent != null) 'parent': s.parent,
        ...s.unknown,
      },
  ],
  if (m.transitions.isNotEmpty)
    'transitions': [
      for (final t in m.transitions)
        {
          'from': t.from,
          'to': t.to,
          if (t.conditions.isNotEmpty)
            'conditions': [
              for (final c in t.conditions)
                {
                  'param': c.param,
                  'op': c.op,
                  'value': _rawConditionValue(c.value),
                  ...c.unknown,
                },
            ],
          if (t.duration != 0.25) 'duration': t.duration,
          if (t.switchMode != 'immediate') 'switch': t.switchMode,
          if (t.exitTime != null) 'exitTime': t.exitTime,
          if (t.priority != 0) 'priority': t.priority,
          ...t.unknown,
        },
    ],
  if (m.defaultState.isNotEmpty) 'default': m.defaultState,
  ...m.unknown,
};

AnimationStateMachineResource _decodeStateMachine(
  LocalId id,
  Map<String, dynamic> json,
) {
  final version = json['version'] as int? ?? 1;
  if (version > AnimationStateMachineResource.dataVersion) {
    throw FsceneVersionException(
      'State machine "${json['name'] ?? id.toToken()}" is data version '
      '$version, newer than the ${AnimationStateMachineResource.dataVersion} '
      'this build reads',
    );
  }
  return _decodeStateMachineData(id, json);
}

AnimationStateMachineResource _decodeStateMachineData(
  LocalId id,
  Map<String, dynamic> json,
) => AnimationStateMachineResource(
  id,
  name: json['name'] as String? ?? '',
  parameters: [
    for (final p in (json['parameters'] as List? ?? const []))
      MachineParameter(
        (p as Map)['name'] as String,
        p['kind'] as String? ?? 'number',
        defaultValue: p.containsKey('default')
            ? _conditionValue(p['default'])
            : null,
        unknown: _restOf(p, const {'name', 'kind', 'default'}),
      ),
  ],
  states: [
    for (final s in (json['states'] as List? ?? const []))
      MachineState(
        (s as Map)['name'] as String,
        clip: s['clip'] != null ? LocalId.parse(s['clip'] as String) : null,
        speed: _d(s['speed'] ?? 1.0),
        parent: s['parent'] as String?,
        unknown: _restOf(s, const {'name', 'clip', 'speed', 'parent'}),
      ),
  ],
  transitions: [
    for (final t in (json['transitions'] as List? ?? const []))
      MachineTransition(
        from: (t as Map)['from'] as String,
        to: t['to'] as String,
        conditions: [
          for (final c in (t['conditions'] as List? ?? const []))
            MachineCondition(
              (c as Map)['param'] as String,
              c['op'] as String? ?? 'eq',
              _conditionValue(c['value']),
              unknown: _restOf(c, const {'param', 'op', 'value'}),
            ),
        ],
        duration: _d(t['duration'] ?? 0.25),
        switchMode: t['switch'] as String? ?? 'immediate',
        exitTime: t['exitTime'] != null ? _d(t['exitTime']) : null,
        priority: t['priority'] as int? ?? 0,
        unknown: _restOf(t, const {
          'from',
          'to',
          'conditions',
          'duration',
          'switch',
          'exitTime',
          'priority',
        }),
      ),
  ],
  defaultState: json['default'] as String? ?? '',
  unknown: _rest(json, const {
    'kind',
    'version',
    'name',
    'parameters',
    'states',
    'transitions',
    'default',
  }),
);

/// Encodes [sequence] as the JSON a document stores it as, ids written
/// through [idKey].
/// {@category Documents}
Map<String, dynamic> encodeSequence(
  SequenceResource sequence,
  String Function(LocalId) idKey,
) => {
  'kind': 'sequence',
  'version': SequenceResource.dataVersion,
  if (sequence.name.isNotEmpty) 'name': sequence.name,
  'frameRate': [sequence.frameRate.numerator, sequence.frameRate.denominator],
  if (sequence.duration != null) 'duration': sequence.duration,
  if (sequence.roles.isNotEmpty)
    'roles': [
      for (final role in sequence.roles)
        {
          'name': role.name,
          if (role.kind != SequenceRoleKinds.node) 'kind': role.kind,
          if (role.node != null) 'node': idKey(role.node!),
          ...role.unknown,
        },
    ],
  if (sequence.groups.isNotEmpty) 'groups': sequence.groups,
  if (sequence.parameters.isNotEmpty)
    'parameters': [
      for (final p in sequence.parameters)
        {
          'name': p.name,
          'kind': p.kind,
          if (p.defaultValue != null)
            'default': _rawConditionValue(p.defaultValue!),
          ...p.unknown,
        },
    ],
  'tracks': [
    for (final track in sequence.tracks)
      {
        'role': track.role,
        if (track.name.isNotEmpty) 'name': track.name,
        if (track.group.isNotEmpty) 'group': track.group,
        if (track.muted) 'muted': true,
        ...switch (track) {
          SequenceCurveTrack(:final spec) => {
            'kind': 'curve',
            'curve': _encodeTrack(spec, idKey),
          },
          SequenceBlockTrack(:final kind, :final blocks) => {
            'kind': kind,
            'blocks': [for (final b in blocks) _encodeSequenceBlock(b, idKey)],
          },
        },
        ...track.unknown,
      },
  ],
  if (sequence.markers.isNotEmpty)
    'markers': [
      for (final m in sequence.markers)
        {
          'name': m.name,
          'time': _encodeSequenceTime(m.time),
          if (m.kind != SequenceMarkerKind.event) 'kind': m.kind.name,
          if (m.payload != null) 'payload': m.payload,
          if (m.target != null) 'target': m.target,
          if (m.conditions.isNotEmpty)
            'conditions': [
              for (final c in m.conditions)
                {
                  'param': c.param,
                  'op': c.op,
                  'value': _rawConditionValue(c.value),
                  ...c.unknown,
                },
            ],
          if (m.skip != SequenceSkipPolicy.fireAll) 'skip': m.skip.name,
          ...m.unknown,
        },
    ],
  if (sequence.transcript.isNotEmpty)
    'transcript': [
      for (final cue in sequence.transcript)
        {
          'id': cue.id,
          'start': cue.start,
          'end': cue.end,
          if (cue.text.isNotEmpty) 'text': cue.text,
          if (cue.speaker.isNotEmpty) 'speaker': cue.speaker,
          if (cue.words.isNotEmpty)
            'words': [
              for (final word in cue.words) [word.text, word.start, word.end],
            ],
          ...cue.unknown,
        },
    ],
  if (sequence.outputs.isNotEmpty)
    'outputs': [
      for (final output in sequence.outputs)
        {
          'name': output.name,
          'width': output.width,
          'height': output.height,
          'frameRate': [
            output.frameRate.numerator,
            output.frameRate.denominator,
          ],
          ...output.unknown,
        },
    ],
  ...sequence.unknown,
};

// A plain frame is a number. An anchored time keeps its resolved frame
// beside the anchor, so a reader that only plays never resolves one.
Object _encodeSequenceTime(SequenceTime time) => time.anchor == null
    ? time.frame
    : {
        'at': time.anchor,
        if (time.offset != 0) 'offset': time.offset,
        'f': time.frame,
      };

SequenceTime _decodeSequenceTime(Object? json) {
  if (json is Map) {
    final anchor = json['at'];
    if (anchor is! String) {
      throw FsceneFormatException(
        'An anchored time needs "at", the thing it follows, got $json',
      );
    }
    return SequenceTime(
      json['f'] == null ? 0 : _frame(json['f']),
      anchor: anchor,
      offset: json['offset'] == null ? 0 : _frame(json['offset']),
    );
  }
  return SequenceTime(_frame(json));
}

List<Map<String, dynamic>> _encodeScalarKeys(List<ScalarKey> keys) => [
  for (final k in keys)
    {
      'f': k.frame,
      'v': k.v,
      if (k.interp != AnimationKeyInterp.autoClamped)
        'i': _encodeInterp(k.interp),
      if (k.inTangent != null) 'tin': [k.inTangent!.df, k.inTangent!.dv],
      if (k.outTangent != null) 'tout': [k.outTangent!.df, k.outTangent!.dv],
      ...k.unknown,
    },
];

List<ScalarKey> _decodeScalarKeys(List<dynamic> keys) => [
  for (final k in keys)
    ScalarKey(
      _frame((k as Map)['f']),
      _d(k['v']),
      interp: _decodeInterp(k['i']),
      inTangent: _decodeTangent(k['tin']),
      outTangent: _decodeTangent(k['tout']),
      unknown: _restOf(k, _curveKeyKeys),
    ),
];

Map<String, dynamic> _encodeSequenceBlock(
  SequenceBlock block,
  String Function(LocalId) idKey,
) => {
  'id': block.id,
  'start': _encodeSequenceTime(block.start),
  'duration': block.duration,
  if (block.sourceOffset != 0) 'sourceOffset': block.sourceOffset,
  if (block.timeScale != 1) 'timeScale': block.timeScale,
  if (block.remap != null) 'remap': _encodeScalarKeys(block.remap!),
  if (block.loop != SequenceBlockLoop.once) 'loop': block.loop.name,
  if (block.weight != 1) 'weight': block.weight,
  if (block.weightCurve != null)
    'weightCurve': _encodeScalarKeys(block.weightCurve!),
  if (block.fadeIn != 0) 'fadeIn': block.fadeIn,
  if (block.fadeOut != 0) 'fadeOut': block.fadeOut,
  if (block.resource != null) 'resource': idKey(block.resource!),
  if (block.asset != null) 'asset': block.asset,
  if (block.component != null) 'component': block.component,
  ...block.unknown,
};

T _enumNamed<T extends Enum>(
  List<T> values,
  Object? name,
  T fallback,
  String what,
) {
  if (name == null) return fallback;
  for (final value in values) {
    if (value.name == name) return value;
  }
  throw FsceneFormatException(
    '$what is "$name", which is not one of '
    '${[for (final v in values) v.name].join(', ')}',
  );
}

/// Decodes a sequence from the JSON [encodeSequence] writes, as the resource
/// [id].
///
/// Throws an [FsceneVersionException] for a sequence written by a newer
/// build, and an [FsceneFormatException] for one that is malformed.
/// {@category Documents}
SequenceResource decodeSequence(LocalId id, Map<String, dynamic> json) {
  final version = json['version'] as int? ?? 1;
  if (version > SequenceResource.dataVersion) {
    throw FsceneVersionException(
      'Sequence "${json['name'] ?? id.toToken()}" is data version $version, '
      'newer than the ${SequenceResource.dataVersion} this build reads',
    );
  }
  try {
    return SequenceResource(
      id,
      name: json['name'] as String? ?? '',
      frameRate: _decodeFrameRate(json['frameRate']),
      duration: json['duration'] == null ? null : _frame(json['duration']),
      roles: [
        for (final r in (json['roles'] as List? ?? const []))
          SequenceRole(
            (r as Map)['name'] as String,
            kind: r['kind'] as String? ?? SequenceRoleKinds.node,
            node: r['node'] != null ? LocalId.parse(r['node'] as String) : null,
            unknown: _restOf(r, const {'name', 'kind', 'node'}),
          ),
      ],
      groups: [
        for (final g in (json['groups'] as List? ?? const [])) g as String,
      ],
      parameters: [
        for (final p in (json['parameters'] as List? ?? const []))
          MachineParameter(
            (p as Map)['name'] as String,
            p['kind'] as String? ?? 'number',
            defaultValue: p.containsKey('default')
                ? _conditionValue(p['default'])
                : null,
            unknown: _restOf(p, const {'name', 'kind', 'default'}),
          ),
      ],
      tracks: [
        for (final t in (json['tracks'] as List? ?? const []))
          _decodeSequenceTrack(Map<String, dynamic>.from(t as Map)),
      ],
      markers: [
        for (final m in (json['markers'] as List? ?? const []))
          SequenceMarker(
            (m as Map)['name'] as String,
            _decodeSequenceTime(m['time']),
            kind: _enumNamed(
              SequenceMarkerKind.values,
              m['kind'],
              SequenceMarkerKind.event,
              'The kind of marker "${m['name']}"',
            ),
            payload: m['payload'] as String?,
            target: m['target'] as String?,
            conditions: [
              for (final c in (m['conditions'] as List? ?? const []))
                MachineCondition(
                  (c as Map)['param'] as String,
                  c['op'] as String? ?? 'eq',
                  _conditionValue(c['value']),
                  unknown: _restOf(c, const {'param', 'op', 'value'}),
                ),
            ],
            skip: _enumNamed(
              SequenceSkipPolicy.values,
              m['skip'],
              SequenceSkipPolicy.fireAll,
              'The skip policy of marker "${m['name']}"',
            ),
            unknown: _restOf(m, const {
              'name',
              'time',
              'kind',
              'payload',
              'target',
              'conditions',
              'skip',
            }),
          ),
      ],
      transcript: [
        for (final c in (json['transcript'] as List? ?? const []))
          SequenceCue(
            id: (c as Map)['id'] as String,
            start: _frame(c['start']),
            end: _frame(c['end']),
            text: c['text'] as String? ?? '',
            speaker: c['speaker'] as String? ?? '',
            words: [
              for (final w in (c['words'] as List? ?? const []))
                SequenceWord(
                  (w as List)[0] as String,
                  _frame(w[1]),
                  _frame(w[2]),
                ),
            ],
            unknown: _restOf(c, const {
              'id',
              'start',
              'end',
              'text',
              'speaker',
              'words',
            }),
          ),
      ],
      outputs: [
        for (final o in (json['outputs'] as List? ?? const []))
          SequenceOutput(
            (o as Map)['name'] as String,
            width: _frame(o['width']),
            height: _frame(o['height']),
            frameRate: _decodeFrameRate(o['frameRate']),
            unknown: _restOf(o, const {'name', 'width', 'height', 'frameRate'}),
          ),
      ],
      unknown: _rest(json, const {
        'kind',
        'version',
        'name',
        'frameRate',
        'duration',
        'roles',
        'groups',
        'parameters',
        'tracks',
        'markers',
        'transcript',
        'outputs',
      }),
    );
  } on TypeError catch (e) {
    throw FsceneFormatException(
      'Sequence "${json['name'] ?? id.toToken()}" is malformed: $e',
    );
  } on RangeError catch (e) {
    throw FsceneFormatException(
      'Sequence "${json['name'] ?? id.toToken()}" is malformed: $e',
    );
  }
}

const _sequenceTrackKeys = {'role', 'name', 'group', 'muted', 'kind'};

SequenceTrack _decodeSequenceTrack(Map<String, dynamic> json) {
  final role = json['role'] as String? ?? '';
  final name = json['name'] as String? ?? '';
  final group = json['group'] as String? ?? '';
  final muted = json['muted'] as bool? ?? false;
  final kind = json['kind'] as String? ?? 'curve';
  if (kind == 'curve') {
    final curve = json['curve'];
    if (curve is! Map) {
      throw FsceneFormatException(
        'A curve track needs "curve", its property and keys',
      );
    }
    return SequenceCurveTrack(
      role: role,
      spec: _decodeTrack(Map<String, dynamic>.from(curve)),
      name: name,
      group: group,
      muted: muted,
      unknown: _rest(json, const {..._sequenceTrackKeys, 'curve'}),
    );
  }
  return SequenceBlockTrack(
    role: role,
    kind: kind,
    blocks: [
      for (final b in (json['blocks'] as List? ?? const []))
        SequenceBlock(
          id: (b as Map)['id'] as String,
          start: _decodeSequenceTime(b['start']),
          duration: _frame(b['duration']),
          sourceOffset: b['sourceOffset'] == null
              ? 0
              : _frame(b['sourceOffset']),
          timeScale: _d(b['timeScale'] ?? 1.0),
          remap: b['remap'] == null
              ? null
              : _decodeScalarKeys(b['remap'] as List),
          loop: _enumNamed(
            SequenceBlockLoop.values,
            b['loop'],
            SequenceBlockLoop.once,
            'The loop mode of block "${b['id']}"',
          ),
          weight: _d(b['weight'] ?? 1.0),
          weightCurve: b['weightCurve'] == null
              ? null
              : _decodeScalarKeys(b['weightCurve'] as List),
          fadeIn: b['fadeIn'] == null ? 0 : _frame(b['fadeIn']),
          fadeOut: b['fadeOut'] == null ? 0 : _frame(b['fadeOut']),
          resource: b['resource'] != null
              ? LocalId.parse(b['resource'] as String)
              : null,
          asset: b['asset'] as String?,
          component: b['component'] as String?,
          unknown: _restOf(b, const {
            'id',
            'start',
            'duration',
            'sourceOffset',
            'timeScale',
            'remap',
            'loop',
            'weight',
            'weightCurve',
            'fadeIn',
            'fadeOut',
            'resource',
            'asset',
            'component',
          }),
        ),
    ],
    name: name,
    group: group,
    muted: muted,
    unknown: _rest(json, const {..._sequenceTrackKeys, 'blocks'}),
  );
}

Map<String, dynamic> _encodePayload(PayloadSpec p) => {
  'encoding': p.encoding.name,
  if (p.layout != null) 'layout': p.layout,
  if (p.format != null) 'format': p.format,
  if (p.width != null) 'width': p.width,
  if (p.height != null) 'height': p.height,
  if (p.length != null) 'length': p.length,
  ...p.unknown,
};

//-----------------------------------------------------------------------------
// Unknown-key preservation
//-----------------------------------------------------------------------------

/// The entries of [json] this build does not recognize.
///
/// Covers entity objects and the value objects nested inside them, down to
/// each environment effects group. A property value with a tag this build
/// does not know is preserved as an `UnknownValue` rather than rejected.
///
/// Decoders pass the keys they read; whatever is left is kept on the spec and
/// written back out unchanged, so a document from a newer engine or from an
/// extension survives a load and save. Preserved keys are re-emitted after
/// the known ones, which keeps a rewrite stable but does not reproduce a
/// foreign writer's key order.
// [_rest] for a nested object, whose reader hands back an untyped map.
Map<String, Object?> _restOf(Map<dynamic, dynamic> json, Set<String> known) {
  Map<String, Object?>? rest;
  for (final entry in json.entries) {
    if (known.contains(entry.key)) continue;
    (rest ??= {})['${entry.key}'] = entry.value;
  }
  return rest ?? const {};
}

Map<String, Object?> _rest(Map<String, dynamic> json, Set<String> known) {
  final rest = <String, Object?>{};
  for (final entry in json.entries) {
    if (!known.contains(entry.key)) rest[entry.key] = entry.value;
  }
  return rest;
}

//-----------------------------------------------------------------------------
// Decode
//-----------------------------------------------------------------------------

/// Decodes a [SceneDocument] from a raw JSON tree (already migrated to the
/// current version). Throws on an unsupported required feature.
/// {@category Serialization}
const Set<String> _documentKeys = {
  'fscene',
  'documentId',
  'featuresUsed',
  'featuresRequired',
  'generator',
  'payloadSource',
  'stage',
  'resources',
  'nodes',
  'roots',
  'skins',
  'payloads',
  'views',
  'editor',
};

SceneDocument decodeDocument(Map<String, dynamic> json) {
  final version = json['fscene'] as int? ?? currentFsceneVersion;
  if (version != currentFsceneVersion) {
    throw FsceneVersionException(
      'Document is version $version; expected $currentFsceneVersion '
      '(run migrateFscene first)',
    );
  }

  final required =
      (json['featuresRequired'] as List?)?.cast<String>() ?? const <String>[];
  for (final feature in required) {
    if (!supportedFeatures.contains(feature)) {
      throw FsceneUnsupportedFeatureException(feature);
    }
  }

  final documentId = DocumentId.parse(json['documentId'] as String);

  final nodes = _decodeIdMap(json['nodes'], _decodeNode);
  final resources = _decodeIdMap(json['resources'], _decodeResource);
  final skins = _decodeIdMap(json['skins'], _decodeSkin);
  final payloads = _decodeIdMap(json['payloads'], _decodePayload);
  final roots = [
    for (final id in (json['roots'] as List? ?? const []))
      LocalId.parse(id as String),
  ];

  // Mint future ids with a fresh session that avoids every session already
  // present in the document, so new edits cannot collide with loaded ids.
  final views = [
    for (final view in (json['views'] as List? ?? const []))
      _decodeView(Map<String, dynamic>.from(view as Map)),
  ];

  final usedSessions = <int>{};
  void collect(LocalId id) => usedSessions.add(id.session);
  nodes.keys.forEach(collect);
  resources.keys.forEach(collect);
  skins.keys.forEach(collect);
  payloads.keys.forEach(collect);
  for (final view in views) {
    collect(view.cameraNode);
    if (view.target != null) collect(view.target!);
  }

  final doc = SceneDocument(
    documentId: documentId,
    allocator: IdAllocator(excludedSessions: usedSessions),
    stage: _decodeStage(json['stage'] as Map<String, dynamic>),
  );
  doc.unknown.addAll(_rest(json, _documentKeys));
  doc.formatVersion = version;
  doc.generator = json['generator'] as String?;
  doc.payloadSource = json['payloadSource'] as String?;
  doc.featuresUsed.addAll(
    (json['featuresUsed'] as List?)?.cast<String>() ?? const [],
  );
  doc.featuresRequired.addAll(required);
  doc.nodes.addAll(nodes);
  doc.roots.addAll(roots);
  doc.resources.addAll(resources);
  doc.skins.addAll(skins);
  doc.payloads.addAll(payloads);
  doc.views.addAll(views);
  if (json['editor'] case final Map editorJson) {
    EditorCameraSpec? camera;
    if (editorJson['camera'] case final Map cameraJson) {
      final target = cameraJson['target'] as List? ?? const [0, 0, 0];
      camera = EditorCameraSpec(
        azimuth: (cameraJson['azimuth'] as num? ?? 0).toDouble(),
        elevation: (cameraJson['elevation'] as num? ?? 0).toDouble(),
        radius: (cameraJson['radius'] as num? ?? 1).toDouble(),
        target: Vector3(
          (target[0] as num).toDouble(),
          (target[1] as num).toDouble(),
          (target[2] as num).toDouble(),
        ),
        orthographic: cameraJson['orthographic'] as bool? ?? false,
        unknown: _rest(Map<String, dynamic>.from(cameraJson), const {
          'azimuth',
          'elevation',
          'radius',
          'target',
          'orthographic',
        }),
      );
    }
    // Selection ids referencing nodes no longer in the document are dropped.
    final selection = [
      for (final id in (editorJson['selection'] as List? ?? const []))
        LocalId.parse(id as String),
    ].where(nodes.containsKey).toList();
    doc.editor = EditorStateSpec(
      camera: camera,
      selection: selection,
      unknown: _rest(Map<String, dynamic>.from(editorJson), const {
        'camera',
        'selection',
      }),
    );
  }
  return doc;
}

RenderViewSpec _decodeView(Map<String, dynamic> json) => RenderViewSpec(
  unknown: _rest(json, const {
    'camera',
    'target',
    'layerMask',
    'order',
    'antiAliasing',
    'renderScale',
    'filterQuality',
  }),
  cameraNode: LocalId.parse(json['camera'] as String),
  target: json['target'] != null
      ? LocalId.parse(json['target'] as String)
      : null,
  layerMask: json['layerMask'] as int? ?? 0xFFFFFFFF,
  order: json['order'] as int? ?? 0,
  antiAliasingMode: json['antiAliasing'] as String?,
  renderScale: json['renderScale'] != null ? _d(json['renderScale']) : null,
  filterQuality: json['filterQuality'] as String?,
);

Map<LocalId, V> _decodeIdMap<V>(
  Object? json,
  V Function(LocalId id, Map<String, dynamic> value) decode,
) {
  if (json == null) return {};
  final out = <LocalId, V>{};
  for (final e in (json as Map).entries) {
    final id = LocalId.parse(e.key as String);
    out[id] = decode(id, Map<String, dynamic>.from(e.value as Map));
  }
  return out;
}

const Set<String> _nodeKeys = {
  'name',
  'transform',
  'children',
  'components',
  'layers',
  'skin',
  'instance',
  'visible',
  'shadowCasting',
  'receivesShadows',
  'renderOrder',
};

NodeSpec _decodeNode(LocalId id, Map<String, dynamic> json) => NodeSpec(
  unknown: _rest(json, _nodeKeys),
  id: id,
  name: json['name'] as String? ?? '',
  transform: _decodeTransform(json['transform'] as Map<String, dynamic>),
  children: [
    for (final c in (json['children'] as List? ?? const []))
      LocalId.parse(c as String),
  ],
  components: [
    for (final c in (json['components'] as List? ?? const []))
      _decodeComponent(Map<String, dynamic>.from(c as Map)),
  ],
  layers: json['layers'] as int? ?? 1,
  skin: json['skin'] != null ? LocalId.parse(json['skin'] as String) : null,
  instance: json['instance'] != null
      ? _decodeInstance(Map<String, dynamic>.from(json['instance'] as Map))
      : null,
  visible: json['visible'] as bool? ?? true,
  shadowCastingMode: json['shadowCasting'] as String? ?? 'on',
  receivesShadows: json['receivesShadows'] as bool? ?? true,
  renderOrder: (json['renderOrder'] as num? ?? 0).toDouble(),
);

TransformSpec _decodeTransform(Map<String, dynamic> json) {
  final matrix = json['matrix'];
  if (matrix != null) {
    return MatrixTransform(
      Matrix4.fromList([for (final e in matrix as List) _d(e)]),
      unknown: _rest(json, const {'matrix'}),
    );
  }
  final trs = json['trs'] as Map<String, dynamic>;
  final t = trs['t'] as List;
  final r = trs['r'] as List;
  final s = trs['s'] as List;
  return TrsTransform(
    translation: Vector3(_d(t[0]), _d(t[1]), _d(t[2])),
    rotation: Quaternion(_d(r[0]), _d(r[1]), _d(r[2]), _d(r[3])),
    scale: Vector3(_d(s[0]), _d(s[1]), _d(s[2])),
    unknown: _rest(json, const {'trs'}),
  );
}

ComponentSpec _decodeComponent(Map<String, dynamic> json) => ComponentSpec(
  json['type'] as String,
  properties: _decodeProperties(json['properties']),
  unknown: _rest(json, const {'type', 'properties'}),
);

Map<String, PropertyValue> _decodeProperties(Object? json) => {
  if (json != null)
    for (final e in (json as Map).entries)
      e.key as String: decodePropertyValue(e.value),
};

PrefabInstanceSpec _decodeInstance(Map<String, dynamic> json) =>
    PrefabInstanceSpec(
      source: AssetRef(json['source'] as String),
      load: json['load'] == 'lazy' ? LoadPolicy.lazy : LoadPolicy.eager,
      overrides: [
        for (final o in (json['overrides'] as List? ?? const []))
          _decodeOverride(Map<String, dynamic>.from(o as Map)),
      ],
      attachments: [
        for (final e in (json['attachments'] as List? ?? const []))
          _decodeAttachment(Map<String, dynamic>.from(e as Map)),
      ],
      removedNodes: [
        for (final id in (json['removedNodes'] as List? ?? const []))
          LocalId.parse(id as String),
      ],
      addedComponents: [
        for (final c in (json['addedComponents'] as List? ?? const []))
          _decodeComponent(Map<String, dynamic>.from(c as Map)),
      ],
      removedComponentTypes:
          (json['removedComponentTypes'] as List?)?.cast<String>() ?? const [],
      memberComponents: [
        for (final mc in (json['memberComponents'] as List? ?? const []))
          MemberComponent(
            member: LocalId.parse((mc as Map)['member'] as String),
            component: _decodeComponent(
              Map<String, dynamic>.from(mc['component'] as Map),
            ),
            unknown: _rest(Map<String, dynamic>.from(mc), const {
              'member',
              'component',
            }),
          ),
      ],
      unknown: _rest(json, const {
        'source',
        'load',
        'overrides',
        'attachments',
        'removedNodes',
        'addedComponents',
        'removedComponentTypes',
        'memberComponents',
      }),
    );

Attachment _decodeAttachment(Map<String, dynamic> json) => Attachment(
  LocalId.parse(json['node'] as String),
  parent: json['parent'] == null
      ? null
      : LocalId.parse(json['parent'] as String),
  unknown: _rest(json, const {'node', 'parent'}),
);

PropertyOverride _decodeOverride(Map<String, dynamic> json) => PropertyOverride(
  target: LocalId.parse(json['target'] as String),
  path: json['path'] as String,
  value: decodePropertyValue(json['value']),
  unknown: _rest(json, const {'target', 'path', 'value'}),
);

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};

Vector3 _effectVec(Object? value, Vector3 fallback) {
  if (value is! List || value.length < 3) return fallback;
  return Vector3(_d(value[0]), _d(value[1]), _d(value[2]));
}

/// The keys each effects group is known to carry, so anything else in a
/// group rides along untouched.
const Map<String, Set<String>> _effectGroupKeys = {
  'ambientOcclusion': {
    'bentNormals',
    'bias',
    'depthMipChain',
    'detail',
    'directLightAffect',
    'enabled',
    'halfResolution',
    'horizonAngle',
    'indirectLight',
    'intensity',
    'method',
    'multiBounce',
    'power',
    'radius',
    'sampleCount',
    'sliceCount',
    'specularMode',
    'stepsPerSlice',
    'thickness',
    'thicknessHeuristic',
    'visibilityBitmask',
  },
  'autoExposure': {
    'compensation',
    'enabled',
    'maxEv',
    'minEv',
    'speedDown',
    'speedUp',
    'strength',
  },
  'bloom': {'enabled', 'intensity', 'scatter', 'threshold'},
  'chromaticAberration': {'enabled', 'intensity'},
  'colorGrading': {
    'brightness',
    'contrast',
    'enabled',
    'gain',
    'gamma',
    'lift',
    'lut',
    'lutBlend',
    'saturation',
    'temperature',
    'tint',
  },
  'depthOfField': {
    'bladeCount',
    'bladeCurvature',
    'bladeRotation',
    'blurScale',
    'enabled',
    'fStop',
    'focalLength',
    'focusDistance',
    'maxBackgroundBlur',
    'maxForegroundBlur',
    'quality',
    'sensorHeight',
  },
  'filmGrain': {'enabled', 'intensity'},
  'fog': {
    'color',
    'cutoffDistance',
    'density',
    'enabled',
    'end',
    'height',
    'heightFalloff',
    'maxOpacity',
    'mode',
    'skyColorInfluence',
    'start',
    'sunInScatter',
    'sunInScatterExponent',
  },
  'globalIllumination': {
    'bakeOnly',
    'emissiveBoost',
    'enabled',
    'extents',
    'fireflyClamp',
    'hysteresis',
    'injectionResolution',
    'intensity',
    'probeUpdateBudget',
    'resolution',
    'shadowBias',
    'updateWhenIdleOnly',
    'visibility',
    'visibilityBias',
    'volumeMode',
  },
  'godRays': {
    'anisotropy',
    'color',
    'density',
    'enabled',
    'intensity',
    'jitter',
    'maxDistance',
    'stepCount',
  },
  'lensFlare': {
    'chromaticAberration',
    'enabled',
    'ghostCount',
    'ghostSpacing',
    'haloIntensity',
    'haloRadius',
    'intensity',
  },
  'screenSpaceReflections': {
    'blur',
    'distanceFadeStart',
    'enabled',
    'intensity',
    'maxDistance',
    'maxSteps',
    'relativeThickness',
    'resolutionScale',
    'stride',
    'thickness',
  },
  'smaa': {
    'cornerRounding',
    'maxDiagonalSearchSteps',
    'maxSearchSteps',
    'threshold',
  },
  'temporalAntiAliasing': {
    'enabled',
    'jitterScale',
    'jitterSequenceLength',
    'minimumCurrentWeight',
    'objectMotion',
    'sharpness',
    'skinnedMotion',
    'varianceGamma',
  },
  'vignette': {'enabled', 'intensity', 'radius', 'smoothness'},
};

EnvironmentEffectsSpec _decodeEnvironmentEffects(Object? value) {
  final effects = _map(value);
  final unknownInGroups = <String, Map<String, Object?>>{};
  for (final entry in _effectGroupKeys.entries) {
    final group = effects[entry.key];
    if (group is! Map) continue;
    final rest = _rest(Map<String, dynamic>.from(group), entry.value);
    if (rest.isNotEmpty) unknownInGroups[entry.key] = rest;
  }
  final unknownGroups = _rest(effects, _effectGroupKeys.keys.toSet());
  final cg = _map(effects['colorGrading']);
  final bloom = _map(effects['bloom']);
  final lensFlare = _map(effects['lensFlare']);
  final vignette = _map(effects['vignette']);
  final ca = _map(effects['chromaticAberration']);
  final grain = _map(effects['filmGrain']);
  final ao = _map(effects['ambientOcclusion']);
  final ssr = _map(effects['screenSpaceReflections']);
  final gi = _map(effects['globalIllumination']);
  final taa = _map(effects['temporalAntiAliasing']);
  final smaa = _map(effects['smaa']);
  final fog = _map(effects['fog']);
  final rays = _map(effects['godRays']);
  final dof = _map(effects['depthOfField']);
  final auto = _map(effects['autoExposure']);
  return EnvironmentEffectsSpec(
    colorGradingEnabled: cg['enabled'] as bool? ?? false,
    brightness: _d(cg['brightness'] ?? 1.0),
    contrast: _d(cg['contrast'] ?? 1.0),
    saturation: _d(cg['saturation'] ?? 1.0),
    temperature: _d(cg['temperature'] ?? 0.0),
    tint: _d(cg['tint'] ?? 0.0),
    lift: _effectVec(cg['lift'], Vector3.zero()),
    gamma: _effectVec(cg['gamma'], Vector3.all(1.0)),
    gain: _effectVec(cg['gain'], Vector3.all(1.0)),
    colorGradingLut: cg['lut'] is String ? AssetRef(cg['lut'] as String) : null,
    colorGradingLutBlend: _d(cg['lutBlend'] ?? 1.0),
    bloomEnabled: bloom['enabled'] as bool? ?? false,
    bloomThreshold: _d(bloom['threshold'] ?? 1.0),
    bloomIntensity: _d(bloom['intensity'] ?? 0.15),
    bloomScatter: _d(bloom['scatter'] ?? 0.7),
    lensFlareEnabled: lensFlare['enabled'] as bool? ?? false,
    lensFlareIntensity: _d(lensFlare['intensity'] ?? 1.0),
    lensFlareGhostCount: (lensFlare['ghostCount'] as num? ?? 4).toInt(),
    lensFlareGhostSpacing: _d(lensFlare['ghostSpacing'] ?? 0.3),
    lensFlareHaloRadius: _d(lensFlare['haloRadius'] ?? 0.35),
    lensFlareHaloIntensity: _d(lensFlare['haloIntensity'] ?? 1.0),
    lensFlareChromaticAberration: _d(lensFlare['chromaticAberration'] ?? 0.005),
    vignetteEnabled: vignette['enabled'] as bool? ?? false,
    vignetteIntensity: _d(vignette['intensity'] ?? 0.5),
    vignetteRadius: _d(vignette['radius'] ?? 0.75),
    vignetteSmoothness: _d(vignette['smoothness'] ?? 0.5),
    chromaticAberrationEnabled: ca['enabled'] as bool? ?? false,
    chromaticAberrationIntensity: _d(ca['intensity'] ?? 0.2),
    filmGrainEnabled: grain['enabled'] as bool? ?? false,
    filmGrainIntensity: _d(grain['intensity'] ?? 0.3),
    ambientOcclusionEnabled: ao['enabled'] as bool? ?? false,
    ambientOcclusionMethod: ao['method'] as String? ?? 'obscurance',
    ambientOcclusionRadius: _d(ao['radius'] ?? 0.33),
    ambientOcclusionIntensity: _d(ao['intensity'] ?? 1.0),
    ambientOcclusionBias: _d(ao['bias'] ?? 0.07),
    ambientOcclusionPower: _d(ao['power'] ?? 1.5),
    ambientOcclusionDetail: _d(ao['detail'] ?? 0.5),
    ambientOcclusionHorizonAngle: _d(ao['horizonAngle'] ?? 0.06),
    ambientOcclusionDirectLightAffect: _d(ao['directLightAffect'] ?? 0.0),
    ambientOcclusionMultiBounce: _d(ao['multiBounce'] ?? 0.0),
    ambientOcclusionSampleCount: (ao['sampleCount'] as num?)?.toInt() ?? 16,
    ambientOcclusionSliceCount: (ao['sliceCount'] as num?)?.toInt() ?? 3,
    ambientOcclusionStepsPerSlice: (ao['stepsPerSlice'] as num?)?.toInt() ?? 3,
    ambientOcclusionVisibilityBitmask:
        ao['visibilityBitmask'] as bool? ?? false,
    ambientOcclusionThickness: _d(ao['thickness'] ?? 0.5),
    ambientOcclusionThicknessHeuristic: _d(ao['thicknessHeuristic'] ?? 0.004),
    ambientOcclusionBentNormals: ao['bentNormals'] as bool? ?? false,
    ambientOcclusionIndirectLight: _d(ao['indirectLight'] ?? 0.0),
    ambientOcclusionHalfResolution: ao['halfResolution'] as bool? ?? true,
    ambientOcclusionDepthMipChain: ao['depthMipChain'] as bool? ?? false,
    ambientOcclusionSpecularMode: ao['specularMode'] as String? ?? 'none',
    globalIlluminationEnabled: gi['enabled'] as bool? ?? false,
    globalIlluminationVolumeMode: gi['volumeMode'] as String? ?? 'followCamera',
    globalIlluminationResolution: _effectVec(
      gi['resolution'],
      Vector3(16, 8, 16),
    ),
    globalIlluminationExtents: _effectVec(gi['extents'], Vector3(20, 10, 20)),
    globalIlluminationIntensity: _d(gi['intensity'] ?? 1.0),
    globalIlluminationHysteresis: _d(gi['hysteresis'] ?? 0.95),
    globalIlluminationShadowBias: _d(gi['shadowBias'] ?? 0.3),
    globalIlluminationVisibility: _d(gi['visibility'] ?? 0.7),
    globalIlluminationVisibilityBias: _d(gi['visibilityBias'] ?? 0.08),
    globalIlluminationProbeUpdateBudget:
        (gi['probeUpdateBudget'] as num?)?.toInt() ?? 0,
    globalIlluminationInjectionResolution:
        gi['injectionResolution'] as String? ?? 'eighth',
    globalIlluminationFireflyClamp: _d(gi['fireflyClamp'] ?? 8.0),
    globalIlluminationEmissiveBoost: _d(gi['emissiveBoost'] ?? 1.0),
    globalIlluminationUpdateWhenIdleOnly:
        gi['updateWhenIdleOnly'] as bool? ?? false,
    globalIlluminationBakeOnly: gi['bakeOnly'] as bool? ?? false,
    temporalAntiAliasingEnabled: taa['enabled'] as bool? ?? false,
    temporalAntiAliasingMinimumCurrentWeight: _d(
      taa['minimumCurrentWeight'] ?? 0.15,
    ),
    temporalAntiAliasingVarianceGamma: _d(taa['varianceGamma'] ?? 1.2),
    temporalAntiAliasingSharpness: _d(taa['sharpness'] ?? 0.15),
    temporalAntiAliasingJitterSequenceLength:
        (taa['jitterSequenceLength'] as num?)?.toInt() ?? 11,
    temporalAntiAliasingJitterScale: _d(taa['jitterScale'] ?? 0.46),
    temporalAntiAliasingObjectMotion: taa['objectMotion'] as bool? ?? false,
    temporalAntiAliasingSkinnedMotion: taa['skinnedMotion'] as bool? ?? false,
    smaaThreshold: _d(smaa['threshold'] ?? 0.1),
    smaaMaxSearchSteps: (smaa['maxSearchSteps'] as num?)?.toInt() ?? 16,
    smaaMaxDiagonalSearchSteps:
        (smaa['maxDiagonalSearchSteps'] as num?)?.toInt() ?? 8,
    smaaCornerRounding: _d(smaa['cornerRounding'] ?? 25.0),
    screenSpaceReflectionsEnabled: ssr['enabled'] as bool? ?? false,
    screenSpaceReflectionsIntensity: _d(ssr['intensity'] ?? 1.0),
    screenSpaceReflectionsMaxDistance: _d(ssr['maxDistance'] ?? 24.4),
    screenSpaceReflectionsThickness: _d(ssr['thickness'] ?? 0.46),
    screenSpaceReflectionsRelativeThickness: _d(
      ssr['relativeThickness'] ?? 0.02,
    ),
    screenSpaceReflectionsStride: _d(ssr['stride'] ?? 9.0),
    screenSpaceReflectionsMaxSteps: (ssr['maxSteps'] as num?)?.toInt() ?? 90,
    screenSpaceReflectionsBlur: _d(ssr['blur'] ?? 0.3),
    screenSpaceReflectionsDistanceFadeStart: _d(
      ssr['distanceFadeStart'] ?? 0.0,
    ),
    screenSpaceReflectionsResolutionScale: _d(ssr['resolutionScale'] ?? 1.0),
    fogEnabled: fog['enabled'] as bool? ?? false,
    fogMode: fog['mode'] as String? ?? 'exponential',
    fogColor: _effectVec(fog['color'], Vector3(0.6, 0.7, 0.8)),
    fogSkyColorInfluence: _d(fog['skyColorInfluence'] ?? 0.0),
    fogDensity: _d(fog['density'] ?? 0.02),
    fogStart: _d(fog['start'] ?? 0.0),
    fogEnd: _d(fog['end'] ?? 200.0),
    fogMaxOpacity: _d(fog['maxOpacity'] ?? 1.0),
    fogCutoffDistance: _d(fog['cutoffDistance'] ?? 0.0),
    fogHeight: _d(fog['height'] ?? 0.0),
    fogHeightFalloff: _d(fog['heightFalloff'] ?? 0.0),
    fogSunInScatter: _d(fog['sunInScatter'] ?? 0.0),
    fogSunInScatterExponent: _d(fog['sunInScatterExponent'] ?? 8.0),
    godRaysEnabled: rays['enabled'] as bool? ?? false,
    godRaysIntensity: _d(rays['intensity'] ?? 1.0),
    godRaysDensity: _d(rays['density'] ?? 0.5),
    godRaysAnisotropy: _d(rays['anisotropy'] ?? 0.7),
    godRaysStepCount: (rays['stepCount'] as num?)?.toInt() ?? 24,
    godRaysMaxDistance: _d(rays['maxDistance'] ?? 200.0),
    godRaysJitter: _d(rays['jitter'] ?? 1.0),
    godRaysColor: _effectVec(rays['color'], Vector3.all(1.0)),
    depthOfFieldEnabled: dof['enabled'] as bool? ?? false,
    depthOfFieldFocusDistance: _d(dof['focusDistance'] ?? 10.0),
    depthOfFieldFStop: _d(dof['fStop'] ?? 2.8),
    depthOfFieldFocalLength: _d(dof['focalLength'] ?? 0.0),
    depthOfFieldSensorHeight: _d(dof['sensorHeight'] ?? 0.024),
    depthOfFieldBlurScale: _d(dof['blurScale'] ?? 1.0),
    depthOfFieldMaxForegroundBlur: _d(dof['maxForegroundBlur'] ?? 24.0),
    depthOfFieldMaxBackgroundBlur: _d(dof['maxBackgroundBlur'] ?? 32.0),
    depthOfFieldBladeCount: (dof['bladeCount'] as num?)?.toInt() ?? 0,
    depthOfFieldBladeRotation: _d(dof['bladeRotation'] ?? 0.0),
    depthOfFieldBladeCurvature: _d(dof['bladeCurvature'] ?? 0.0),
    depthOfFieldQuality: dof['quality'] as String? ?? 'medium',
    autoExposureEnabled: auto['enabled'] as bool? ?? false,
    autoExposureStrength: _d(auto['strength'] ?? 0.55),
    autoExposureCompensation: _d(auto['compensation'] ?? 0.0),
    autoExposureMinEv: _d(auto['minEv'] ?? -4.0),
    autoExposureMaxEv: _d(auto['maxEv'] ?? 4.0),
    autoExposureSpeedUp: _d(auto['speedUp'] ?? 3.0),
    autoExposureSpeedDown: _d(auto['speedDown'] ?? 1.0),
    unknown: unknownGroups,
    unknownInGroups: unknownInGroups,
  );
}

const Set<String> _geometryKeys = {
  'kind',
  'vertices',
  'indices',
  'procedural',
  'bounds',
  'topology',
  'morphTargets',
  'legacyWinding',
  'legacyLeftHanded',
};

const Set<String> _textureKeys = {'kind', 'payload', 'ref', 'content'};

const Set<String> _renderTextureKeys = {
  'kind',
  'width',
  'height',
  'update',
  'intervalMilliseconds',
  'filter',
  'wrap',
};

const Set<String> _materialKeys = {'kind', 'type', 'name', 'ref', 'properties'};

const Set<String> _environmentKeys = {
  'kind',
  'name',
  'environment',
  'environmentIntensity',
  'exposure',
  'toneMapping',
  'agxWhite',
  'agxContrast',
  'environmentRotationY',
  'environmentMirrorZ',
  'radianceCubeSize',
  'skybox',
  'skyEnvironment',
  'effects',
};

// Set by the engine's switch that leaves every component but a model's out
// of a build (`--dart-define=flutter_scene.component_codecs=core`).
const bool _modelDocumentsOnly =
    String.fromEnvironment('flutter_scene.component_codecs') == 'core';

ResourceSpec _decodeResource(LocalId id, Map<String, dynamic> json) {
  final kind = json['kind'] as String;
  switch (kind) {
    case 'geometry':
      return GeometryResource(
        id,
        vertices: json['vertices'] != null
            ? LocalId.parse(json['vertices'] as String)
            : null,
        indices: json['indices'] != null
            ? LocalId.parse(json['indices'] as String)
            : null,
        procedural: json['procedural'] != null
            ? _decodeProcedural(
                Map<String, dynamic>.from(json['procedural'] as Map),
              )
            : null,
        bounds: _decodeBounds(json['bounds']),
        topology: json['topology'] as String? ?? 'triangle',
        morphTargets: _decodeMorphTargets(json['morphTargets']),
        legacyWinding: json['legacyWinding'] == true,
        legacyLeftHanded: json['legacyLeftHanded'] == true,
        unknown: _rest(json, _geometryKeys),
      );
    case 'texture':
      return TextureResource(
        id,
        payload: json['payload'] != null
            ? LocalId.parse(json['payload'] as String)
            : null,
        asset: json['ref'] != null ? AssetRef(json['ref'] as String) : null,
        content: json['content'] as String? ?? 'color',
        unknown: _rest(json, _textureKeys),
      );
    case 'renderTexture':
      return RenderTextureResource(
        id,
        width: json['width'] as int,
        height: json['height'] as int,
        update: json['update'] as String? ?? 'everyFrame',
        intervalMilliseconds: json['intervalMilliseconds'] as int?,
        filter: json['filter'] as String? ?? 'linear',
        wrap: json['wrap'] as String? ?? 'clampToEdge',
        unknown: _rest(json, _renderTextureKeys),
      );
    case 'material':
      return MaterialResource(
        id,
        type: json['type'] as String,
        name: json['name'] as String? ?? '',
        asset: json['ref'] != null ? AssetRef(json['ref'] as String) : null,
        properties: _decodeProperties(json['properties']),
        unknown: _rest(json, _materialKeys),
      );
    case 'animationClip':
      return _decodeAnimationClip(id, json);
    case 'stateMachine':
      return _decodeStateMachine(id, json);
    case 'sequence':
      // A build that reads only what a model needs has nothing that plays
      // a sequence, so it keeps one whole and unread.
      if (_modelDocumentsOnly) {
        return SequenceResource(
          id,
          name: json['name'] as String? ?? '',
          unknown: _rest(json, const {'kind', 'name'}),
        );
      }
      return decodeSequence(id, json);
    case 'boneMap':
      return BoneMapResource(
        id,
        name: json['name'] as String? ?? '',
        entries: {
          for (final e in ((json['entries'] as Map?) ?? const {}).entries)
            e.key as String: e.value as String,
        },
        unknown: _rest(json, const {'kind', 'name', 'entries'}),
      );
    case 'environment':
      return EnvironmentResource(
        id,
        name: json['name'] as String? ?? '',
        environment: _decodeEnvironment(json['environment']),
        environmentIntensity: _d(json['environmentIntensity'] ?? 1.0),
        exposure: _d(json['exposure'] ?? 1.0),
        toneMapping: json['toneMapping'] as String? ?? 'pbrNeutral',
        agxWhite: _d(json['agxWhite'] ?? 16.29),
        agxContrast: _d(json['agxContrast'] ?? 1.25),
        environmentRotationY: _d(json['environmentRotationY'] ?? 0.0),
        environmentMirrorZ: json['environmentMirrorZ'] == true,
        radianceCubeSize: (json['radianceCubeSize'] as num?)?.toInt(),
        skybox: _decodeSkybox(json['skybox']),
        skyEnvironment: _decodeSkyEnvironment(json['skyEnvironment']),
        effects: _decodeEnvironmentEffects(json['effects']),
        overridesEffects: json.containsKey('effects'),
        unknown: _rest(json, _environmentKeys),
      );
    default:
      throw FsceneFormatException('Unknown resource kind: $kind');
  }
}

Map<String, dynamic> _encodeProcedural(ProceduralGeometry p) => switch (p) {
  CuboidGeometrySpec(:final extents, :final debugColors) => {
    'shape': 'cuboid',
    'extents': [extents.x, extents.y, extents.z],
    if (debugColors) 'debugColors': true,
    ...p.unknown,
  },
  PlaneGeometrySpec(
    :final width,
    :final depth,
    :final segmentsX,
    :final segmentsZ,
  ) =>
    {
      'shape': 'plane',
      'width': width,
      'depth': depth,
      'segmentsX': segmentsX,
      'segmentsZ': segmentsZ,
      ...p.unknown,
    },
  SphereGeometrySpec(:final radius, :final segments, :final rings) => {
    'shape': 'sphere',
    'radius': radius,
    'segments': segments,
    'rings': rings,
    ...p.unknown,
  },
  TorusGeometrySpec(
    :final radius,
    :final tubeRadius,
    :final radialSegments,
    :final tubularSegments,
  ) =>
    {
      'shape': 'torus',
      'radius': radius,
      'tubeRadius': tubeRadius,
      'radialSegments': radialSegments,
      'tubularSegments': tubularSegments,
      ...p.unknown,
    },
  IcosphereGeometrySpec(:final radius, :final subdivisions) => {
    'shape': 'icosphere',
    'radius': radius,
    'subdivisions': subdivisions,
    ...p.unknown,
  },
};

ProceduralGeometry _decodeProcedural(Map<String, dynamic> json) {
  final shape = json['shape'] as String;
  switch (shape) {
    case 'cuboid':
      final e = json['extents'] as List;
      return CuboidGeometrySpec(
        extents: Vector3(_d(e[0]), _d(e[1]), _d(e[2])),
        debugColors: json['debugColors'] as bool? ?? false,
        unknown: _rest(json, const {'shape', 'extents', 'debugColors'}),
      );
    case 'plane':
      return PlaneGeometrySpec(
        width: _d(json['width'] ?? 1.0),
        depth: _d(json['depth'] ?? 1.0),
        segmentsX: json['segmentsX'] as int? ?? 1,
        segmentsZ: json['segmentsZ'] as int? ?? 1,
        unknown: _rest(json, const {
          'shape',
          'width',
          'depth',
          'segmentsX',
          'segmentsZ',
        }),
      );
    case 'sphere':
      return SphereGeometrySpec(
        radius: _d(json['radius'] ?? 0.5),
        segments: json['segments'] as int? ?? 32,
        rings: json['rings'] as int? ?? 16,
        unknown: _rest(json, const {'shape', 'radius', 'segments', 'rings'}),
      );
    case 'torus':
      return TorusGeometrySpec(
        radius: _d(json['radius'] ?? 0.5),
        tubeRadius: _d(json['tubeRadius'] ?? 0.15),
        radialSegments: json['radialSegments'] as int? ?? 32,
        tubularSegments: json['tubularSegments'] as int? ?? 16,
        unknown: _rest(json, const {
          'shape',
          'radius',
          'tubeRadius',
          'radialSegments',
          'tubularSegments',
        }),
      );
    case 'icosphere':
      return IcosphereGeometrySpec(
        radius: _d(json['radius'] ?? 0.5),
        subdivisions: json['subdivisions'] as int? ?? 2,
        unknown: _rest(json, const {'shape', 'radius', 'subdivisions'}),
      );
    default:
      throw FsceneFormatException('Unknown procedural geometry shape: $shape');
  }
}

BoundsSpec? _decodeBounds(Object? json) {
  if (json == null) return null;
  final m = json as Map;
  final min = m['min'] as List;
  final max = m['max'] as List;
  return BoundsSpec(
    min: Vector3(_d(min[0]), _d(min[1]), _d(min[2])),
    max: Vector3(_d(max[0]), _d(max[1]), _d(max[2])),
    unknown: _rest(Map<String, dynamic>.from(m), const {'min', 'max'}),
  );
}

MorphTargetsSpec? _decodeMorphTargets(Object? json) {
  if (json == null) return null;
  final m = json as Map;
  return MorphTargetsSpec(
    deltas: LocalId.parse(m['deltas'] as String),
    targetCount: m['targetCount'] as int,
    hasNormalDeltas: m['normals'] as bool? ?? false,
    hasTangentDeltas: m['tangents'] as bool? ?? false,
    targetNames: [
      for (final name in (m['names'] as List? ?? const [])) name as String,
    ],
    defaultWeights: [
      for (final weight in (m['weights'] as List? ?? const []))
        _d(weight as num),
    ],
    unknown: _rest(Map<String, dynamic>.from(m), const {
      'deltas',
      'targetCount',
      'normals',
      'tangents',
      'names',
      'weights',
    }),
  );
}

SkinSpec _decodeSkin(LocalId id, Map<String, dynamic> json) => SkinSpec(
  id,
  unknown: _rest(json, const {
    'joints',
    'inverseBindMatrices',
    'skeleton',
    'legacyLeftHanded',
  }),
  joints: [
    for (final j in (json['joints'] as List? ?? const []))
      LocalId.parse(j as String),
  ],
  inverseBindMatrices: LocalId.parse(json['inverseBindMatrices'] as String),
  skeleton: json['skeleton'] != null
      ? LocalId.parse(json['skeleton'] as String)
      : null,
  legacyLeftHanded: json['legacyLeftHanded'] == true,
);

AnimationClipResource _decodeAnimationClip(
  LocalId id,
  Map<String, dynamic> json,
) => AnimationClipResource(
  id,
  name: json['name'] as String? ?? '',
  frameRate: _decodeFrameRate(json['frameRate']),
  duration: json['duration'] != null ? _frame(json['duration']) : null,
  loop: json['loop'] != null
      ? AnimationLoopMode.values.byName(json['loop'] as String)
      : AnimationLoopMode.loop,
  tracks: [
    for (final t in (json['tracks'] as List? ?? const []))
      _decodeTrack(Map<String, dynamic>.from(t as Map)),
  ],
  events: [
    for (final e in (json['events'] as List? ?? const []))
      AnimationEventKey(
        _frame((e as Map)['f']),
        e['name'] as String,
        payload: e['payload'] as String?,
        unknown: _restOf(e, const {'f', 'name', 'payload'}),
      ),
  ],
  unknown: _rest(json, const {
    'kind',
    'name',
    'frameRate',
    'duration',
    'loop',
    'tracks',
    'events',
  }),
);

AnimationTrackSpec _decodeTrack(Map<String, dynamic> json) {
  final data = Map<String, dynamic>.from(json['data'] as Map);
  return AnimationTrackSpec(
    target: json['target'] != null
        ? LocalId.parse(json['target'] as String)
        : null,
    targetPath: json['path'] as String? ?? '',
    property: json['property'] as String,
    muted: json['muted'] == true,
    locked: json['locked'] == true,
    unknown: _rest(json, const {
      'target',
      'path',
      'property',
      'muted',
      'locked',
      'data',
    }),
    data: switch (data['kind'] as String) {
      'sampled' => SampledTrackData(
        timeline: LocalId.parse(data['timeline'] as String),
        keyframes: LocalId.parse(data['keyframes'] as String),
        interpolation: _decodeInterpolation(data['interpolation']),
        inTangents: _decodeOptionalId(data['inTangents']),
        outTangents: _decodeOptionalId(data['outTangents']),
        legacyLeftHanded: data['legacyLeftHanded'] == true,
        unknown: _rest(data, const {
          'kind',
          'timeline',
          'keyframes',
          'interpolation',
          'inTangents',
          'outTangents',
          'legacyLeftHanded',
        }),
      ),
      'keyframed' => KeyframedTrackData(
        lanes: [
          for (final lane in (data['lanes'] as List? ?? const []))
            _decodeLane(Map<String, dynamic>.from(lane as Map)),
        ],
        unknown: _rest(data, const {'kind', 'lanes'}),
      ),
      final kind => throw FsceneFormatException(
        'Unknown animation track data kind: $kind',
      ),
    },
  );
}

AnimationKeyInterp _decodeInterp(Object? json) => switch (json) {
  null || 'auto' => AnimationKeyInterp.autoClamped,
  'linear' => AnimationKeyInterp.linear,
  'constant' => AnimationKeyInterp.constant,
  'bezier' => AnimationKeyInterp.bezier,
  _ => throw FsceneFormatException('Unknown key interpolation: $json'),
};

KeyTangent? _decodeTangent(Object? json) {
  if (json == null) return null;
  final pair = json as List;
  return KeyTangent(_d(pair[0]), _d(pair[1]));
}

const _curveKeyKeys = {'f', 'v', 'q', 'i', 'tin', 'tout'};

AnimationCurveLane _decodeLane(Map<String, dynamic> json) {
  final keys = json['keys'] as List? ?? const [];
  final unknown = _rest(json, const {'kind', 'lane', 'keys'});
  switch (json['kind'] as String? ?? 'scalar') {
    case 'scalar':
      return ScalarCurveLane(
        json['lane'] as String? ?? '',
        keys: [
          for (final k in keys)
            ScalarKey(
              _frame((k as Map)['f']),
              _d(k['v']),
              interp: _decodeInterp(k['i']),
              inTangent: _decodeTangent(k['tin']),
              outTangent: _decodeTangent(k['tout']),
              unknown: _restOf(k, _curveKeyKeys),
            ),
        ],
        unknown: unknown,
      );
    case 'rotation':
      return RotationCurveLane(
        keys: [
          for (final k in keys)
            RotationKey(
              _frame((k as Map)['f']),
              _quatFromList(k['q'] as List),
              interp: _decodeInterp(k['i']),
              inTangent: _decodeTangent(k['tin']),
              outTangent: _decodeTangent(k['tout']),
              unknown: _restOf(k, _curveKeyKeys),
            ),
        ],
        unknown: unknown,
      );
    case 'discrete':
      return DiscreteCurveLane(
        keys: [
          for (final k in keys)
            DiscreteKey(
              _frame((k as Map)['f']),
              decodePropertyValue(k['v']),
              unknown: _restOf(k, _curveKeyKeys),
            ),
        ],
        unknown: unknown,
      );
    case final kind:
      throw FsceneFormatException('Unknown curve lane kind: $kind');
  }
}

LocalId? _decodeOptionalId(Object? key) =>
    key == null ? null : LocalId.parse(key as String);

// A channel's interpolation, linear when the document leaves it out.
AnimationInterpolation _decodeInterpolation(Object? name) => name == null
    ? AnimationInterpolation.linear
    : AnimationInterpolation.values.byName(name as String);

PayloadSpec _decodePayload(LocalId id, Map<String, dynamic> json) =>
    PayloadSpec(
      id,
      encoding: PayloadEncoding.values.byName(json['encoding'] as String),
      layout: json['layout'] as String?,
      format: json['format'] as String?,
      width: json['width'] as int?,
      height: json['height'] as int?,
      length: json['length'] as int?,
      unknown: _rest(json, const {
        'encoding',
        'layout',
        'format',
        'width',
        'height',
        'length',
      }),
    );

StageMetadata _decodeStage(Map<String, dynamic> json) => StageMetadata(
  unknown: _rest(json, const {
    'antiAliasing',
    'renderScale',
    'filterQuality',
    'environmentRef',
  }),
  antiAliasingMode: json['antiAliasing'] as String? ?? 'auto',
  renderScale: _d(json['renderScale'] ?? 1.0),
  filterQuality: json['filterQuality'] as String? ?? 'medium',
  environmentRef: json['environmentRef'] != null
      ? LocalId.parse(json['environmentRef'] as String)
      : null,
);

Quaternion _quatFromList(List q) =>
    Quaternion(_d(q[0]), _d(q[1]), _d(q[2]), _d(q[3]));

SkyboxSpec? _decodeSkybox(Object? json) {
  if (json == null) return null;
  final m = json as Map;
  final source = _decodeSkySource(m['source']);
  if (source == null) return null;
  return SkyboxSpec(
    source,
    intensity: _d(m['intensity'] ?? 1.0),
    unknown: _rest(Map<String, dynamic>.from(m), const {'source', 'intensity'}),
  );
}

SkyEnvironmentSpec? _decodeSkyEnvironment(Object? json) {
  if (json == null) return null;
  final m = json as Map;
  final source = _decodeSkySource(m['source']);
  if (source == null) return null;
  return SkyEnvironmentSpec(
    source,
    refresh: m['refresh'] as String? ?? 'manual',
    intervalSeconds: _d(m['intervalSeconds'] ?? 1.0),
    faceResolution: (m['faceResolution'] as num?)?.toInt() ?? 128,
    equirectWidth: (m['equirectWidth'] as num?)?.toInt() ?? 512,
    sunLight: m['sunLight'] != null
        ? _decodeSunLight(m['sunLight'] as Map)
        : (m['castShadows'] == true ? SunLightSpec() : null),
    unknown: _rest(Map<String, dynamic>.from(m), const {
      'source',
      'refresh',
      'intervalSeconds',
      'faceResolution',
      'equirectWidth',
      'sunLight',
      'castShadows',
    }),
  );
}

SunLightSpec _decodeSunLight(Map<dynamic, dynamic> m) => SunLightSpec(
  castsShadow: m['castsShadow'] as bool? ?? true,
  intensityScale: _d(m['intensityScale'] ?? 1.0),
  priority: (m['priority'] as num?)?.toInt() ?? 0,
  cacheStaticShadows: m['cacheStaticShadows'] as bool? ?? true,
  shadowSoftness: _d(m['shadowSoftness'] ?? 0.08),
  shadowMaxDistance: _d(m['shadowMaxDistance'] ?? 150.0),
  shadowCascadeCount: (m['shadowCascadeCount'] as num?)?.toInt() ?? 4,
  shadowMapResolution: (m['shadowMapResolution'] as num?)?.toInt() ?? 1024,
  shadowDepthBias: _d(m['shadowDepthBias'] ?? 0.02),
  shadowNormalBias: _d(m['shadowNormalBias'] ?? 0.02),
  shadowFadeRange: _d(m['shadowFadeRange'] ?? 2.0),
  shadowCascadeSplitLambda: _d(m['shadowCascadeSplitLambda'] ?? 0.6),
  shadowAmbientStrength: _d(m['shadowAmbientStrength'] ?? 0.0),
  shadowFilter: m['shadowFilter'] as String? ?? 'rotatedPoisson',
  contactShadows: m['contactShadows'] as bool? ?? false,
  contactShadowDistance: _d(m['contactShadowDistance'] ?? 0.3),
  angularRadius: _d(m['angularRadius'] ?? 0.005),
  shadowCasterFaces: m['shadowCasterFaces'] as String? ?? 'front',
  unknown: _rest(Map<String, dynamic>.from(m), const {
    'castsShadow',
    'intensityScale',
    'priority',
    'cacheStaticShadows',
    'shadowSoftness',
    'shadowMaxDistance',
    'shadowCascadeCount',
    'shadowMapResolution',
    'shadowDepthBias',
    'shadowNormalBias',
    'shadowFadeRange',
    'shadowCascadeSplitLambda',
    'shadowAmbientStrength',
    'shadowFilter',
    'contactShadows',
    'contactShadowDistance',
    'angularRadius',
    'shadowCasterFaces',
  }),
);

SkySourceSpec? _decodeSkySource(Object? json) {
  if (json == null) return null;
  final m = json as Map;
  switch (m['type']) {
    case 'environment':
      return EnvironmentSkySpec(
        blurriness: _d(m['blurriness'] ?? 0.0),
        unknown: _rest(Map<String, dynamic>.from(m), const {
          'type',
          'blurriness',
        }),
      );
    case 'fmat':
      return FmatSkySpec(
        AssetRef(m['ref'] as String),
        properties: {
          for (final e in ((m['properties'] as Map?) ?? const {}).entries)
            e.key as String: decodePropertyValue(e.value),
        },
        unknown: _rest(Map<String, dynamic>.from(m), const {
          'type',
          'ref',
          'properties',
        }),
      );
    case 'gradient':
      final s = GradientSkySpec(
        unknown: _rest(Map<String, dynamic>.from(m), const {
          'type',
          'zenithColor',
          'horizonColor',
          'groundColor',
          'sunDirection',
          'sunColor',
          'sunSharpness',
        }),
      );
      _setVec3(m['zenithColor'], (v) => s.zenithColor = v);
      _setVec3(m['horizonColor'], (v) => s.horizonColor = v);
      _setVec3(m['groundColor'], (v) => s.groundColor = v);
      _setVec3(m['sunDirection'], (v) => s.sunDirection = v);
      _setVec3(m['sunColor'], (v) => s.sunColor = v);
      if (m['sunSharpness'] != null) s.sunSharpness = _d(m['sunSharpness']);
      return s;
    case 'physical':
      final s = PhysicalSkySpec(
        unknown: _rest(Map<String, dynamic>.from(m), const {
          'type',
          'sunDirection',
          'sunAngularRadius',
          'rayleighCoefficient',
          'rayleighColor',
          'mieCoefficient',
          'mieEccentricity',
          'mieColor',
          'turbidity',
          'groundColor',
          'energy',
        }),
      );
      _setVec3(m['sunDirection'], (v) => s.sunDirection = v);
      if (m['sunAngularRadius'] != null) {
        s.sunAngularRadius = _d(m['sunAngularRadius']);
      }
      if (m['rayleighCoefficient'] != null) {
        s.rayleighCoefficient = _d(m['rayleighCoefficient']);
      }
      _setVec3(m['rayleighColor'], (v) => s.rayleighColor = v);
      if (m['mieCoefficient'] != null) {
        s.mieCoefficient = _d(m['mieCoefficient']);
      }
      if (m['mieEccentricity'] != null) {
        s.mieEccentricity = _d(m['mieEccentricity']);
      }
      _setVec3(m['mieColor'], (v) => s.mieColor = v);
      if (m['turbidity'] != null) s.turbidity = _d(m['turbidity']);
      _setVec3(m['groundColor'], (v) => s.groundColor = v);
      if (m['energy'] != null) s.energy = _d(m['energy']);
      return s;
    default:
      return null;
  }
}

void _setVec3(Object? json, void Function(Vector3) assign) {
  if (json is! List || json.length < 3) return;
  assign(Vector3(_d(json[0]), _d(json[1]), _d(json[2])));
}

EnvironmentSpec _decodeEnvironment(Object? json) {
  if (json == null) return const StudioEnvironment();
  final m = json as Map;
  switch (m['type']) {
    case 'asset':
      return AssetEnvironment(
        AssetRef(m['ref'] as String),
        unknown: _rest(Map<String, dynamic>.from(m), const {'type', 'ref'}),
      );
    case 'payload':
      return PayloadEnvironment(
        LocalId.parse(m['payload'] as String),
        unknown: _rest(Map<String, dynamic>.from(m), const {'type', 'payload'}),
      );
    case 'empty':
      return EmptyEnvironment(
        unknown: _rest(Map<String, dynamic>.from(m), const {'type'}),
      );
    case 'constant':
      final color = m['color'] as List;
      return ConstantEnvironment(
        Vector3(_d(color[0]), _d(color[1]), _d(color[2])),
        unknown: _rest(Map<String, dynamic>.from(m), const {'type', 'color'}),
      );
    case 'studio':
    default:
      return StudioEnvironment(
        unknown: _rest(Map<String, dynamic>.from(m), const {'type'}),
      );
  }
}

double _d(Object? v) => (v as num).toDouble();

// A position on a clip's frame grid. Whole numbers only, whichever number
// type the JSON reader produced.
int _frame(Object? v) {
  if (v is int) return v;
  if (v is double && v == v.roundToDouble()) return v.toInt();
  throw FsceneFormatException('A frame must be a whole number, got $v');
}

FrameRate _decodeFrameRate(Object? json) {
  if (json == null) return FrameRate.fps60;
  if (json is List && json.length == 2) {
    final numerator = _frame(json[0]);
    final denominator = _frame(json[1]);
    if (numerator > 0 && denominator > 0) {
      return FrameRate(numerator, denominator);
    }
  }
  throw FsceneFormatException(
    'A frame rate is [numerator, denominator], both positive, got $json',
  );
}
