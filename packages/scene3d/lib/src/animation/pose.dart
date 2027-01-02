part of '../animation.dart';

/// How the contributions to one [PoseChannel] combine.
enum PoseBlend {
  /// Component by component. An additive contribution adds its offset.
  linear,

  /// Component by component. An additive contribution multiplies its ratio
  /// in, so a part grown to twice its size doubles whatever is below it.
  scale,

  /// As a rotation, along the short arc.
  rotation,

  /// Not at all. The heaviest contribution has the property.
  discrete,
}

/// A curve read at a time, blended into nothing yet.
abstract interface class PoseSampler {
  /// Writes the value at [time] into [out] and returns whether there was
  /// one. Components the curve does not drive take theirs from [rest].
  bool sample(double time, Float64List rest, Float64List out);
}

/// One animated property of one node, its rest value, and the blend of
/// everything driving it this frame.
///
/// The blend runs in layers. Within a layer the contributions average by
/// weight, in whatever order they arrive, and the average replaces what the
/// layers below left by as much weight as the layer has, up to all of it.
/// Below the lowest layer is the rest value. Additive contributions of the
/// layer go on top of the result and take no weight from the others.
final class PoseChannel {
  PoseChannel._(
    this.pose,
    this.key,
    this.blend,
    int count,
    this._read,
    this._write,
  ) : _count = count,
      rest = Float64List(max(4, count)),
      _value = Float64List(max(4, count)),
      _sum = Float64List(max(4, count)),
      _scratch = Float64List(max(4, count)) {
    _captureRest();
  }

  /// The node this drives, with its other channels.
  NodePose pose;

  /// What is driven, unique within [pose].
  final Object key;

  /// How contributions combine.
  final PoseBlend blend;

  final int _count;
  final void Function(Float64List out)? _read;
  final void Function(Float64List value, Object? step)? _write;

  /// The value with nothing driving it, captured when the first clip binds.
  final Float64List rest;

  final Float64List _value;
  final Float64List _scratch;
  Object? _step;

  // The layer being gathered. A rotation keeps what was asked for, five
  // numbers each, since rotations are not averaged by adding them up.
  final Float64List _sum;
  double _weight = 0;
  Float64List _asked = _nothing;
  int _askedCount = 0;
  Object? _heaviestStep;
  double _heaviest = 0;
  Float64List? _offset;
  bool _hasOffset = false;

  int _begun = -1;
  int _written = -1;

  static final Float64List _nothing = Float64List(0);

  bool get _isTransform => _write == null;

  void _captureRest() {
    final read = _read;
    if (read != null) {
      read(rest);
    } else if (_isTransform) {
      pose._copyRest(key, rest);
    }
  }

  void _begin(int frame) {
    if (_begun == frame) return;
    _begun = frame;
    _value.setAll(0, rest);
    _step = null;
  }

  void _add(double weight) {
    _weight += weight;
    if (blend == PoseBlend.rotation) {
      final at = _askedCount++ * 5;
      if (at == _asked.length) {
        _asked = Float64List(at + 10)..setAll(0, _asked);
      }
      _asked.setRange(at, at + 4, _scratch);
      _asked[at + 4] = weight;
      return;
    }
    for (var i = 0; i < _count; i++) {
      _sum[i] += _scratch[i] * weight;
    }
  }

  void _addStep(Object? value, double weight) {
    if (value == null) return;
    _weight += weight;
    if (weight <= _heaviest) return;
    _heaviest = weight;
    _heaviestStep = value;
  }

  // Adds the way from [reference] to the sampled value.
  void _addOffset(Float64List reference, double weight) {
    final offset = _offset ??= Float64List(_value.length);
    final unit = blend == PoseBlend.scale ? 1.0 : 0.0;
    if (!_hasOffset) {
      _hasOffset = true;
      offset.fillRange(0, offset.length, unit);
    }
    if (blend == PoseBlend.rotation) {
      // Rotation vectors add up the same in any order.
      _addTurn(reference, _scratch, 0, weight, offset);
      return;
    }
    for (var i = 0; i < _count; i++) {
      final from = reference[i];
      if (blend == PoseBlend.linear) {
        offset[i] += (_scratch[i] - from) * weight;
      } else if (from != 0) {
        offset[i] *= 1 + (_scratch[i] / from - 1) * weight;
      }
    }
  }

