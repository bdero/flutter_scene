import 'shader_feature.dart';

const int _laneMask = 0xFFFFFFFF;

int _bitCount(int lane) {
  var count = 0;
  while (lane != 0) {
    lane &= lane - 1;
    count++;
  }
  return count;
}

/// A set of shader features, one bit each.
///
/// Held as 32-bit lanes, since bitwise operations are 32-bit when compiled
/// to JavaScript.
final class ShaderKey {
  const ShaderKey.lanes(this.lane0, this.lane1);

  /// The key holding [features].
  factory ShaderKey.of(Iterable<ShaderFeature> features) {
    var key = empty;
    for (final feature in features) {
      key = key.withFeature(feature);
    }
    return key;
  }

  static const ShaderKey empty = ShaderKey.lanes(0, 0);

  /// How many features a key holds.
  static const int capacity = 64;

  /// Features 0 to 31.
  final int lane0;

  /// Features 32 to 63.
  final int lane1;

  /// The lane 0 bit of a feature there, or 0.
  static int bit0(ShaderFeature feature) =>
      feature.index < 32 ? 1 << feature.index : 0;

  /// The lane 1 bit of a feature there, or 0.
  static int bit1(ShaderFeature feature) =>
      feature.index < 32 ? 0 : 1 << (feature.index - 32);

  bool get isEmpty => lane0 == 0 && lane1 == 0;

  /// How many features the key holds.
  int get count => _bitCount(lane0) + _bitCount(lane1);

  bool has(ShaderFeature feature) =>
      (lane0 & bit0(feature)) != 0 || (lane1 & bit1(feature)) != 0;

  ShaderKey withFeature(ShaderFeature feature) =>
      ShaderKey.lanes(lane0 | bit0(feature), lane1 | bit1(feature));

  ShaderKey withoutFeature(ShaderFeature feature) => ShaderKey.lanes(
    lane0 & (bit0(feature) ^ _laneMask),
    lane1 & (bit1(feature) ^ _laneMask),
  );

  ShaderKey operator |(ShaderKey other) =>
      ShaderKey.lanes(lane0 | other.lane0, lane1 | other.lane1);

  ShaderKey operator &(ShaderKey other) =>
      ShaderKey.lanes(lane0 & other.lane0, lane1 & other.lane1);

  /// The features of this key that [other] lacks.
  ShaderKey without(ShaderKey other) => ShaderKey.lanes(
    lane0 & (other.lane0 ^ _laneMask),
    lane1 & (other.lane1 ^ _laneMask),
  );

  /// Whether this key holds every feature of [other].
  bool covers(ShaderKey other) =>
      (lane0 & other.lane0) == other.lane0 &&
      (lane1 & other.lane1) == other.lane1;

  @override
  bool operator ==(Object other) =>
      other is ShaderKey && other.lane0 == lane0 && other.lane1 == lane1;

  @override
  int get hashCode => Object.hash(lane0, lane1);

  @override
  String toString() =>
      'ShaderKey(0x${lane1.toRadixString(16)}:0x${lane0.toRadixString(16)})';
}
