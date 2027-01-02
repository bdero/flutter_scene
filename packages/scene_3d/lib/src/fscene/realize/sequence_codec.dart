/// Compiling sequence resources for playback, and the codec of the
/// component that plays them.
library;

import 'package:scene/scene.dart';
import 'package:scene/schema.dart';

import 'package:scene_3d/src/animation.dart' as engine;
import 'package:scene_3d/src/animation/sequence.dart';
import 'package:scene_3d/src/components/animation_state_machine_component.dart'
    show MachineConditionRuntime;
import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/components/sequence_director_component.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/declarative_codec.dart';
import 'package:scene_3d/src/fscene/realize/skin_animation.dart';
import 'package:scene_3d/src/node.dart';

/// Compiles [resource] into a [Sequence], reading the clips and sequences it
/// places from [document] and finding live nodes through [resolveNode].
///
/// [registry] lets `component` blocks find the component they name. A
/// sequence placed inside itself is cut off where it comes round.
Sequence buildSequence(
  SceneDocument document,
  SequenceResource resource,
  Node? Function(LocalId id) resolveNode, {
  FsceneComponentRegistry? registry,
}) => _build(document, resource, resolveNode, registry, {});

Sequence _build(
  SceneDocument document,
  SequenceResource resource,
  Node? Function(LocalId id) resolveNode,
  FsceneComponentRegistry? registry,
  Set<LocalId> building,
) {
  building.add(resource.id);
  final rate = resource.frameRate;
  final duration = sequenceDuration(resource);

  // The sequence's own keys become one animation for each role, bound under
  // that role's node. A track with no target drives the role's node itself.
  final byRole = <String, List<AnimationTrackSpec>>{};
  for (final track in resource.tracks) {
    if (track is! SequenceCurveTrack || track.muted) continue;
    (byRole[track.role] ??= []).add(track.spec);
  }
  final curves = <String, engine.Animation>{};
  for (final entry in byRole.entries) {
    final animation = buildAnimationClip(
      document,
      AnimationClipResource(
        resource.id,
        name: '${resource.name} ${entry.key}',
        frameRate: rate,
        duration: duration,
        loop: AnimationLoopMode.once,
        tracks: entry.value,
      ),
      resolveNode,
    );
    if (animation != null) curves[entry.key] = animation;
  }

  engine.ScalarCurve? curveOf(List<ScalarKey>? keys) => keys == null
      ? null
      : compileScalarLane(ScalarCurveLane('', keys: keys), rate);

  final lanes = <SequenceLane>[];
  for (final track in resource.tracks) {
    if (track is! SequenceBlockTrack || track.muted) continue;
    final kind = switch (track.kind) {
      SequenceBlockKinds.clip => SequenceLaneKind.clip,
      SequenceBlockKinds.sequence => SequenceLaneKind.sequence,
      SequenceBlockKinds.camera => SequenceLaneKind.camera,
      SequenceBlockKinds.component => SequenceLaneKind.component,
      _ => SequenceLaneKind.other,
    };
    final spans = <SequenceSpan>[];
    for (final block in track.blocks) {
      final placed = block.resource == null
          ? null
          : document.resources[block.resource!];
      spans.add(
        SequenceSpan(
          id: block.id,
          start: rate.secondsAt(block.start.frame),
          duration: rate.secondsAt(block.duration),
          sourceOffset: rate.secondsAt(block.sourceOffset),
          timeScale: block.timeScale,
          remap: curveOf(block.remap),
          loop: block.loop,
          weight: block.weight,
          weightCurve: curveOf(block.weightCurve),
          fadeIn: rate.secondsAt(block.fadeIn),
          fadeOut: rate.secondsAt(block.fadeOut),
          animation:
              kind == SequenceLaneKind.clip && placed is AnimationClipResource
              ? buildAnimationClip(document, placed, resolveNode)
              : null,
          sequence:
              kind == SequenceLaneKind.sequence &&
                  placed is SequenceResource &&
                  !building.contains(placed.id)
              ? _build(document, placed, resolveNode, registry, building)
              : null,
          component: block.component,
        ),
      );
    }
    spans.sort((a, b) => a.start.compareTo(b.start));
    lanes.add(SequenceLane(role: track.role, kind: kind, spans: spans));
  }
  building.remove(resource.id);

  return Sequence(
    name: resource.name,
    duration: rate.secondsAt(duration),
    framesPerSecond: rate.framesPerSecond,
    actors: [
      for (final role in resource.roles)
        SequenceActor(
          role.name,
          node: role.node == null ? null : resolveNode(role.node!),
        ),
    ],
    curves: curves,
    lanes: lanes,
    points: [
      for (final marker in resource.markers)
        SequencePoint(
          name: marker.name,
          time: rate.secondsAt(marker.time.frame),
          kind: marker.kind,
          payload: marker.payload,
          target: marker.target,
          skip: marker.skip,
          conditions: [
            for (final condition in marker.conditions)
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
    componentResolver: registry == null
        ? null
        : (node, type) {
            final codec = registry.codecFor(type);
            if (codec == null) return null;
            for (final component in node.getComponents<Component>()) {
              final claimed = codec is DeclarativeComponentCodec
                  ? codec.claims(component)
                  : component.runtimeType == codec.componentType;
              if (claimed && component is SequenceTimeDriven) {
                return component as SequenceTimeDriven;
              }
            }
            return null;
          },
  );
}

/// Codec for [SequenceDirectorComponent]. Its sequences compile from the
/// document's sequence resources once every node and component exists,
/// since roles bind to nodes and tracks reach components.
class SequenceDirectorCodec
    extends DeclarativeComponentCodec<SequenceDirectorComponent> {
  @override
  String get type => 'sequenceDirector';

  @override
  ComponentSchema get schema => ComponentSchema(
    type,
    doc:
        'Plays sequences, timelines of keys, clips, camera cuts and markers, '
        'on the nodes their roles are bound to.',
    properties: propertySchema,
  );

  @override
  List<ComponentField<SequenceDirectorComponent>> get fields => [
    ComponentField(
      const ComponentPropertyDef(
        'sequences',
        ComponentPropertyKind.list,
        itemDef: ComponentPropertyDef(
          'sequence',
          ComponentPropertyKind.resourceRef,
          resourceKind: 'sequence',
        ),
        doc: 'The sequence resources this director can play.',
      ),
      read: (component, context) => component.sourceSequenceIds.isEmpty
          ? null
          : ListValue([
              for (final id in component.sourceSequenceIds)
                ResourceRefValue(id),
            ]),
    ),
    ComponentField.string(
      'autoplay',
      defaultValue: '',
      get: (c) => c.autoplay,
      set: (c, v) => c.autoplay = v,
      doc: 'The name of the sequence to play on mount (empty for none).',
    ),
    ComponentField.number(
      'speed',
      defaultValue: 1.0,
      get: (c) => c.speed,
      set: (c, v) => c.speed = v,
      doc: 'Playback speed multiplier.',
    ),
    ComponentField.enumString(
      'endBehavior',
      values: SequenceEndBehavior.values,
      defaultValue: SequenceEndBehavior.hold,
      get: (c) => c.endBehavior,
      set: (c, v) => c.endBehavior = v,
      doc:
          'What happens at the end of a sequence: hold the last frame, '
          'release the nodes, or loop.',
    ),
    ComponentField.integer(
      'layer',
      defaultValue: 100,
      get: (c) => c.layer,
      set: (c, v) => c.layer = v,
      doc:
          'The layer the director blends on. A higher layer takes '
          'properties over from the animation sources below it.',
    ),
    ComponentField.number(
      'weight',
      defaultValue: 1.0,
      get: (c) => c.weight,
      set: (c, v) => c.weight = v,
      doc: 'Scales everything the director contributes, from 0 to 1.',
    ),
  ];

  @override
  SequenceDirectorComponent create(PropertyReader props) {
    final component = SequenceDirectorComponent();
    final ids = <LocalId>[
      if (props.value('sequences') case ListValue(:final values))
        for (final value in values)
          if (value is ResourceRefValue) value.id,
    ];
    component.sourceSequenceIds = ids;
    final context = props.context;
    context.afterRealize.add(() {
      final registry = owner;
      if (registry != null) {
        component.player.propertyBinder = componentPropertyBinder(registry);
      }
      component.setSequences([
        for (final id in ids)
          if (context.document.resources[id] case final SequenceResource r)
            buildSequence(
              context.document,
              r,
              (nodeId) => context.resolveNode?.call(nodeId),
              registry: registry,
            ),
      ]);
    });
    return component;
  }
}
