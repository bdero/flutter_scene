// The editor builds its theme from material_ui, a separate copy of the
// Material library, so a file importing flutter/material.dart resolves
// Theme, ScaffoldMessenger, and dialogs against a tree the app never
// provides. That compiles and only fails at runtime (unthemed widgets, a
// missing-ancestor throw), so it is guarded here instead.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('editor code imports material_ui, never flutter/material', () {
    final offenders = <String>[];
    for (final root in ['lib', '../../apps/flutter_scene_editor_app/lib']) {
      final dir = Directory(root);
      if (!dir.existsSync()) continue;
      for (final file in dir.listSync(recursive: true)) {
        if (file is! File || !file.path.endsWith('.dart')) continue;
        if (file.readAsStringSync().contains(
          "import 'package:flutter/material.dart'",
        )) {
          offenders.add(file.path);
        }
      }
    }
    expect(offenders, isEmpty, reason: 'import package:material_ui instead');
  });
}
