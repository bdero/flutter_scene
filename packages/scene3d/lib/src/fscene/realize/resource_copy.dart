/// Copies a resource (and the payload chunks it references) from one document
/// into another, preserving ids. Used by the scene serializer to rebuild a
/// document's resource pool from the resources a live graph was realized from.
///
/// This layer is GPU-free: it moves [ResourceSpec]s and [PayloadSpec]s (bytes
/// included), not live GPU objects.
library;

import 'package:scene/scene.dart';

/// Copies resource [resourceId] from [source] into [dest], keeping its id, and
/// returns that id. Idempotent: a resource (or payload) already present in
/// [dest] is left as is, so a resource shared by several meshes copies once.
///
/// Referenced payload chunks are copied with their bytes, and a material's
/// referenced texture resources are copied recursively.
LocalId copyResourceInto(
  SceneDocument dest,
  SceneDocument source,
  LocalId resourceId,
) {
  if (dest.resource(resourceId) != null) return resourceId;
  final res = source.resource(resourceId);
  if (res == null) {
    throw FsceneFormatException('Source has no resource $resourceId to copy');
  }
  switch (res) {
    case GeometryResource(
      :final vertices,
      :final indices,
      :final procedural,
      :final bounds,
      :final topology,
      :final legacyWinding,
      :final legacyLeftHanded,
      :final morphTargets,
    ):
      if (vertices != null) _copyPayload(dest, source, vertices);
      if (indices != null) _copyPayload(dest, source, indices);
      if (morphTargets != null) _copyPayload(dest, source, morphTargets.deltas);
      dest.addResource(
        GeometryResource(
          resourceId,
          vertices: vertices,
          indices: indices,
          procedural: procedural,
          topology: topology,
          bounds: bounds,
          legacyWinding: legacyWinding || source.formatVersion < 5,
          legacyLeftHanded: legacyLeftHanded || source.formatVersion < 6,
          morphTargets: morphTargets,
        ),
      );
    case TextureResource(:final payload, :final asset):
      if (payload != null) _copyPayload(dest, source, payload);
      dest.addResource(
        TextureResource(resourceId, payload: payload, asset: asset),
      );
    case RenderTextureResource(
      :final width,
      :final height,
      :final update,
      :final intervalMilliseconds,
      :final filter,
      :final wrap,
    ):
      dest.addResource(
        RenderTextureResource(
          resourceId,
          width: width,
          height: height,
          update: update,
          intervalMilliseconds: intervalMilliseconds,
          filter: filter,
          wrap: wrap,
        ),
      );
    case MaterialResource(
      :final type,
      :final name,
      :final properties,
      :final asset,
    ):
      for (final value in properties.values) {
        if (value is! ResourceRefValue) continue;
        final referenced = source.resource(value.id);
        if (referenced is TextureResource ||
            referenced is RenderTextureResource) {
          copyResourceInto(dest, source, value.id);
        }
      }
      dest.addResource(
        MaterialResource(
          resourceId,
          type: type,
          name: name,
          properties: Map<String, PropertyValue>.of(properties),
          asset: asset,
        ),
      );
    case BoneMapResource():
      dest.addResource(res.copyWith(id: resourceId));
    case AnimationStateMachineResource():
      for (final state in res.states) {
        final clip = state.clip;
        if (clip != null && source.resource(clip) is AnimationClipResource) {
          copyResourceInto(dest, source, clip);
        }
      }
      dest.addResource(remapStateMachine(res, (id) => id));
    case SequenceResource():
      for (final track in res.tracks) {
        if (track is! SequenceBlockTrack) continue;
        for (final block in track.blocks) {
          final placed = block.resource;
          if (placed != null && source.resource(placed) != null) {
            copyResourceInto(dest, source, placed);
          }
        }
      }
      dest.addResource(remapSequence(res, (id) => id));
    case AnimationClipResource():
      for (final track in res.tracks) {
        if (track.data case SampledTrackData(
          :final timeline,
          :final keyframes,
          :final inTangents,
          :final outTangents,
        )) {
          _copyPayload(dest, source, timeline);
          _copyPayload(dest, source, keyframes);
          if (inTangents != null) _copyPayload(dest, source, inTangents);
          if (outTangents != null) _copyPayload(dest, source, outTangents);
        }
      }
      dest.addResource(remapAnimationClip(res, (id) => id));
    case EnvironmentResource():
      // No payloads or resource refs to follow; copy the look fields. The sky
      // specs are shared by reference, matching how a material's property
      // values are copied.
      dest.addResource(
        EnvironmentResource(
          resourceId,
          name: res.name,
          environment: res.environment,
          environmentIntensity: res.environmentIntensity,
          exposure: res.exposure,
          toneMapping: res.toneMapping,
          agxWhite: res.agxWhite,
          agxContrast: res.agxContrast,
          environmentRotationY: res.environmentRotationY,
          environmentMirrorZ: res.environmentMirrorZ,
          radianceCubeSize: res.radianceCubeSize,
          skybox: res.skybox,
          skyEnvironment: res.skyEnvironment,
          effects: EnvironmentEffectsSpec.copy(res.effects),
          overridesEffects: res.overridesEffects,
        ),
      );
  }
  return resourceId;
}

void _copyPayload(SceneDocument dest, SceneDocument source, LocalId id) {
  if (dest.payload(id) != null) return;
  final p = source.payload(id);
  if (p == null) {
    throw FsceneFormatException('Source has no payload $id to copy');
  }
  dest.addPayload(
    PayloadSpec(
      id,
      encoding: p.encoding,
      layout: p.layout,
      format: p.format,
      width: p.width,
      height: p.height,
      length: p.length,
      bytes: p.bytes,
    ),
  );
}
