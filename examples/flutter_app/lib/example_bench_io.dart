import 'dart:io';
import 'dart:typed_data';

/// A setting of an example's measured run, read from the environment so one
/// build can run several ways.
String? benchSetting(String name) => Platform.environment[name];

/// Writes a capture the example took of itself as [name] in the temporary
/// directory, which a sandboxed app can always write to, and returns where.
String writeBenchCapture(String name, Uint8List png) {
  final file = File('${Directory.systemTemp.path}/$name');
  file.writeAsBytesSync(png);
  return file.path;
}

/// Ends the process once a measured run is done.
void quitBench() => exit(0);
