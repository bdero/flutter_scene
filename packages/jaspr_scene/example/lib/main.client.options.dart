// dart format off
// ignore_for_file: type=lint

// GENERATED FILE, DO NOT MODIFY
// Generated with jaspr_builder

import 'package:jaspr/client.dart';

import 'package:jaspr_scene_example/components/spinning_scene.dart'
    deferred as _spinning_scene;

/// Default [ClientOptions] for use with your Jaspr project.
///
/// Use this to initialize Jaspr **before** calling [runApp].
///
/// Example:
/// ```dart
/// import 'main.client.options.dart';
///
/// void main() {
///   Jaspr.initializeApp(
///     options: defaultClientOptions,
///   );
///
///   runApp(...);
/// }
/// ```
ClientOptions get defaultClientOptions => ClientOptions(clients: _$clients);

// A top-level function, so hot reload picks up added or removed clients.
Map<String, ClientLoader> _$clients() => {
  'spinning_scene': ClientLoader(
    (p) => _spinning_scene.SpinningScene(),
    loader: _spinning_scene.loadLibrary,
    libraryId: kDebugMode
        ? 'package:jaspr_scene_example/components/spinning_scene.dart'
        : null,
  ),
};
