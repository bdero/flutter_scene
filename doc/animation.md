# Animation

Play a clip, blend a few, hand a character to a graph, fix up its feet and hands, or choreograph a whole scene by time or by scroll.

```dart
import 'package:flutter_scene/scene.dart';

final hero = await loadScene('assets/hero.glb');
final walk = hero.createAnimationClip(hero.findAnimationByName('Walk')!)
  ..loop = true
  ..play();
```

## Blending clips

`walk.crossFadeTo(run)` starts one clip and fades out the rest. Add `sync: true` to start at the same point of the stride.

Clips on one `layer` share a property by `weight`. A higher layer takes it over from the ones below, so a wave on the upper body goes on layer 1 under a mask.

```dart
hero.createAnimationClip(
    hero.findAnimationByName('Wave')!,
    mask: AnimationMask.subtree(hero.getChildByName('Spine')!, feather: 2),
  )
  ..layer = 1
  ..play();
```

`feather` gives the first bones of the chain only part of the weight, so the waist bends and does not snap.

An additive clip goes on top of whatever else plays. It adds how far it has moved from a reference pose, its own first frame unless you name another.

```dart
breath.additive = const AnimationAdditive();
lean.additive = AnimationAdditive(animation: stand);
```

## A graph for a character

An `AnimationGraph` decides what plays from a few values. Make the parameters, then the tree that reads them.

```dart
final graph = AnimationGraph();
final speed = graph.number('speed');
final grounded = graph.boolean('grounded', value: true);
final jump = graph.trigger('jump');

graph.root = AnimationStateMachineNode(
  states: [
    AnimationGraphState(
      'move',
      AnimationBlendSpace1D(speed, smoothing: 0.15, {
        0: AnimationClipNode(idle),
        1.5: AnimationClipNode(walk),
        4: AnimationClipNode(run),
      }),
    ),
    AnimationGraphState('jump', AnimationClipNode(leap, loop: false)),
  ],
  transitions: [
    AnimationGraphTransition(
      from: 'move',
      to: 'jump',
      when: [jump.fired, grounded.isTrue],
      duration: 0.1,
    ),
    AnimationGraphTransition(
      from: 'jump',
      to: 'move',
      when: [grounded.isTrue, AnimationCondition.after(0.5)],
    ),
  ],
);
hero.addComponent(AnimationGraphComponent(graph));

// From game code.
speed.value = velocity.length;
jump.fire();
```

The parameter objects are the handles. Their names only show up when the graph describes itself.

| Node | What it does |
|---|---|
| `AnimationClipNode` | Plays one animation. |
| `AnimationBlendSpace1D`, `AnimationBlendNode` | Blends the two nodes either side of a number. |
| `AnimationBlendSpace2D` | Blends the three nodes around a point, such as strafes by direction. |
| `AnimationLayersNode`, `AnimationAddNode` | Stacks nodes over a base, replacing or adding. |
| `AnimationOneShotNode` | Plays something once over a base when a trigger fires. |
| `AnimationSpeedNode` | Plays a node faster or slower. |
| `AnimationStateMachineNode` | Plays one state at a time. A state holds any node, another machine included. |

A few rules hold throughout.

- The nodes of a blend space play in step, each going round in the blended time. Turn `sync` off for poses that have no stride.
- A transition's target is the current state from the start of the cross-fade, so its own transitions count at once. Set `interruptible: false` to finish a fade first.
- A trigger nothing takes is gone after one update. `jump.fire(hold: 0.15)` waits a moment for the landing.
- `AnimationCondition.after(0.8)` holds once the state has played most of the way through, and goes on holding. `atPhase(0.5)` holds as each pass goes by the middle.
- Of the clips a blend space mixes, only the heaviest reports its events.

`AnimationStateMachineComponent` plays the state machines a `.fscene` file carries, by the same rules.

### Why is it stuck?

`component.describe()` answers with every value and weight, the state each machine is in, what brought it there, and which conditions hold for each way out. `dart run flutter_scene:dev animation` prints the same from a running app.

## After the animation

A `PoseModifierComponent` changes bones once the animations have written them. Its changes are taken back before the next frame.

```dart
hero.addComponent(
  TwoBoneIkComponent(hero.getChildByName('LeftHand')!, targetNode: handle),
);
hero.addComponent(
  LookAtComponent.facing(hero.getChildByName('Head')!, hero, smoothing: 0.15)
    ..targetNode = visitor,
);
```

`TwoBoneIkComponent` bends the two bones above a hand or a foot. `pole` says which way the elbow or knee goes, and `miss` how far short it fell. Extend `PoseModifierComponent` for your own, such as lowering the hips to the lower foot. Modifiers run lowest `order` first.

## Another skeleton's clips

`AnimationRetargeter` rewrites a clip for a rig with other bone names, proportions and rest orientations.

```dart
final retargeter = AnimationRetargeter(
  source: RetargetRig.fromNode(library),
  target: RetargetRig.fromNode(hero),
);
final walk = retargeter.retarget(library.findAnimationByName('Walk')!);
```

Bones pair by `boneMap`, then by humanoid slot, then by name. `retargeter.report` says what was paired and what was lost.

## Timelines

A `SceneTimeline` choreographs cameras, nodes, clips and values.

```dart
final timeline = SceneTimeline()
  ..travel(camera, path, from: 0, to: 4, lookAt: Vector3(0, 1, 0))
  ..rotation(door, {1: shut, 2: open})
  ..clip(hero, wave, from: 2, to: 4, fade: 0.3)
  ..color(
    {3: red, 4: blue},
    get: () => paint.baseColorFactor,
    set: (value) => paint.baseColorFactor = value,
  )
  ..event(4, 'revealed');

scene.root.addComponent(
  SequenceDirectorComponent(
    sequences: [timeline.build('reveal')],
    autoplay: 'reveal',
  ),
);
```

Everything is a function of the time alone, so `seek` poses the scene at any moment.

### Playing it by scroll

Give the director a `clock` and it follows that in place of time, forward and back.

```dart
SequenceDirectorComponent(
  sequences: [timeline.build('story')],
  autoplay: 'story',
  clock: ScrollSequenceClock(scrollController),
  clockSmoothing: 0.1,
)
```

`AnimationSequenceClock` follows an `AnimationController`, and `ManualSequenceClock` stands where you put it. On a page with no Flutter, `BrowserScrollClock(section: element)` from `package:scene3d/browser.dart` follows the page through an element. Keep the canvas in view with `position: sticky` and give the element the height the story should scroll over, as `examples/web_standalone/web/scroll.html` does.

An on-demand view draws only while the clock moves.
