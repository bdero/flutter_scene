import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

/// How bright a light is in each direction, as luminaire makers measure it,
/// be it a narrow beam, a batwing, or a wall washer that throws to one side.
///
/// Give one to `PointLight.profile` or `SpotLight.profile`. Directions are two
/// angles in radians. The polar angle runs from the light's axis (0, straight
/// down for a point light, `SpotLight.direction` for a spot) to its opposite
/// (pi). The azimuth runs around the axis, counterclockwise seen from behind
/// the light. With the axis straight down, 0 is the node's +Z and pi / 2 its
/// +X. Turn the node to aim a lopsided light.
///
/// Intensities are relative. With a peak of 1, the light's `intensity` is its
/// brightness in the brightest direction.
///
/// A profile does not change once made. Lights that share one share its packed
/// copy, so make one per kind of lamp and reuse it.
/// {@category Lighting and environment}
class LightProfile {
  /// A profile that is the same all around the axis, with [intensities] at
  /// evenly spaced polar angles from the axis (the first) to its opposite (the
  /// last).
  factory LightProfile(List<double> intensities) {
    if (intensities.isEmpty) {
      throw ArgumentError.value(
        intensities,
        'intensities',
        'Must not be empty',
      );
    }
    final last = intensities.length - 1;
    return LightProfile.grid(
      polarAngles: [
        for (var i = 0; i <= last; i++) last == 0 ? 0.0 : math.pi * i / last,
        if (last == 0) math.pi,
      ],
      azimuthAngles: const [0.0],
      intensities: [...intensities, if (last == 0) intensities.single],
    );
  }

  /// A profile measured at every pair of [polarAngles] and [azimuthAngles],
  /// both ascending and in radians.
  ///
  /// [intensities] lists all polar angles of the first azimuth, then those of
  /// the next. Directions outside the polar angles are dark. The azimuths are
  /// in 0 to 2 pi, without repeating 0 at 2 pi, and the last blends into the
  /// first.
  LightProfile.grid({
    required List<double> polarAngles,
    required List<double> azimuthAngles,
    required List<double> intensities,
  }) : _polar = Float64List.fromList(polarAngles),
       _azimuth = Float64List.fromList(azimuthAngles),
       _values = Float64List.fromList(intensities) {
    if (!_ascends(_polar) || _polar.first < 0 || _polar.last > math.pi + 1e-6) {
      throw ArgumentError.value(
        polarAngles,
        'polarAngles',
        'Must ascend within 0 to pi',
      );
    }
    if (!_ascends(_azimuth) ||
        _azimuth.first < 0 ||
        _azimuth.last >= 2 * math.pi) {
      throw ArgumentError.value(
        azimuthAngles,
        'azimuthAngles',
        'Must ascend within 0 to 2 pi, exclusive',
      );
    }
    if (_values.length != _polar.length * _azimuth.length ||
        _values.any((v) => !v.isFinite || v < 0)) {
      throw ArgumentError.value(
        intensities,
        'intensities',
        'Must hold one finite value of at least 0 per pair of angles',
      );
    }
  }

  /// Reads the text of an IES file (IES LM-63, any edition), scaled to a peak
  /// of 1.
  ///
  /// A horizontal angle of the file is the same azimuth here, so the file's
  /// 0 degree plane lies on azimuth 0 and its 90 degree plane on pi / 2. The
  /// file's lumens, wattage, and lamp size are not used, nor is its `TILT`
  /// table.
  ///
  /// Throws a [FormatException] for text that is not an IES file, is cut short,
  /// or was measured in the floodlight types A and B rather than type C.
  factory LightProfile.fromIes(String source) => _readIes(source);

  final Float64List _polar;
  final Float64List _azimuth;
  final Float64List _values;

  /// Whether the light is the same all around its axis. Such a profile costs
  /// less memory and fewer texture reads.
  late final bool isRound = () {
    final n = _polar.length;
    final peak = _values.reduce(math.max);
    for (var i = n; i < _values.length; i++) {
      if ((_values[i] - _values[i % n]).abs() > peak * 1e-3) return false;
    }
    return true;
  }();

