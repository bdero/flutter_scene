/// Codec for the animation player component.
library;

import 'package:scene/scene.dart';
import 'package:scene/schema.dart';

import 'package:scene_3d/src/animation.dart' as engine;
import 'package:scene_3d/src/components/animation_player_component.dart';
import 'package:scene_3d/src/fscene/realize/declarative_codec.dart';
import 'package:scene_3d/src/fscene/realize/skin_animation.dart';
import 'package:scene_3d/src/components/animation_state_machine_component.dart';

/// Codec for [AnimationPlayerComponent]. The clip list realizes from the
/// document's animation clip resources once every node and component exists
/// (an afterRealize pass, since tracks bind by node name and property tracks
/// reach sibling components).
class AnimationPlayerCodec
    extends DeclarativeComponentCodec<AnimationPlayerComponent> {
  @override
  String get type => 'animationPlayer';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    doc: 'Plays animation clips on this node\'s subtree.',
    properties: propertySchema,
  );

  @override
  List<ComponentField<AnimationPlayerComponent>> get fields => [
    // Entries are embedded clip references or external `{asset, clip}`
    // library references (`buildExternalClipRef`); composition inlines the
    // external ones, so realize only ever sees embedded refs. No itemDef:
    // the two entry shapes coerce by shape.
    ComponentField(
      const ComponentPropertyDef(
        'clips',
        ComponentPropertyKind.list,
        doc:
            'The animation clips this player can play: clip resources, or '
            'external {asset, clip} references into an animation library '
            'file.',
      ),
      // Resolve live animations to the ids serializeScene wrote them under
      // (it emits clips before nodes for exactly this). `sourceClipIds` is
      // the fallback for a document round trip, where the ids still stand.
      read: (component, context) {
        final ids = <LocalId>[
          for (final animation in component.animations)
            if (context.serializedResources[animationSerializeKey(animation)]
                case final id?)
              id,
        ];
        final resolved =
            ids.length == component.animations.length && ids.isNotEmpty
            ? ids
            : component.sourceClipIds;
        return resolved.isEmpty
            ? null
            : ListValue([for (final id in resolved) ResourceRefValue(id)]);
      },
    ),
    ComponentField(
      const ComponentPropertyDef(
        'boneMap',
        ComponentPropertyKind.resourceRef,
        resourceKind: 'boneMap',
        doc:
            'A bone map applied to every clip, rebinding track names onto '
            'this rig.',
      ),
      read: (component, context) => component.sourceBoneMapId == null
          ? null
          : ResourceRefValue(component.sourceBoneMapId!),
    ),
    ComponentField.string(
      'autoplay',
      defaultValue: '',
      get: (c) => c.autoplay,
      set: (c, v) => c.autoplay = v,
      doc: 'The clip name to start playing on mount (empty for none).',
      optionsSource: ComponentOptionsSources.animationClipNames,
    ),
    ComponentField.number(
      'speed',
      defaultValue: 1.0,
      get: (c) => c.speed,
      set: (c, v) => c.speed = v,
      doc: 'Playback speed multiplier.',
    ),
    ComponentField.integer(
      'layer',
      defaultValue: 0,
      get: (c) => c.layer,
      set: (c, v) => c.layer = v,
      doc:
          'The layer this player blends on. A higher layer takes properties '
          'over from the animation sources below it.',
    ),
    ComponentField.number(
      'weight',
      defaultValue: 1.0,
      get: (c) => c.weight,
      set: (c, v) => c.weight = v,
      doc: 'Scales everything the player contributes, from 0 to 1.',
    ),
  ];

  @override
  AnimationPlayerComponent create(PropertyReader props) {
    final component = AnimationPlayerComponent();
    final clipIds = <LocalId>[
      if (props.value('clips') case ListValue(:final values))
        for (final value in values)
          if (value is ResourceRefValue) value.id,
    ];
    component.sourceClipIds = clipIds;
    final context = props.context;
    // Clips build once every node and component exists: transform tracks
    // resolve target names, and property tracks bind into sibling
    // components through the registry.
    final boneMapId = props.resourceId('boneMap');
    component.sourceBoneMapId = boneMapId;
    context.afterRealize.add(() {
      final registry = owner;
      if (registry != null) {
        component.player.propertyBinder = componentPropertyBinder(registry);
      }
      if (boneMapId != null) {
        final resource = context.document.resources[boneMapId];
        if (resource is BoneMapResource) {
          component.boneMap = resource.entries;
        }
      }
      final animations = <engine.Animation>[];
      final loops = <engine.Animation, engine.AnimationLoopBehavior>{};
      for (final id in clipIds) {
        final resource = context.document.resources[id];
        if (resource is! AnimationClipResource) continue;
        final animation = buildAnimationClip(
          context.document,
          resource,
          (nodeId) => context.resolveNode?.call(nodeId),
        );
        if (animation == null) continue;
        animations.add(animation);
        loops[animation] = loopBehaviorOf(resource.loop);
      }
      component.setAnimations(animations, loopBehaviors: loops);
    });
    return component;
  }
}

