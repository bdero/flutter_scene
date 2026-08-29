import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart' show Vector3;
import 'package:test/test.dart';

void main() {
  test('ids are stable, distinct, and round trip through their tokens', () {
    final allocator = IdAllocator();
    final a = allocator.mint();
    final b = allocator.mint();
    expect(a, isNot(b));
    expect(LocalId.parse(a.toToken()), a);
    final document = DocumentId.generate();
    expect(DocumentId.parse(document.toToken()), document);
  });

  test('an empty document round trips through .fscene text', () {
    final document = SceneDocument();
    final text = writeFscene(document);
    final reread = readFscene(text);
    expect(writeFscene(reread), text);
  });

  test('editor state round trips and prunes stale selection ids', () {
    final document = SceneDocument();
    final kept = document.newId();
    document.addNode(NodeSpec(id: kept, name: 'Kept'), root: true);
    final stale = document.newId();
    document.editor = EditorStateSpec(
      camera: EditorCameraSpec(
        azimuth: 1.25,
        elevation: -0.5,
        radius: 12,
        target: Vector3(1, 2, 3),
        orthographic: true,
      ),
      selection: [stale, kept],
    );
    final reread = readFscene(writeFscene(document));
    final editor = reread.editor!;
    expect(editor.camera!.azimuth, closeTo(1.25, 1e-9));
    expect(editor.camera!.elevation, closeTo(-0.5, 1e-9));
    expect(editor.camera!.radius, closeTo(12, 1e-9));
    expect(editor.camera!.target, Vector3(1, 2, 3));
    expect(editor.camera!.orthographic, isTrue);
    // The id that no longer names a node is dropped at read.
    expect(editor.selection, [kept]);
  });

  test('a document without editor state stays without it', () {
    final document = SceneDocument();
    final reread = readFscene(writeFscene(document));
    expect(reread.editor, isNull);
    expect(writeFscene(reread), writeFscene(document));
  });

  group('animation path tracks', () {
    SceneDocument document() {
      final document = SceneDocument();
      final node = document.newId();
      document.addNode(NodeSpec(id: node, name: 'Lamp'), root: true);
      document.addResource(
        AnimationClipResource(
          document.newId(),
          name: 'Blink',
          tracks: [
            AnimationTrackSpec(
              target: node,
              targetPath: 'Lamp',
              property: AnimationTrackProperties.path('visible'),
              data: SampledTrackData(
                timeline: document.newId(),
                keyframes: document.newId(),
                interpolation: AnimationInterpolation.step,
              ),
            ),
          ],
        ),
      );
      return document;
    }

    AnimationTrackSpec trackOf(SceneDocument document) => document
        .resources
        .values
        .whereType<AnimationClipResource>()
        .single
        .tracks
        .single;

    test('round trip through .fscene text', () {
      final text = writeFscene(document());
      final track = trackOf(readFscene(text));
      expect(track.property, 'path.visible');
      expect(track.targetPath, 'Lamp');
      expect(
        (track.data as SampledTrackData).interpolation,
        AnimationInterpolation.step,
      );
      expect(writeFscene(readFscene(text)), text);
    });

    test('a changed path or interpolation is an animation change', () {
      final base = document();
      SceneDocument edited({
        String? pointer,
        AnimationInterpolation? interpolation,
      }) {
        final copy = readFscene(writeFscene(base));
        final clip = copy.resources.values
            .whereType<AnimationClipResource>()
            .single;
        final t = clip.tracks.single;
        final data = t.data as SampledTrackData;
        clip.tracks[0] = AnimationTrackSpec(
          target: t.target,
          targetPath: t.targetPath,
          property: pointer == null
              ? t.property
              : AnimationTrackProperties.path(pointer),
          data: SampledTrackData(
            timeline: data.timeline,
            keyframes: data.keyframes,
            interpolation: interpolation ?? data.interpolation,
          ),
        );
        return copy;
      }

      expect(diffScene(base, edited()).animationsChanged, isFalse);
      expect(
        diffScene(base, edited(pointer: 'light/color')).animationsChanged,
        isTrue,
      );
      expect(
        diffScene(
          base,
          edited(interpolation: AnimationInterpolation.linear),
        ).animationsChanged,
        isTrue,
      );
    });

    test('a format 6 pointer channel marked `step` migrates stepped', () {
      final node = const LocalId(1, 1);
      final json = {
        'fscene': 6,
        'documentId': DocumentId.generate().toToken(),
        'stage': <String, dynamic>{},
        'nodes': {
          'n:${node.toToken()}': {
            'name': 'Lamp',
            'transform': {
              'trs': {
                't': [0, 0, 0],
                'r': [0, 0, 0, 1],
                's': [1, 1, 1],
              },
            },
          },
        },
        'roots': ['n:${node.toToken()}'],
        'animations': {
          'anim:${const LocalId(1, 2).toToken()}': {
            'name': 'Blink',
            'pathChannels': [
              {
                'target': 'n:${node.toToken()}',
                'path': 'visible',
                'timeline': 'chunk:${const LocalId(1, 3).toToken()}',
                'keyframes': 'chunk:${const LocalId(1, 4).toToken()}',
                'step': true,
              },
            ],
          },
        },
      };
      final data =
          trackOf(readFscene(jsonEncode(json))).data as SampledTrackData;
      expect(data.interpolation, AnimationInterpolation.step);
    });
  });

  group('sampled track interpolation', () {
    SceneDocument document(AnimationInterpolation interpolation) {
      final document = SceneDocument();
      final node = document.newId();
      document.addNode(NodeSpec(id: node, name: 'Cube'), root: true);
      final cubic = interpolation == AnimationInterpolation.cubicSpline;
      document.addResource(
        AnimationClipResource(
          document.newId(),
          name: 'Bounce',
          tracks: [
            AnimationTrackSpec(
              target: node,
              targetPath: 'Cube',
              property: AnimationTrackProperties.translation,
              data: SampledTrackData(
                timeline: document.newId(),
                keyframes: document.newId(),
                interpolation: interpolation,
                inTangents: cubic ? document.newId() : null,
                outTangents: cubic ? document.newId() : null,
              ),
            ),
          ],
        ),
      );
      return document;
    }

    SampledTrackData dataOf(SceneDocument document) =>
        document.resources.values
                .whereType<AnimationClipResource>()
                .single
                .tracks
                .single
                .data
            as SampledTrackData;

    test('round trips through .fscene text', () {
      for (final interpolation in AnimationInterpolation.values) {
        final text = writeFscene(document(interpolation));
        final data = dataOf(readFscene(text));
        expect(data.interpolation, interpolation);
        final cubic = interpolation == AnimationInterpolation.cubicSpline;
        expect(data.inTangents != null, cubic);
        expect(data.outTangents != null, cubic);
        expect(writeFscene(readFscene(text)), text);
      }
    });

    test('a changed tangent payload is an animation change', () {
      final base = document(AnimationInterpolation.cubicSpline);
      final edited = readFscene(writeFscene(base));
      edited.addPayload(
        PayloadSpec(
          dataOf(edited).outTangents!,
          encoding: PayloadEncoding.floats,
          bytes: Uint8List.fromList(const [0, 0, 128, 63]),
        ),
      );
      expect(diffScene(base, edited).animationsChanged, isTrue);
    });

    test('is written only when it is not linear', () {
      final linear = writeFscene(document(AnimationInterpolation.linear));
      expect(linear, isNot(contains('interpolation')));
      final cubic = writeFscene(document(AnimationInterpolation.cubicSpline));
      expect(cubic, contains('cubicSpline'));
    });

    test('a changed interpolation is an animation change', () {
      final base = document(AnimationInterpolation.linear);
      final edited = readFscene(writeFscene(base));
      final clip = edited.resources.values
          .whereType<AnimationClipResource>()
          .single;
      final t = clip.tracks.single;
      final data = t.data as SampledTrackData;
      clip.tracks[0] = AnimationTrackSpec(
        target: t.target,
        targetPath: t.targetPath,
        property: t.property,
        data: SampledTrackData(
          timeline: data.timeline,
          keyframes: data.keyframes,
          interpolation: AnimationInterpolation.step,
        ),
      );
      expect(diffScene(base, edited).animationsChanged, isTrue);
    });
  });

  test(
    'v5 .fscene documents migrate to v6 right-handed coordinates on read',
    () {
      final alloc = IdAllocator(session: 1);
      final docId = DocumentId.generate().toToken();
      final envId = alloc.mint();
      final geomId = alloc.mint();
      final chunkId = alloc.mint();
      final nodeId = alloc.mint();
      final skinId = alloc.mint();
      final animId = alloc.mint();
      final instanceId = alloc.mint();
      final v5Json =
          '''
{
  "fscene": 5,
  "documentId": "$docId",
  "stage": {
    "environmentRef": "env:${envId.toToken()}"
  },
  "resources": {
    "env:${envId.toToken()}": {
      "kind": "environment",
      "name": "Sky",
      "environment": {"type": "studio"},
      "environmentIntensity": 1.0,
      "exposure": 1.0,
      "toneMapping": "agx",
      "skybox": {
        "source": {
          "type": "physical",
          "sunDirection": [0.2, 0.8, 0.5]
        },
        "intensity": 1.0
      }
    },
    "geo:${geomId.toToken()}": {
      "kind": "geometry",
      "vertices": "chunk:${chunkId.toToken()}",
      "bounds": {
        "min": [-1, -2, -3],
        "max": [4, 5, 6]
      }
    }
  },
  "nodes": {
    "n:${nodeId.toToken()}": {
      "name": "SunNode",
      "transform": {
        "trs": {
          "t": [1, 2, 3],
          "r": [0.1, 0.2, 0.3, 0.9],
          "s": [1, 1, 1]
        }
      },
      "components": [
        {
          "type": "directionalLight",
          "properties": {
            "localDirection": {"v3": [0, -1, 0.5]}
          }
        },
        {
          "type": "collider",
          "properties": {
            "shape": {
              "map": {
                "kind": {"s": "convexHull"}
              }
            }
          }
        },
        {
          "type": "physicsWorld",
          "properties": {
            "gravity": {"v3": [0, -9.8, 1]}
          }
        }
      ]
    },
    "n:${instanceId.toToken()}": {
      "name": "Lamp",
      "transform": {
        "trs": {
          "t": [0, 0, 2],
          "r": [0, 0, 0, 1],
          "s": [1, 1, 1]
        }
      },
      "instance": {
        "source": "prefabs/lamp.fscene",
        "overrides": [
          {
            "target": "n:${nodeId.toToken()}",
            "path": "components.spotLight.direction",
            "value": {"v3": [0, -1, 0.5]}
          },
          {
            "target": "n:${nodeId.toToken()}",
            "path": "components.particleEmitter.modules.0.acceleration",
            "value": {"v3": [1, 2, 3]}
          },
          {
            "target": "n:${nodeId.toToken()}",
            "path": "components.spotLight.intensity",
            "value": {"d": 4.0}
          }
        ]
      }
    }
  },
  "roots": ["n:${nodeId.toToken()}", "n:${instanceId.toToken()}"],
  "skins": {
    "skin:${skinId.toToken()}": {
      "joints": ["n:${nodeId.toToken()}"],
      "inverseBindMatrices": "chunk:${chunkId.toToken()}"
    }
  },
  "animations": {
    "anim:${animId.toToken()}": {
      "name": "Walk",
      "duration": 1.0,
      "channels": [
        {
          "target": "n:${nodeId.toToken()}",
          "property": "translation",
          "timeline": "chunk:${chunkId.toToken()}",
          "keyframes": "chunk:${chunkId.toToken()}"
        }
      ]
    }
  },
  "payloads": {
    "chunk:${chunkId.toToken()}": {
      "encoding": "vertexBuffer",
      "layout": "unskinned",
      "length": 8
    }
  },
  "editor": {
    "camera": {
      "azimuth": 0.5,
      "elevation": 0.2,
      "radius": 10.0,
      "target": [1, 2, 3]
    }
  }
}
''';
      final doc = readFscene(v5Json);
      expect(doc.formatVersion, currentFsceneVersion);

      // The environment mirrors as a whole, so a procedural sky keeps its
      // authored sun direction and the mirror flag carries the reflection.
      final env = doc.resources[envId]! as EnvironmentResource;
      expect(env.environmentMirrorZ, isTrue);
      final sky = env.skybox!.source as PhysicalSkySpec;
      expect(sky.sunDirection.x, closeTo(0.2, 1e-6));
      expect(sky.sunDirection.y, closeTo(0.8, 1e-6));
      expect(sky.sunDirection.z, closeTo(0.5, 1e-6));

      final geom = doc.resources[geomId]! as GeometryResource;
      expect(geom.legacyLeftHanded, isTrue);
      expect(geom.bounds!.min.storage, [-1.0, -2.0, -6.0]);
      expect(geom.bounds!.max.storage, [4.0, 5.0, 3.0]);

      final skin = doc.skins[skinId]!;
      expect(skin.legacyLeftHanded, isTrue);

      // The v6 migration flags the animation left-handed and the v7 one
      // moves it into a clip, carrying the flag onto each sampled track.
      final clip = doc.resources[animId]! as AnimationClipResource;
      final data = clip.tracks.single.data as SampledTrackData;
      expect(data.legacyLeftHanded, isTrue);

      final node = doc.nodes[nodeId]!;
      final trs = node.transform as TrsTransform;
      expect(trs.translation.storage, [1.0, 2.0, -3.0]);
      expect(trs.rotation.x, closeTo(-0.1, 1e-6));
      expect(trs.rotation.y, closeTo(-0.2, 1e-6));
      expect(trs.rotation.z, closeTo(0.3, 1e-6));
      expect(trs.rotation.w, closeTo(0.9, 1e-6));

      final lightProps = node.components[0].properties;
      final dir = (lightProps['localDirection']! as Vec3Value).value;
      expect(dir.storage, [0.0, -1.0, -0.5]);

      final colliderShape =
          (node.components[1].properties['shape']! as MapValue).values;
      expect((colliderShape['legacyLeftHanded']! as BoolValue).value, isTrue);

      final gravity =
          (node.components[2].properties['gravity']! as Vec3Value).value;
      expect(gravity.x, closeTo(0.0, 1e-6));
      expect(gravity.y, closeTo(-9.8, 1e-6));
      expect(gravity.z, closeTo(-1.0, 1e-6));

      // Prefab overrides of component vector properties reflect by the same
      // table as inline components; scalars pass through untouched.
      final overrides = doc.nodes[instanceId]!.instance!.overrides;
      expect(overrides, hasLength(3));
      expect((overrides[0].value as Vec3Value).value.storage, [
        0.0,
        -1.0,
        -0.5,
      ]);
      expect((overrides[1].value as Vec3Value).value.storage, [1.0, 2.0, -3.0]);
      expect((overrides[2].value as DoubleValue).value, 4.0);

      // The editor orbit eye sits at target + (sin a, ., cos a) * r, so the
      // reflected view is azimuth pi - a.
      final camera = doc.editor!.camera!;
      expect(camera.target.storage, [1.0, 2.0, -3.0]);
      expect(camera.azimuth, closeTo(math.pi - 0.5, 1e-9));
    },
  );

  test(
    'v5 joints, height fields, splats, and editor camera defaults migrate',
    () {
      final alloc = IdAllocator(session: 1);
      final docId = DocumentId.generate().toToken();
      final nodeId = alloc.mint();
      final instanceId = alloc.mint();
      final target = 'n:${nodeId.toToken()}';
      final v5Json =
          '''
{
  "fscene": 5,
  "documentId": "$docId",
  "stage": {},
  "nodes": {
    "$target": {
      "name": "Rig",
      "transform": {"trs": {"t": [0, 0, 0], "r": [0, 0, 0, 1], "s": [1, 1, 1]}},
      "components": [
        {"type": "revoluteJoint", "properties": {
          "localAxisB": {"v3": [0, 0.6, 0.8]},
          "lowerLimit": {"d": -0.5},
          "upperLimit": {"d": 1.0}
        }},
        {"type": "prismaticJoint", "properties": {
          "localAxisA": {"v3": [0, 0.6, 0.8]}
        }},
        {"type": "genericJoint", "properties": {"axes": {"map": {
          "linearZ": {"map": {
            "motion": {"s": "limited"},
            "lowerLimit": {"d": -1.0},
            "upperLimit": {"d": 2.0}
          }},
          "angularX": {"map": {
            "motion": {"s": "free"},
            "motor": {"map": {
              "targetPosition": {"d": 0.25},
              "targetVelocity": {"d": 3.0},
              "stiffness": {"d": 5.0}
            }}
          }},
          "angularZ": {"map": {
            "motion": {"s": "limited"},
            "lowerLimit": {"d": -1.0},
            "upperLimit": {"d": 2.0}
          }},
          "angularY": {"map": {
            "motion": {"s": "limited"},
            "lowerLimit": {"i": 1},
            "upperLimit": {"i": 2},
            "motor": {"map": {"targetVelocity": {"i": 3}}}
          }}
        }}}},
        {"type": "collider", "properties": {"shape": {"map": {
          "kind": {"s": "heightField"},
          "scale": {"v3": [8, 0.5, 4]}
        }}}},
        {"type": "splat", "properties": {"crop": {"map": {
          "box": {"m4": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 2, 3, 1]}
        }}}},
        {"type": "revoluteJoint"}
      ]
    },
    "n:${instanceId.toToken()}": {
      "name": "Instance",
      "transform": {"trs": {"t": [0, 0, 0], "r": [0, 0, 0, 1], "s": [1, 1, 1]}},
      "instance": {
        "source": "prefabs/rig.fscene",
        "overrides": [
          {"target": "$target",
           "path": "components.revoluteJoint.localAxisA",
           "value": {"v3": [0.5, 0, 0.75]}},
          {"target": "$target",
           "path": "components.genericJoint.axes.angularY.lowerLimit",
           "value": {"d": -0.75}},
          {"target": "$target",
           "path": "components.genericJoint.axes.linearZ.motor.targetVelocity",
           "value": {"d": 2.0}},
          {"target": "$target",
           "path": "components.genericJoint.axes.linearX.lowerLimit",
           "value": {"d": -0.75}},
          {"target": "$target",
           "path": "components.collider.shape",
           "value": {"map": {
             "kind": {"s": "compound"},
             "children": {"list": [{"map": {
               "localPose": {"m4": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 4, 5, 6, 1]},
               "shape": {"map": {"kind": {"s": "convexHull"}}}
             }}]}
           }}},
          {"target": "$target",
           "path": "components.splat.crop.box",
           "value": {"m4": [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 2, 3, 1]}},
          {"target": "$target",
           "path": "components.particleEmitter.shape",
           "value": {"map": {"direction": {"v3": [0, 0, 1]}}}},
          {"target": "$target",
           "path": "components.meshParticleEmitter.modules",
           "value": {"list": [{"map": {"acceleration": {"v3": [0, 0, 2]}}}]}},
          {"target": "$target",
           "path": "components.particleEmitter.modules.0",
           "value": {"map": {"scroll": {"v3": [0, 0, 3]}}}}
        ]
      }
    }
  },
  "roots": ["$target", "n:${instanceId.toToken()}"],
  "editor": {"camera": {"elevation": 0.2, "radius": 10.0, "target": [0, 0, 0]}}
}
''';
      final doc = readFscene(v5Json);
      final components = doc.nodes[nodeId]!.components;
      Map<String, PropertyValue> props(int i) => components[i].properties;
      List<double> vec(PropertyValue v) => (v as Vec3Value).value.storage;
      double d(PropertyValue? v) => (v! as DoubleValue).value;

      // A revolute axis reflects as an axial vector, so its limits hold; an
      // absent axis takes the reflected default.
      expect(vec(props(0)['localAxisA']!), [-1.0, 0.0, 0.0]);
      expect(vec(props(0)['localAxisB']!)[1], closeTo(-0.6, 1e-6));
      expect(vec(props(0)['localAxisB']!)[2], closeTo(0.8, 1e-6));
      expect(d(props(0)['lowerLimit']), -0.5);
      expect(d(props(0)['upperLimit']), 1.0);

      // A prismatic axis is a direction and reflects as one.
      expect(vec(props(1)['localAxisA']!)[2], closeTo(-0.8, 1e-6));

      // linearZ and angularX flip sign; angularZ does not.
      final axes = (props(2)['axes']! as MapValue).values;
      Map<String, PropertyValue> axis(String name) =>
          (axes[name]! as MapValue).values;
      expect(d(axis('linearZ')['lowerLimit']), -2.0);
      expect(d(axis('linearZ')['upperLimit']), 1.0);
      final motor = (axis('angularX')['motor']! as MapValue).values;
      expect(d(motor['targetPosition']), -0.25);
      expect(d(motor['targetVelocity']), -3.0);
      expect(d(motor['stiffness']), 5.0);
      expect(d(axis('angularZ')['lowerLimit']), -1.0);
      expect(d(axis('angularZ')['upperLimit']), 2.0);

      final shape = (props(3)['shape']! as MapValue).values;
      expect((shape['legacyLeftHanded']! as BoolValue).value, isTrue);
      // A format 5 scale splits into the footprint and height multiplier.
      expect((shape['size']! as Vec2Value).value.storage, [8.0, 4.0]);
      expect((shape['heightScale']! as DoubleValue).value, 0.5);
      expect(shape.containsKey('scale'), isFalse);

      expect((props(4)['legacyLeftHanded']! as BoolValue).value, isTrue);
      final crop = (props(4)['crop']! as MapValue).values;
      final box = (crop['box']! as Matrix4Value).value;
      expect(box.getTranslation().storage, [1.0, 2.0, -3.0]);

      final overrides = doc.nodes[instanceId]!.instance!.overrides;
      expect((overrides[0].value as Vec3Value).value.storage, [
        -0.5,
        0.0,
        0.75,
      ]);
      // A lone limit on a flipped axis moves to the opposite bound.
      expect(
        overrides[1].path,
        'components.genericJoint.axes.angularY.upperLimit',
      );
      expect((overrides[1].value as DoubleValue).value, 0.75);
      expect((overrides[2].value as DoubleValue).value, -2.0);
      // linearX does not flip.
      expect(
        overrides[3].path,
        'components.genericJoint.axes.linearX.lowerLimit',
      );
      expect((overrides[3].value as DoubleValue).value, -0.75);
      // A whole-shape override migrates like an inline shape.
      final shapeOverride = (overrides[4].value as MapValue).values;
      final children = shapeOverride['children']! as ListValue;
      final child = (children.values.single as MapValue).values;
      final pose = (child['localPose']! as Matrix4Value).value;
      expect(pose.getTranslation().storage, [4.0, 5.0, -6.0]);
      final childShape = (child['shape']! as MapValue).values;
      expect((childShape['legacyLeftHanded']! as BoolValue).value, isTrue);
      final boxOverride = (overrides[5].value as Matrix4Value).value;
      expect(boxOverride.getTranslation().storage, [1.0, 2.0, -3.0]);

      // Whole particle containers migrate like their inline fields.
      final emitterShape = (overrides[6].value as MapValue).values;
      expect(vec(emitterShape['direction']!), [0.0, 0.0, -1.0]);
      final modules = (overrides[7].value as ListValue).values;
      final module = (modules.single as MapValue).values;
      expect(vec(module['acceleration']!), [0.0, 0.0, -2.0]);
      final singleModule = (overrides[8].value as MapValue).values;
      expect(vec(singleModule['scroll']!), [0.0, 0.0, -3.0]);

      // Integer-tagged numbers flip and keep their tag.
      int i(PropertyValue? v) => (v! as IntValue).value;
      expect(i(axis('angularY')['lowerLimit']), -2);
      expect(i(axis('angularY')['upperLimit']), -1);
      final yMotor = (axis('angularY')['motor']! as MapValue).values;
      expect(i(yMotor['targetVelocity']), -3);

      // A default revolute joint written without properties still gets the
      // reflected default axis.
      expect(vec(props(5)['localAxisA']!), [-1.0, 0.0, 0.0]);

      // An absent azimuth reads as 0, which reflects to pi (wrapped to -pi).
      expect(doc.editor!.camera!.azimuth.abs(), closeTo(math.pi, 1e-9));
    },
  );

  test('v4 non-indexed geometry carries both legacy flags', () {
    final alloc = IdAllocator(session: 1);
    final docId = DocumentId.generate().toToken();
    final geomId = alloc.mint();
    final chunkId = alloc.mint();
    final boxId = alloc.mint();
    final v4Json =
        '''
{
  "fscene": 4,
  "documentId": "$docId",
  "stage": {},
  "resources": {
    "geo:${geomId.toToken()}": {
      "kind": "geometry",
      "vertices": "chunk:${chunkId.toToken()}"
    },
    "geo:${boxId.toToken()}": {
      "kind": "geometry",
      "procedural": {"shape": "cuboid", "extents": [1, 1, 1]}
    }
  },
  "nodes": {},
  "roots": [],
  "payloads": {
    "chunk:${chunkId.toToken()}": {
      "encoding": "vertexBuffer",
      "layout": "unskinned",
      "length": 8
    }
  }
}
''';
    final geom = readFscene(v4Json).resources[geomId]! as GeometryResource;
    // The two reversals cancel, so the realizer leaves the triangles alone.
    expect(geom.legacyWinding, isTrue);
    expect(geom.legacyLeftHanded, isTrue);
    // A procedural primitive rebuilds as the old builders shaped it.
    final box = readFscene(v4Json).resources[boxId]! as GeometryResource;
    expect(box.procedural, isA<CuboidGeometrySpec>());
    expect(box.legacyLeftHanded, isTrue);
  });
}
