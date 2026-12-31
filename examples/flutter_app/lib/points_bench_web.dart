import 'dart:typed_data';

/// The web has no environment to read settings from.
String? pointsSetting(String name) => null;

/// The web has no file to write a capture to.
String writePointsCapture(String name, Uint8List png) => name;

/// A page does not end itself.
void quitPointsBench() {}
