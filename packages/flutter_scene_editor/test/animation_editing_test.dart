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
                    ScalarKey(60, 3, interp: AnimationKeyInterp.linear),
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
      expect(lane.keys.single.frame, 15);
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

  test('an unkeyed edit to an animated property shows over the preview '
      'until the playhead moves or it is keyed', () async {
    final scene = await build();
    final controller = scene.controller;
    addTearDown(controller.dispose);
    final player = controller.livePlayerComponent(scene.rootId)!;
    // ignore: invalid_use_of_internal_member
    player.mount();
    await Future<void>.delayed(Duration.zero);

    final editing = AnimationEditingState()
      ..activate(scene.rootId, scene.clipId);
    controller.transformAnimationHook = (id, write) =>
        routeTransformForAnimation(controller, editing, id, write);
    const translation = AnimationTrackProperties.translation;
    const intensityProperty = 'components.pointLight.intensity';
    double intensity() => controller
        .liveNode(scene.lampId)!
        .getComponents<PointLightComponent>()
        .single
        .light
        .intensity;
    double liveX() =>
        controller.liveNode(scene.lampId)!.localTransform.getTranslation().x;
    TrsTransform rest() =>
        controller.document.nodes[scene.lampId]!.transform as TrsTransform;

    // Track the lamp's translation, then pose the clip mid-way.
    expect(
      await keyAnimationPropertyAtPlayhead(
        controller,
        editing,
        scene.lampId,
        translation,
        value: {'x': 0.0, 'y': 0.0, 'z': 0.0},
      ),
      isTrue,
    );
    editing.seek(0.5);
    expect(controller.previewAnimationTime(scene.rootId, 'pulse', 0.5), isTrue);
    expect(intensity(), closeTo(2.0, 1e-5));

    // Edits to animated properties show live and leave the document alone.
    expect(
      await routePropertyForAnimation(
        controller,
        editing,
        scene.lampId,
        intensityProperty,
        7.0,
      ),
      isTrue,
    );
    await controller.setNodeTransformRouted(
      scene.lampId,
      translation: {'x': 4.0, 'y': 0.0, 'z': 0.0},
    );
    expect(intensity(), closeTo(7.0, 1e-5));
    expect(liveX(), closeTo(4.0, 1e-5));
    expect(rest().translation.x, 0.0);
    expect(
      controller.hasPendingAnimationEdit(scene.lampId, translation),
      isTrue,
    );
    expect(
      controller.hasPendingAnimationEdit(scene.lampId, intensityProperty),
      isTrue,
    );

    // An untracked channel still edits the rest pose, and the re-pose that
    // follows keeps the unkeyed edits.
    await controller.setNodeTransformRouted(
      scene.lampId,
      scale: {'x': 2.0, 'y': 2.0, 'z': 2.0},
    );
    expect(rest().scale.x, 2.0);
    expect(liveX(), closeTo(4.0, 1e-5));
    expect(intensity(), closeTo(7.0, 1e-5));

    // Moving the playhead discards them.
    editing.seek(0.25);
    controller.previewAnimationTime(scene.rootId, 'pulse', 0.25);
    expect(controller.pendingAnimationEdits, isEmpty);
    expect(intensity(), closeTo(1.5, 1e-5));
    expect(liveX(), closeTo(0.0, 1e-5));

    // Keying one turns it into a key at the playhead and drops it.
    await controller.setNodeTransformRouted(
      scene.lampId,
      translation: {'x': 5.0, 'y': 0.0, 'z': 0.0},
    );
    expect(
      await keyAnimationPropertyAtPlayhead(
        controller,
        editing,
        scene.lampId,
        translation,
      ),
      isTrue,
    );
    expect(controller.pendingAnimationEdits, isEmpty);
    expect(
      animationKeyedAtPlayhead(controller, editing, scene.lampId, translation),
      isTrue,
    );
    expect(liveX(), closeTo(5.0, 1e-5));
    expect(rest().translation.x, 0.0);
  });
}