  /// The relative intensity at [polar] from the axis and [azimuth] around it,
  /// in radians, interpolated between the measured angles.
  double intensityAt(double polar, [double azimuth = 0.0]) {
    // An angle worked out from another can land a rounding error outside.
    if (polar < _polar.first - 1e-6 || polar > _polar.last + 1e-6) return 0.0;
    final (p0, p1, pf) = _between(_polar, polar);
    double column(int a) {
      final base = a * _polar.length;
      return _values[base + p0] +
          (_values[base + p1] - _values[base + p0]) * pf;
    }

    final count = _azimuth.length;
    if (count == 1) return column(0);
    const turn = 2 * math.pi;
    final angle = azimuth % turn;
    // The measured azimuths on either side, across 0 past the last one.
    final inside = angle >= _azimuth.first && angle < _azimuth.last;
    final a1 = inside ? _between(_azimuth, angle).$1 : count - 1;
    double at(int a) => _azimuth[a % count] + turn * (a / count).floor();
    final from = at(a1);
    final width = at(a1 + 1) - from;
    final t = ((angle - from) % turn) / width;

    // A smooth curve through them (a monotone cubic), since straight lines show
    // on a nearby wall as folds at every measured azimuth.
    final v1 = column(a1);
    final v2 = column((a1 + 1) % count);
    double slope(int a) {
      final before = at(a) - at(a - 1);
      final after = at(a + 1) - at(a);
      final value = column(a % count);
      final rise = (value - column((a - 1) % count)) / before;
      final next = (column((a + 1) % count) - value) / after;
      if (rise * next <= 0) return 0.0;
      final w0 = 2 * after + before;
      final w1 = after + 2 * before;
      return (w0 + w1) / (w0 / rise + w1 / next);
    }

    final u = 1 - t;
    return v1 * u * u * (1 + 2 * t) +
        v2 * t * t * (3 - 2 * t) +
        width * t * u * (slope(a1) * u - slope(a1 + 1) * t);
  }

  /// The samples the shader reads, [kProfilePolarSamples] for each of
  /// [kProfileAzimuthSamples] azimuths, or for one when it [isRound].
  @internal
  late final Float32List packed = isRound
      ? _pack(1, (polar, _) => intensityAt(polar))
      : _pack(kProfileAzimuthSamples, intensityAt);

  /// [packed] averaged around the axis.
  @internal
  late final Float32List packedRound = isRound
      ? packed
      : _pack(1, (polar, _) {
          var sum = 0.0;
          for (var a = 0; a < kProfileAzimuthSamples; a++) {
            sum += intensityAt(polar, 2 * math.pi * a / kProfileAzimuthSamples);
          }
          return sum / kProfileAzimuthSamples;
        });

  static Float32List _pack(
    int azimuths,
    double Function(double polar, double azimuth) at,
  ) => Float32List.fromList([
    for (var a = 0; a < azimuths; a++)
      for (var i = 0; i < kProfilePolarSamples; i++)
        at(profilePolarAngle(i), 2 * math.pi * a / azimuths),
  ]);