/// Codec for [AnimationStateMachineComponent]. The machine resource's
/// states realize their clips once every node and component exists
/// (afterRealize, same reasons as the player codec).
class AnimationStateMachineCodec
    extends DeclarativeComponentCodec<AnimationStateMachineComponent> {
  @override
  String get type => 'animationStateMachine';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    doc:
        'Evaluates an animation state machine (typed parameters, clip '
        'states, declarative transitions) on this node\'s subtree.',
    properties: propertySchema,
  );

  @override
  List<ComponentField<AnimationStateMachineComponent>> get fields => [
    ComponentField(
      const ComponentPropertyDef(
        'machine',
        ComponentPropertyKind.resourceRef,
        resourceKind: 'stateMachine',
        doc: 'The state machine resource this component evaluates.',
      ),
      read: (component, context) => component.sourceMachineId == null
          ? null
          : ResourceRefValue(component.sourceMachineId!),
    ),
    ComponentField.boolean(
      'autostart',
      defaultValue: true,
      get: (c) => c.autostart,
      set: (c, v) => c.autostart = v,
      doc: 'Enter the default state on mount.',
    ),
    ComponentField.integer(
      'layer',
      defaultValue: 0,
      get: (c) => c.layer,
      set: (c, v) => c.layer = v,
      doc:
          'The layer this machine blends on. A higher layer takes '
          'properties over from the animation sources below it.',
    ),
    ComponentField.number(
      'weight',
      defaultValue: 1.0,
      get: (c) => c.weight,
      set: (c, v) => c.weight = v,
      doc: 'Scales everything the machine contributes, from 0 to 1.',
    ),
  ];

  @override
  AnimationStateMachineComponent create(PropertyReader props) {
    final component = AnimationStateMachineComponent();
    final machineId = props.resourceId('machine');
    component.sourceMachineId = machineId;
    final context = props.context;
    context.afterRealize.add(() {
      final registry = owner;
      if (registry != null) {
        component.player.propertyBinder = componentPropertyBinder(registry);
      }
      if (machineId == null) return;
      final resource = context.document.resources[machineId];
      if (resource is! AnimationStateMachineResource) return;
      component.setMachine(
        defaultState: resource.defaultState,
        numberParameters: {
          for (final p in resource.parameters)
            if (p.kind == 'number')
              p.name: switch (p.defaultValue) {
                DoubleValue(:final value) => value,
                IntValue(:final value) => value.toDouble(),
                _ => 0.0,
              },
        },
        boolParameters: {
          for (final p in resource.parameters)
            if (p.kind == 'bool')
              p.name: switch (p.defaultValue) {
                BoolValue(:final value) => value,
                _ => false,
              },
        },
        triggerParameters: {
          for (final p in resource.parameters)
            if (p.kind == 'trigger') p.name,
        },
        states: [
          for (final state in resource.states)
            MachineStateRuntime(
              state.name,
              speed: state.speed,
              animation: state.clip == null
                  ? null
                  : switch (context.document.resources[state.clip!]) {
                      final AnimationClipResource clip => buildAnimationClip(
                        context.document,
                        clip,
                        (nodeId) => context.resolveNode?.call(nodeId),
                      ),
                      _ => null,
                    },
            ),
        ],
        transitions: [
          for (final transition in resource.transitions)
            MachineTransitionRuntime(
              from: transition.from,
              to: transition.to,
              duration: transition.duration,
              exitTime: transition.exitTime,
              priority: transition.priority,
              switchMode: switch (transition.switchMode) {
                'sync' => MachineSwitchMode.sync,
                'atEnd' => MachineSwitchMode.atEnd,
                _ => MachineSwitchMode.immediate,
              },
              conditions: [
                for (final condition in transition.conditions)
                  MachineConditionRuntime(
                    condition.param,
                    condition.op,
                    switch (condition.value) {
                      BoolValue(:final value) => value,
                      DoubleValue(:final value) => value,
                      IntValue(:final value) => value.toDouble(),
                      _ => true,
                    },
                  ),
              ],
            ),
        ],
      );
    });
    return component;
  }
}
