// Describes a build's shader plan in words, for the report command.

/// What the last build of [plan] (a `shader_plan.json`) found and built, as
/// lines of text.
String describeShaderPlan(Map<String, Object?> plan) {
  final out = StringBuffer();
  final app = plan['app'];
  final target = plan['target'];
  out.writeln(
    'Shader plan${app is String ? ' for $app' : ''}'
    '${target is String ? ' ($target)' : ''}',
  );

  if (plan['error'] case final String error) {
    out
      ..writeln()
      ..writeln(
        'No variants were built, so the app draws with the generic shaders.',
      )
      ..writeln('  $error');
    return out.toString();
  }

  final definitions = _maps(plan['definitions']);
  out
    ..writeln()
    ..writeln('Material definitions (${definitions.length})');
  for (final definition in definitions) {
    final features = definition['features'];
    out.writeln(
      '  ${definition['source']}  '
      '${features is List ? (features.isEmpty ? 'no features' : features.join(', ')) : 'features not constant'}',
    );
  }

  final sceneFeatures = _strings(plan['scene_features']);
  out
    ..writeln()
    ..writeln('Scene features the app can turn on (${sceneFeatures.length})');
  if (sceneFeatures.isNotEmpty) out.writeln('  ${sceneFeatures.join(', ')}');

  final declared = plan['declared_scene_features'];
  if (declared is List && declared.isNotEmpty) {
    out
      ..writeln()
      ..writeln(
        'Scene feature sets the app declared (${declared.length}), which '
        'the variants are built for',
      );
    for (final features in declared) {
      final names = _strings(features);
      out.writeln('  ${names.isEmpty ? 'none' : names.join(', ')}');
    }
  }

  final loads = _maps(plan['loads']);
  if (loads.isNotEmpty) {
    out
      ..writeln()
      ..writeln('Content loads (${loads.length})');
    for (final load in loads) {
      final path = load['path'];
      out.writeln(
        '  ${load['function']}  '
        '${path is String ? path : 'path not constant'}'
        '${load['read'] == true ? '' : '  (not read)'}',
      );
    }
  }

  final leftOut = shaderPlanLeftOut(plan);
  final variants = [
    for (final variant in _maps(plan['variants']))
      if (!leftOut.containsKey(variant['entry'])) variant,
  ];
  out.writeln();
  if (variants.isEmpty) {
    out.writeln(
      'No variants built. The generic ones already fit what the app can '
      'draw.',
    );
  } else {
    out.writeln('Variants built (${variants.length})');
    for (final variant in variants) {
      out.writeln(
        '  ${variant['entry']}  ${_strings(variant['features']).join(', ')}',
      );
    }
  }

  if (leftOut.isNotEmpty) {
    out
      ..writeln()
      ..writeln(
        'Variants left out (${leftOut.length}), whose draws use the generic '
        'shaders',
      );
    for (final MapEntry(:key, :value) in leftOut.entries) {
      out.writeln('  $key  ${value.join('; ')}');
    }
  }

  final notes = _strings(plan['notes']);
  if (notes.isNotEmpty) {
    out
      ..writeln()
      ..writeln('Not seen by the build (${notes.length})');
    for (final note in notes) {
      out.writeln('  $note');
    }
  }
  return out.toString();
}

/// What [plan] says the build could not see, which widened it. Empty for a
/// plan that covers everything the app can draw.
List<String> shaderPlanNotes(Map<String, Object?> plan) => [
  if (plan['error'] case final String error) error,
  ..._strings(plan['notes']),
];

/// The variants [plan] names that the build left out of the app, each with
/// why. Their draws use the generic shaders.
Map<String, List<String>> shaderPlanLeftOut(Map<String, Object?> plan) => {
  for (final entry in _maps(plan['left_out']))
    if (entry['entry'] case final String name)
      name: _strings(entry['problems']),
};

List<Map<String, Object?>> _maps(Object? value) => [
  if (value is List)
    for (final entry in value)
      if (entry is Map) entry.cast<String, Object?>(),
];

List<String> _strings(Object? value) => [
  if (value is List) ...value.whereType<String>(),
];
