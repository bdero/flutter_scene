/// Tracks where a live, GPU-backed resource was realized from, so the scene
/// serializer can recover the originating resource (and its payload chunks)
/// without reading bytes back off the GPU.
///
/// When the [ResourceRealizer] builds a [Geometry], [Material], or texture, it
/// stamps the live object with the source document and resource id. The mesh
/// codec reads that stamp back at serialize time and copies the resource into
/// the destination document. The stamp lives on the object itself (via an
/// [Expando]), so it survives for as long as the realized object does.
library;

import 'package:scene/scene.dart';
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/resource_copy.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// The document and resource id a live object was realized from.
class ResourceOrigin {
  /// Records that a live object came from [resourceId] in [document].
  ResourceOrigin(this.document, this.resourceId);

  /// The document the resource was realized from.
  final SceneDocument document;

  /// The realized resource's id within [document].
  final LocalId resourceId;
}

final Expando<ResourceOrigin> _origins = Expando<ResourceOrigin>(
  'fscene.resourceOrigin',
);

/// Stamps [live] (a realized geometry, material, or texture) with the
/// [document] and [resourceId] it was built from, and returns it.
T tagResourceOrigin<T extends Object>(
  T live,
  SceneDocument document,
  LocalId resourceId,
) {
  _origins[live] = ResourceOrigin(document, resourceId);
  return live;
}

/// The origin stamped on [live] by [tagResourceOrigin], or null if it was not
/// produced by the realizer.
ResourceOrigin? resourceOrigin(Object live) => _origins[live];

/// Copies the resource [texture] was realized from into [context]'s document
/// and returns its id. A texture uploaded by hand carries no source, so it
/// is written from [SerializeContext.textureSnapshots] when the caller read
/// its pixels back, and is otherwise noted in
/// [SerializeContext.unresolvedTextures] and returns null.
LocalId? serializeTexture(gpu.Texture texture, SerializeContext context) {
  final origin = resourceOrigin(texture);
  if (origin != null) {
    return copyResourceInto(
      context.document,
      origin.document,
      origin.resourceId,
    );
  }
  final cached = context.serializedResources[texture];
  if (cached != null) return cached;
  final snapshot = context.textureSnapshots[texture];
  if (snapshot == null) {
    context.unresolvedTextures?.add(texture);
    return null;
  }
  final document = context.document;
  final payload = document.addPayload(
    PayloadSpec(
      document.newId(),
      encoding: PayloadEncoding.image,
      format: 'rgba8',
      width: snapshot.width,
      height: snapshot.height,
      length: snapshot.rgba.length,
      bytes: snapshot.rgba,
    ),
  );
  final id = document
      .addResource(TextureResource(document.newId(), payload: payload.id))
      .id;
  context.serializedResources[texture] = id;
  return id;
}
