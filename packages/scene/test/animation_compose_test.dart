// Covers external animation clip references: composition inlines the
// referenced library clip (payloads included) under shared ids, collapses
// the reference to a plain resource ref, keeps unresolvable references
// verbatim, and shares one copy across referrers.

import 'dart:typed_data';

import 'package:scene/scene.dart';
import 'package:test/test.dart';

SceneDocument _library() {
  final library = SceneDocument(allocator: IdAllocator(session: 7));
  library.createNode(name: 'Rig', root: true);
  final times = library.addPayload(
    PayloadSpec(
      library.newId(),
      encoding: PayloadEncoding.floats,
      bytes: Float32List.fromList([0, 1]).buffer.asUint8List(),
    ),
  );
  final keys = library.addPayload(
    PayloadSpec(
      library.newId(),
      encoding: PayloadEncoding.floats,
      bytes: Float32List.fromList([0, 0, 0, 1, 0, 0]).buffer.asUint8List(),
    ),
  );
  library.addResource(
    AnimationClipResource(
      library.newId(),
      name: 'walk',
      tracks: [
        AnimationTrackSpec(
          target: library.roots.single,
          targetPath: 'Hips',
          property: AnimationTrackProperties.translation,
          // A cubic spline, so the tangents must travel too.
          data: SampledTrackData(
            timeline: times.id,
            keyframes: keys.id,
            interpolation: AnimationInterpolation.cubicSpline,
            inTangents: keys.id,
            outTangents: keys.id,
          ),
        ),
      ],
    ),
  );
  return library;
}

NodeSpec _player(SceneDocument doc, String name, PropertyValue clipEntry) {
  final node = doc.createNode(name: name, root: true);
  node.components.add(
    ComponentSpec(
      'animationPlayer',
      properties: {
        'clips': ListValue([clipEntry]),
      },
    ),
  );
  return node;
}

void main() {
  test('composition inlines an external clip reference', () {
    final host = SceneDocument(allocator: IdAllocator(session: 8));
    _player(
      host,
      'goblin',
      buildExternalClipRef(const AssetRef('anims.fsceneb'), 'walk'),
    );
    _player(
      host,
      'knight',
      buildExternalClipRef(const AssetRef('anims.fsceneb'), 'walk'),
    );

    final library = _library();
    final composed = composeScene(host, resolve: (ref) => library);

    // One shared inlined copy, payload bytes included.
    final clips = composed.resources.values
        .whereType<AnimationClipResource>()
        .toList();
    expect(clips, hasLength(1));
    final clip = clips.single;
    expect(clip.name, 'walk');
    final track = clip.tracks.single;
    // Library-local targets are meaningless here; binding rides the path.
    expect(track.target, isNull);
    expect(track.targetPath, 'Hips');
    final data = track.data as SampledTrackData;
    expect(composed.payload(data.timeline)?.bytes, isNotNull);
    expect(composed.payload(data.keyframes)?.bytes, isNotNull);
    expect(data.interpolation, AnimationInterpolation.cubicSpline);
    expect(composed.payload(data.inTangents!)?.bytes, isNotNull);
    expect(composed.payload(data.outTangents!)?.bytes, isNotNull);

    // Both players' entries collapsed to the same resource ref.
    for (final node in composed.nodes.values) {
      final players = node.components.where((c) => c.type == 'animationPlayer');
      for (final player in players) {
        final entry = (player.properties['clips']! as ListValue).values.single;
        expect((entry as ResourceRefValue).id, clip.id);
      }
    }

    // The source document is untouched (references, not copies).
    final hostEntry =
        (host.nodes.values.first.components.single.properties['clips']!
                as ListValue)
            .values
            .single;
    expect(externalClipRef(hostEntry), isNotNull);
  });

  test('an unresolvable clip name keeps the reference verbatim', () {
    final host = SceneDocument(allocator: IdAllocator(session: 9));
    _player(
      host,
      'goblin',
      buildExternalClipRef(const AssetRef('anims.fsceneb'), 'missing'),
    );
    final composed = composeScene(host, resolve: (ref) => _library());
    expect(
      composed.resources.values.whereType<AnimationClipResource>(),
      isEmpty,
    );
    final entry =
        (composed.nodes.values.single.components.single.properties['clips']!
                as ListValue)
            .values
            .single;
    expect(externalClipRef(entry)?.clip, 'missing');
  });

  test('external clip references round-trip through .fscene text', () {
    final host = SceneDocument(allocator: IdAllocator(session: 10));
    _player(
      host,
      'goblin',
      buildExternalClipRef(const AssetRef('anims.fsceneb'), 'walk'),
    );
    final restored = readFscene(writeFscene(host));
    final entry =
        (restored.nodes.values.single.components.single.properties['clips']!
                as ListValue)
            .values
            .single;
    final ref = externalClipRef(entry);
    expect(ref?.asset.key, 'anims.fsceneb');
    expect(ref?.clip, 'walk');
  });
}
