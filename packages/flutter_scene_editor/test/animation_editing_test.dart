// Covers the editor's animation authoring plumbing over a live controller:
// the clip-edit fast path (players rebind in place, no re-realize), the
// transient scrub preview and its rest-pose restore, and the shared keying
// helper the panel and inspector dots use. Requires a GPU device (skipped
// without one, like the other controller tests).

// The specific libraries rather than the package barrel: the barrel pulls
// in the multi-window shell, which needs a newer Flutter than the test
// environment may have.
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_editor/src/controller/editor_controller.dart';
import 'package:flutter_scene_editor/src/panels/animation_panel.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';

bool _gpuAvailable() {
  try {
    Scene();
    return true;
  } catch (_) {
    return false;
  }
}

void main() {
  if (!_gpuAvailable()) {
    test('animation editing', () {}, skip: 'Requires a GPU device.');
    return;
  }

  Future<
    ({
      EditorController controller,
      LocalId rootId,
      LocalId lampId,
      LocalId clipId,
    })
  >
  build() async {
    await Scene.initializeStaticResources();
    final document = SceneDocument();
    final root = document.createNode(name: 'root', root: true);
    final lamp = document.createNode(name: 'lamp');
    root.children.add(lamp.id);
    lamp.components.add(
      ComponentSpec(
        'pointLight',
        properties: {'intensity': const DoubleValue(1.0)},
      ),
    );
    final clip = document.addResource(
      AnimationClipResource(
        document.newId(),
        name: 'pulse',
        tracks: [
          AnimationTrackSpec(
            targetPath: 'lamp',
            property: 'components.pointLight.intensity',
            data: KeyframedTrackData(
              lanes: [
                ScalarCurveLane(
                  '',
                  keys: [
                    ScalarKey(0, 1, interp: AnimationKeyInterp.linear),
                    ScalarKey(1, 3, interp: AnimationKeyInterp.linear),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
    root.components.add(
      ComponentSpec(
        'animationPlayer',
        properties: {
          'clips': ListValue([ResourceRefValue(clip.id)]),
        },
      ),
    );
    final controller = await EditorController.open(EditorSession(document));
    return (
      controller: controller,
      rootId: root.id,
      lampId: lamp.id,
      clipId: clip.id,
    );
  }

  test('clip edits rebind live players in place', () async {
    final scene = await build();
    final controller = scene.controller;
    addTearDown(controller.dispose);

    final retainedLamp = controller.liveNode(scene.lampId);
    final player = controller.livePlayerComponent(scene.rootId)!;
    expect(player.animations.map((a) => a.name), ['pulse']);

    await controller.run('setAnimationClipMetadata', {
      'clipId': scene.clipId.toToken(),
      'name': 'heartbeat',
    });

    // The live graph was patched, not rebuilt, and the player rebound.
    expect(controller.liveNode(scene.lampId), same(retainedLamp));
    expect(
      controller
          .livePlayerComponent(scene.rootId)!
          .animations
          .map((a) => a.name),
      ['heartbeat'],
    );
  });

  test(
    'scrub preview poses the scene and restore brings the rest back',
    () async {
      final scene = await build();
      final controller = scene.controller;
      addTearDown(controller.dispose);

      // Mount the player subtree so bindings resolve (the viewport normally
      // does this when the realized root enters the live scene).
      final player = controller.livePlayerComponent(scene.rootId)!;
      // ignore: invalid_use_of_internal_member
      player.mount();
      await Future<void>.delayed(Duration.zero);

      double intensity() => controller
          .liveNode(scene.lampId)!
          .getComponents<PointLightComponent>()
          .single
          .light
          .intensity;

      expect(intensity(), 1.0);
      expect(
        controller.previewAnimationTime(scene.rootId, 'pulse', 0.5),
        isTrue,
      );
      expect(intensity(), closeTo(2.0, 1e-5));

      controller.endAnimationPreview(scene.rootId);
      expect(intensity(), closeTo(1.0, 1e-5));
    },
  );

  test(
    'the shared keying helper creates the track and keys the value',
    () async {
      final scene = await build();
      final controller = scene.controller;
      addTearDown(controller.dispose);

      final editing = AnimationEditingState()
        ..activate(scene.rootId, scene.clipId);
      editing.seek(0.25);

      // Key a property with no track yet (visible on the lamp).
      final keyed = await keyAnimationPropertyAtPlayhead(
        controller,
        editing,
        scene.lampId,
        'visible',
      );
      expect(keyed, isTrue);

      final clip =
          controller.document.resources[scene.clipId]! as AnimationClipResource;
      expect(clip.tracks, hasLength(2));
      final track = clip.tracks[1];
      expect(track.property, 'visible');
      expect(track.target, scene.lampId);
      expect(track.targetPath, 'lamp');
      final lane =
          (track.data as KeyframedTrackData).lanes.single as DiscreteCurveLane;
      expect(lane.keys.single.t, 0.25);
      expect((lane.keys.single.value as BoolValue).value, isTrue);
      expect(
        animationKeyedAtPlayhead(controller, editing, scene.lampId, 'visible'),
        isTrue,
      );

      // One undo removes the key, a second removes the track.
      controller.undo();
      controller.undo();
      final reverted =
          controller.document.resources[scene.clipId]! as AnimationClipResource;
      expect(reverted.tracks, hasLength(1));
    },
  );
}
