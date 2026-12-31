// What a build does when a material's own depth passes or velocity vertex
// variant fail to compile.

/// The entries [error] blames when each is in [droppable], or null when it
/// names any other entry or none.
Set<String>? entriesFailingOnlyIn(
  Object error,
  Set<String> droppable,
  Set<String> entryNames,
) {
  final text = '$error';
  final named = {
    for (final m in RegExp(r'"(\w+)"').allMatches(text)) m.group(1)!,
    for (final m in RegExp(r'^\s*(\w+):', multiLine: true).allMatches(text))
      m.group(1)!,
  }.intersection(entryNames);
  if (named.isEmpty || !droppable.containsAll(named)) return null;
  return named;
}

/// The materials whose own depth passes [error] blames, from
/// [depthSurfaceOwners] (depth-pass entry name to material entry name), or
/// null when it names any other entry or none.
///
/// A material without its own depth passes still draws, through the
/// engine's, so a build drops a failing material's depth passes rather than
/// failing. A cutout then casts and writes depth as solid geometry.
Set<String>? materialsFailingOnlyInDepthPasses(
  Object error,
  Map<String, String> depthSurfaceOwners,
  Set<String> entryNames,
) {
  final named = entriesFailingOnlyIn(
    error,
    depthSurfaceOwners.keys.toSet(),
    entryNames,
  );
  if (named == null) return null;
  return {for (final entry in named) depthSurfaceOwners[entry]!};
}

/// [sidecar] without the depth-pass entries, so the runtime keeps the
/// engine's depth shaders for the material (or skips prepass/shadows when
/// `writes_depth_override` was requested so proxy depth never disagrees).
Map<String, Object?> withoutDepthSurfaces(Map<String, Object?> sidecar) {
  final copy = Map<String, Object?>.of(sidecar)..remove('depth_surface');
  if (copy['writes_depth_override'] == true) {
    copy['depth_override_fallback'] = true;
  }
  return copy;
}

/// [sidecar] without its shadow transmission entry, so the material casts
/// only the flat tint it is given, or none.
Map<String, Object?> withoutShadowTransmission(Map<String, Object?> sidecar) =>
    Map<String, Object?>.of(sidecar)..remove('shadow_transmission');

/// The bundle entry of [sidecar]'s velocity vertex variant, or null when it
/// has none.
String? velocityVertexEntryName(Map<String, Object?> sidecar) =>
    switch (sidecar['vertex']) {
      {'velocity': final String entry} => entry,
      _ => null,
    };

/// [sidecar] without its velocity vertex variant, so the runtime keeps the
/// engine's motion vectors for the material, which follow its node and not
/// what its vertex stage adds.
Map<String, Object?> withoutVelocityVertex(Map<String, Object?> sidecar) {
  final copy = Map<String, Object?>.of(sidecar)
    ..remove('velocity_parameters')
    ..remove('vertex_reads_camera_position');
  if (copy['vertex'] case final Map vertex) {
    copy['vertex'] = Map<String, Object?>.of(vertex.cast())..remove('velocity');
  }
  return copy;
}