  void _endLayer() {
    if (_weight > 0) {
      final take = min(_weight, 1.0);
      switch (blend) {
        case PoseBlend.rotation:
          _averageAsked();
          if (take == 1) {
            _value.setRange(0, 4, _sum);
          } else {
            _turn.fillRange(0, 3, 0);
            _addTurn(_value, _sum, 0, take, _turn);
            _turnBy(_value, _turn);
          }
          _askedCount = 0;
        case PoseBlend.discrete:
          // A higher layer has the property from half the weight up.
          if (_step == null || _weight >= 0.5) _step = _heaviestStep;
          _heaviest = 0;
          _heaviestStep = null;
        default:
          for (var i = 0; i < _count; i++) {
            _value[i] += (_sum[i] / _weight - _value[i]) * take;
            _sum[i] = 0;
          }
      }
      _weight = 0;
    }
    if (_hasOffset) {
      _hasOffset = false;
      final offset = _offset!;
      if (blend == PoseBlend.rotation) {
        _turnBy(_value, offset);
      } else {
        for (var i = 0; i < _count; i++) {
          if (blend == PoseBlend.scale) {
            _value[i] *= offset[i];
          } else {
            _value[i] += offset[i];
          }
        }
      }
    }
  }

  // The weighted average of the rotations asked for, into [_sum]. It is the
  // rotation the weighted turns to all of them cancel out at, which for two
  // is the slerp between them and for any number does not depend on the
  // order they came in.
  void _averageAsked() {
    var heaviest = 0;
    for (var i = 5; i < _askedCount * 5; i += 5) {
      if (_asked[i + 4] > _asked[heaviest + 4]) heaviest = i;
    }
    _sum.setRange(0, 4, _asked, heaviest);
    if (_askedCount == 1) return;
    // The first step is exact for two, and each after that gains several
    // digits.
    for (var step = 0; step < 8; step++) {
      _turn.fillRange(0, 3, 0);
      for (var i = 0; i < _askedCount * 5; i += 5) {
        _addTurn(_sum, _asked, i, _asked[i + 4] / _weight, _turn);
      }
      _turnBy(_sum, _turn);
      if (_turn[0].abs() + _turn[1].abs() + _turn[2].abs() < 1e-7) break;
    }
  }

  void _writeTo(int frame) {
    if (_written == frame) return;
    _written = frame;
    final write = _write;
    if (write == null) {
      pose._writeTransform(frame);
    } else {
      write(_value, _step);
    }
  }
}

/// The channels driving one node, and its transform at rest.
final class NodePose {
  /// Captures [node]'s transform as its rest.
  NodePose(this.node) : rest = _restOf(node);

  /// The node driven.
  final Node node;

  /// The transform with nothing driving it.
  DecomposedTransform rest;

  /// What is driven, by [PoseChannel.key].
  final Map<Object, PoseChannel> channels = {};

  // A node keeps the pose it is given, so the next one is blended in the
  // other of a pair.
  DecomposedTransform? _pose;
  DecomposedTransform? _spare;
  int _written = -1;

  // The transform a clip binding now takes for [node]'s rest, which is never
  // one a modifier has changed.
  static DecomposedTransform _restOf(Node node) =>
      node.internalRenderScene?.animationResolver?._modifiers
          ?._before(node)
          ?.clone() ??
      _transformOf(node);

  /// Prefers the node's authored decomposition over decomposing the matrix,
  /// which would move a mirrored axis's negative scale onto X and make
  /// blends on mirrored bones fade through zero scale.
  static DecomposedTransform _transformOf(Node node) =>
      node.localTransformTrs?.clone() ??
      DecomposedTransform.fromMatrix(node.localTransform);

  List<double> _restStorage(Object key) => switch (key) {
    AnimationProperty.translation => rest.translation.storage,
    AnimationProperty.scale => rest.scale.storage,
    _ => rest.rotation.storage,
  };

  void _copyRest(Object key, Float64List out) {
    final from = _restStorage(key);
    out.setRange(0, from.length, from);
  }

