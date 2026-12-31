import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'dev_error.dart';

/// [value] with every non-finite number replaced by its name, since JSON has
/// no spelling for them.
@internal
Object? jsonSafe(Object? value) => switch (value) {
  final double number when !number.isFinite => number.toString(),
  final Map<Object?, Object?> map => {
    for (final entry in map.entries) '${entry.key}': jsonSafe(entry.value),
  },
  final Iterable<Object?> list => [for (final item in list) jsonSafe(item)],
  _ => value,
};

/// `[x, y, z]`.
@internal
List<double> vec3Json(Vector3 v) => [v.x, v.y, v.z];

/// `[x, y, z, w]`.
@internal
List<double> quaternionJson(Quaternion q) => [q.x, q.y, q.z, q.w];

/// The rotation as degrees about X, Y and Z, applied Y first, then X, then
/// Z. The inverse of [quaternionFromEulerDegrees].
@internal
List<double> eulerDegreesJson(Quaternion rotation) {
  final q = rotation.normalized();
  final x = q.x, y = q.y, z = q.z, w = q.w;
  final sinPitch = (-2 * (y * z - w * x)).clamp(-1.0, 1.0);
  final double pitch = math.asin(sinPitch);
  final double yaw;
  final double roll;
  if (sinPitch.abs() > 0.999999) {
    // Looking straight up or down, where yaw and roll turn one axis.
    yaw = math.atan2(-2 * (x * z - w * y), 1 - 2 * (y * y + z * z));
    roll = 0;
  } else {
    yaw = math.atan2(2 * (x * z + w * y), 1 - 2 * (x * x + y * y));
    roll = math.atan2(2 * (x * y + w * z), 1 - 2 * (x * x + z * z));
  }
  return [
    pitch * radians2Degrees,
    yaw * radians2Degrees,
    roll * radians2Degrees,
  ];
}

/// The rotation [eulerDegreesJson] writes as [degrees].
@internal
Quaternion quaternionFromEulerDegrees(Vector3 degrees) => Quaternion.euler(
  degrees.y * degrees2Radians,
  degrees.x * degrees2Radians,
  degrees.z * degrees2Radians,
);

/// Reads the arguments of one call, rejecting keys the method does not
/// declare so a misspelled argument is an error and not a silent default.
@internal
final class SceneDevArgs {
  /// Wraps [values] for the method [method].
  SceneDevArgs(this.method, this.values);

  final String method;
  final Map<String, Object?> values;

  /// Whether [name] was passed with a value.
  bool has(String name) => values[name] != null;

  Never _wrong(String name, String wanted) => throw SceneDevException(
    SceneDevException.invalidArgument,
    '$method: "$name" must be $wanted, got ${values[name]}.',
  );

  /// Throws `invalid_argument` naming a missing [name].
  Never missing(String name, {String? hint}) => throw SceneDevException(
    SceneDevException.invalidArgument,
    '$method needs "$name".',
    hint: hint,
  );

  /// The raw value of [name].
  Object? raw(String name) => values[name];

  /// The string [name], or null.
  String? string(String name) {
    final value = values[name];
    if (value == null) return null;
    if (value is String) return value;
    if (value is num || value is bool) return '$value';
    _wrong(name, 'a string');
  }

  /// The whole number [name], or null.
  int? integer(String name) {
    final value = values[name];
    if (value == null) return null;
    if (value is int) return value;
    if (value is double && value == value.roundToDouble()) return value.toInt();
    if (value is String) {
      final parsed = int.tryParse(value);
      if (parsed != null) return parsed;
    }
    _wrong(name, 'a whole number');
  }

  /// The number [name], or null.
  double? number(String name) {
    final value = values[name];
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value);
      if (parsed != null) return parsed;
    }
    _wrong(name, 'a number');
  }

  /// The boolean [name], or null.
  bool? boolean(String name) {
    final value = values[name];
    if (value == null) return null;
    if (value is bool) return value;
    if (value == 'true') return true;
    if (value == 'false') return false;
    _wrong(name, 'true or false');
  }

  /// The list of [length] numbers [name], or null.
  List<double>? numbers(String name, int length) {
    final value = values[name];
    if (value == null) return null;
    final list = numberList(value);
    if (list == null || list.length != length) {
      _wrong(name, 'a list of $length numbers');
    }
    return list;
  }
}

/// [value] as a list of doubles, or null when it is not a list of numbers.
@internal
List<double>? numberList(Object? value) {
  if (value is! List) return null;
  final result = <double>[];
  for (final item in value) {
    if (item is! num) return null;
    result.add(item.toDouble());
  }
  return result;
}
