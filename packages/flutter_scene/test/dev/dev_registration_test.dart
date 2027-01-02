@TestOn('vm')
library;

import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_service.dart';

import 'dev_test_support.dart';

Future<developer.ServiceExtensionResponse> _unused(
  String method,
  Map<String, String> parameters,
) async => developer.ServiceExtensionResponse.result('{}');

// Registering a name twice throws, which is the one way to see from inside
// the process whether the service registered it.
bool _isRegistered(String name) {
  try {
    developer.registerExtension(name, _unused);
    return false;
  } on ArgumentError {
    return true;
  }
}

void main() {
  useIdleGpuBackend();

  test('a scene registers every method once, unless the switch is off', () {
    const prefix = SceneDevService.extensionPrefix;
    SceneDevService.enabled = false;
    Scene().dispose();
    // The probe takes the name it asks about, so it asks about one.
    expect(_isRegistered('${prefix}hello'), isFalse);

    SceneDevService.enabled = true;
    // Twice, and a second registration of one name would throw.
    Scene().dispose();
    Scene().dispose();
    for (final method in dev.methods) {
      expect(
        _isRegistered('$prefix${method.name}'),
        isTrue,
        reason: method.name,
      );
    }
    expect(dev.methods.length, greaterThan(10));
  });

  test('the engine version matches the package', () {
    // The suite runs from the engine package's directory.
    final pubspec = [
      File('pubspec.yaml'),
      File('../scene_3d/pubspec.yaml'),
    ].firstWhere((file) => file.existsSync()).readAsStringSync();
    expect(pubspec, contains('name: scene_3d'));
    final version = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(sceneDevEngineVersion, version);
  });
}