  // The neighbours of [x] in the ascending [list], and how far it is between
  // them.
  static (int, int, double) _between(Float64List list, double x) {
    var low = 0;
    var high = list.length - 1;
    if (x <= list[low]) return (low, low, 0.0);
    if (x >= list[high]) return (high, high, 0.0);
    while (high - low > 1) {
      final middle = (low + high) >> 1;
      if (list[middle] <= x) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return (low, high, (x - list[low]) / (list[high] - list[low]));
  }

  static bool _ascends(Float64List list) {
    if (list.isEmpty || !list.first.isFinite) return false;
    for (var i = 1; i < list.length; i++) {
      if (!(list[i] > list[i - 1]) || !list[i].isFinite) return false;
    }
    return true;
  }
}

/// The polar samples of a packed profile, spaced by [profilePolarAngle]. Keep
/// in sync with `kProfilePolarSamples` in `light_profile.glsl`.
@internal
const int kProfilePolarSamples = 96;

/// The evenly spaced azimuths of a packed profile that is not round. Keep in
/// sync with `kProfileAzimuthSamples` in `light_profile.glsl`.
@internal
const int kProfileAzimuthSamples = 32;

/// The polar angle of packed sample [i]. The samples lie closest together at
/// both ends of the axis (0.3 degrees apart, against 3 at the sides), where a
/// narrow beam needs them. `LightProfileIntensity` in
/// `light_profile.glsl` inverts this.
@internal
double profilePolarAngle(int i) {
  final u = i / (kProfilePolarSamples - 1);
  final fromEnd = math.pi / 2 * math.pow(2 * math.min(u, 1 - u), 1.5);
  return u < 0.5 ? fromEnd : math.pi - fromEnd;
}

// TODO(light-profile-mirror): a mirrored node (negative determinant) turns
// the frame without mirroring the azimuths, so a lopsided profile keeps its
// handedness. Pass the sign to the shader and negate its sideways axis.
/// The world axis and azimuth 0 of a profile on a node with [rotation], for a
/// light aimed along the local [direction]. Azimuth 0 is the node's +Z for a
/// light aimed along -Y, and turns with the aim.
@internal
({Vector3 axis, Vector3 front}) lightProfileFrame(
  Matrix3 rotation,
  Vector3 direction,
) {
  final aim = direction.normalized();
  // The shortest turn from -Y to the aim, applied to +Z.
  final front = Vector3(0.0, 0.0, 1.0);
  final cosine = -aim.y;
  if (cosine > -0.9999) {
    final turn = Vector3(0.0, -1.0, 0.0).cross(aim);
    final along = turn.z / (1.0 + cosine);
    front
      ..setFrom(turn.cross(front) + turn * along)
      ..z += cosine;
  }
  final axis = (rotation * aim)..normalize();
  final worldFront = rotation * front;
  return (
    axis: axis,
    front: (worldFront - axis * axis.dot(worldFront))..normalize(),
  );
}

LightProfile _readIes(String source) {
  Never fail(String why) =>
      throw FormatException('Not a usable IES file: $why');

  final tilt = RegExp(
    r'^[ \t]*TILT[ \t]*=[ \t]*([^\r\n]*)',
    multiLine: true,
    caseSensitive: false,
  ).firstMatch(source);
  if (tilt == null) fail('it has no TILT line');

  final words = source
      .substring(tilt.end)
      .split(RegExp(r'[\s,]+'))
      .where((word) => word.isNotEmpty)
      .iterator;
  double next() {
    if (!words.moveNext()) fail('it is cut short');
    final value = double.tryParse(words.current);
    if (value == null || !value.isFinite) {
      fail('"${words.current}" is not a number');
    }
    return value;
  }

  List<double> read(int count) => [for (var i = 0; i < count; i++) next()];
  int count(double value) {
    if (value < 1 || value > 10000 || value != value.roundToDouble()) {
      fail('it lists $value angles');
    }
    return value.toInt();
  }

  if (tilt.group(1)!.trim().toUpperCase() == 'INCLUDE') {
    next();
    read(2 * count(next()));
  }
  // Lamps, lumens, multiplier, vertical and horizontal angle counts,
  // photometric type, units, width, length, height, then the ballast factor, a
  // reserved value, and the watts.
  final lamp = read(13);
  final verticals = count(lamp[3]);
  final horizontals = count(lamp[4]);
  // TODO(light-profile-ies-types): read photometric types A and B, which
  // floodlights and vehicle lamps use, by resampling their grids onto polar
  // and azimuth angles.
  if (lamp[5] != 1) fail('only photometric type C is supported');

  final vertical = read(verticals);
  final horizontal = read(horizontals);
  bool ascends(List<double> list) =>
      Iterable.generate(list.length - 1).every((i) => list[i + 1] > list[i]);
  if (!ascends(vertical) || vertical.first < 0 || vertical.last > 180) {
    fail('its vertical angles do not ascend within 0 to 180');
  }
  if (!ascends(horizontal)) fail('its horizontal angles do not ascend');

  // IES LM-63 counts type C horizontal angles counterclockwise in the
  // horizontal plane. Read from above a luminaire that shines down, as
  // lighting tools read it, that is the way azimuths turn here, so a
  // horizontal angle is its azimuth unchanged.
  //
  // A lamp with symmetry lists part of the way around. The rest mirrors it.
  final first = horizontal.first;
  final last = horizontal.last;
  final List<double> Function(double) mirrors;
  if (horizontals == 1) {
    mirrors = (_) => [0];
  } else if (first == 0 && last == 90) {
    mirrors = (a) => [a, 180 - a, 180 + a, 360 - a];
  } else if (first == 0 && last == 180) {
    mirrors = (a) => [a, 360 - a];
  } else if (first == 90 && last == 270) {
    mirrors = (a) => [a, 180 - a];
  } else if (first == 0 && last > 180 && last <= 360) {
    mirrors = (a) => [a];
  } else {
    fail('its horizontal angles run from $first to $last');
  }

  // TODO(light-profile-candela): the file's brightness is dropped. Keep the
  // peak candela times the candela multiplier (lamp[2]) and the ballast factor
  // (lamp[10]) as a read-only value an app can set a light's intensity from.
  final columns = <double, List<double>>{};
  var peak = 0.0;
  for (final angle in horizontal) {
    final column = [for (final v in read(verticals)) math.max(v, 0.0)];
    peak = column.fold(peak, math.max);
    for (final a in mirrors(angle)) {
      columns.putIfAbsent(a % 360, () => column);
    }
  }
  if (peak == 0) fail('it gives no light');

  final around = columns.keys.toList()..sort();
  return LightProfile.grid(
    polarAngles: [for (final v in vertical) radians(v)],
    azimuthAngles: [for (final a in around) radians(a)],
    intensities: [
      for (final a in around)
        for (final v in columns[a]!) v / peak,
    ],
  );
}
