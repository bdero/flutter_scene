import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:test/test.dart';

void main() {
  test('compose keeps the sun light\'s contact shadow and angular radius '
      'settings', () {
    final host = SceneDocument();
    final env = host.addResource(
      EnvironmentResource(
        host.newId(),
        skyEnvironment: SkyEnvironmentSpec(
          PhysicalSkySpec(),
          sunLight: SunLightSpec(
            contactShadows: true,
            contactShadowDistance: 0.75,
            angularRadius: 0.25,
          ),
        ),
      ),
    );
    host.stage.environmentRef = env.id;
    // Give the host an instance so compose produces a new document.
    final prefab = SceneDocument();
    prefab.createNode(name: 'p', root: true);
    host.createNode(name: 'inst', root: true).instance = PrefabInstanceSpec(
      source: const AssetRef('p'),
    );

    final composed = composeScene(host, resolve: (_) => prefab);
    final composedEnv =
        composed.resources[composed.stage.environmentRef!]!
            as EnvironmentResource;
    final sun = composedEnv.skyEnvironment!.sunLight!;
    expect(sun.contactShadows, isTrue);
    expect(sun.contactShadowDistance, 0.75);
    expect(sun.angularRadius, 0.25);
  });

  const payloadTokens =
      'compose keeps payload tokens in component strings pointing at their '
      'payload';
  test(payloadTokens, () {
    final prefab = SceneDocument();
    final payload = prefab.addPayload(
      PayloadSpec(
        prefab.newId(),
        encoding: PayloadEncoding.floats,
        length: 0,
        bytes: Uint8List(0),
      ),
    );
    prefab.createNode(
      name: 'p',
      root: true,
      components: [
        ComponentSpec(
          'collider',
          properties: {
            'shape': MapValue({
              'points': StringValue(payload.id.toToken()),
              'kind': const StringValue('convexHull'),
              'text': const StringValue('thirteen char'),
            }),
          },
        ),
      ],
    );
    final host = SceneDocument();
    host.createNode(name: 'inst', root: true).instance = PrefabInstanceSpec(
      source: const AssetRef('p'),
    );

    final composed = composeScene(host, resolve: (_) => prefab);
    final shape =
        (composed.rootNodes.single.components.single.properties['shape']
                as MapValue)
            .values;
    final id = LocalId.parse((shape['points'] as StringValue).value);
    expect(id, isNot(payload.id));
    expect(composed.payload(id), isNotNull);
    expect((shape['text'] as StringValue).value, 'thirteen char');
  });
}