  void _writeTransform(int frame) {
    if (_written == frame) return;
    _written = frame;
    final pose = _spare ?? rest.clone();
    _spare = _pose;
    _pose = pose;
    void part(AnimationProperty property, List<double> out) {
      final channel = channels[property];
      final from = channel != null && channel._begun == frame
          ? channel._value
          : _restStorage(property);
      out.setRange(0, out.length, from);
    }

    part(AnimationProperty.translation, pose.translation.storage);
    part(AnimationProperty.rotation, pose.rotation.storage);
    part(AnimationProperty.scale, pose.scale.storage);
    node.setLocalTransformTrs(pose);
  }

  // Takes in the channels of [other], a pose of the same node, keeping its
  // own where both have one.
  void _merge(NodePose other) {
    for (final entry in other.channels.entries) {
      if (channels.containsKey(entry.key)) continue;
      final channel = channels[entry.key] = entry.value..pose = this;
      if (channel._isTransform) channel._captureRest();
    }
  }
}

final Float64List _turn = Float64List(3);

// Adds the turn from the rotation [from] to the one [at] floats into [to],
// the short way round and scaled by [weight], to [out]. A turn is an axis
// scaled by its angle, in the frame of [from].
void _addTurn(
  Float64List from,
  Float64List to,
  int at,
  double weight,
  Float64List out,
) {
  final fx = from[0], fy = from[1], fz = from[2], fw = from[3];
  final tx = to[at], ty = to[at + 1], tz = to[at + 2], tw = to[at + 3];
  final x = fw * tx - fx * tw - fy * tz + fz * ty;
  final y = fw * ty - fy * tw - fz * tx + fx * tz;
  final z = fw * tz - fz * tw - fx * ty + fy * tx;
  final w = fw * tw + fx * tx + fy * ty + fz * tz;
  final sine = sqrt(x * x + y * y + z * z);
  final scale =
      (sine < 1e-9 ? 2.0 : 2 * atan2(sine, w.abs()) / sine) *
      (w < 0 ? -weight : weight);
  out[0] += x * scale;
  out[1] += y * scale;
  out[2] += z * scale;
}

// Turns the rotation [q] by [turn], in [q]'s own frame.
void _turnBy(Float64List q, Float64List turn) {
  final angle = sqrt(turn[0] * turn[0] + turn[1] * turn[1] + turn[2] * turn[2]);
  final scale = angle < 1e-9 ? 0.5 : sin(angle / 2) / angle;
  final tx = turn[0] * scale, ty = turn[1] * scale, tz = turn[2] * scale;
  final tw = cos(angle / 2);
  final qx = q[0], qy = q[1], qz = q[2], qw = q[3];
  final x = qw * tx + qx * tw + qy * tz - qz * ty;
  final y = qw * ty + qy * tw + qz * tx - qx * tz;
  final z = qw * tz + qz * tw + qx * ty - qy * tx;
  final w = qw * tw - qx * tx - qy * ty - qz * tz;
  final length = 1 / sqrt(x * x + y * y + z * z + w * w);
  q[0] = x * length;
  q[1] = y * length;
  q[2] = z * length;
  q[3] = w * length;
}

int _mixFrame = 0;
final List<AnimationClip> _mixed = [];

/// Blends what the clips of [players] ask for and writes it to the nodes
/// they drive. A player on its own is the case of one.
void _mix(List<AnimationPlayer> players) {
  final frame = ++_mixFrame;
  _mixed.clear();
  for (final player in players) {
    for (final channel in player._channels) {
      channel._begin(frame);
    }
    for (final clip in player._clips) {
      if (clip._weight * player._mixWeight <= 0) continue;
      // Kept in order of layer, and of registration within one.
      var at = _mixed.length;
      while (at > 0 && clip._isBelow(_mixed[at - 1])) {
        at--;
      }
      _mixed.insert(at, clip);
    }
  }
  void endLayer() {
    for (final player in players) {
      for (final channel in player._channels) {
        channel._endLayer();
      }
    }
  }

  for (var i = 0; i < _mixed.length; i++) {
    if (i > 0 && _mixed[i - 1]._isBelow(_mixed[i])) endLayer();
    _mixed[i]._contribute();
  }
  if (_mixed.isNotEmpty) endLayer();
  _mixed.clear();
  for (final player in players) {
    for (final channel in player._channels) {
      channel._writeTo(frame);
    }
  }
}
