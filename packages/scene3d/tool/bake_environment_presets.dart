// Bakes the named environments of `EnvironmentPreset` into KTX2 radiance cubes
// with their diffuse spherical harmonics inside, for hosting.
//
//   dart run tool/bake_environment_presets.dart <output directory> [name...]
//
// Each one is a function of direction written here, so the files owe nothing
// to anyone's photographs. `zstd` compresses the levels when it is on the path.
// A published file never changes, since apps cache it, so a new look goes under
// a new version directory (see `EnvironmentPreset.baseUrl`).

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene3d/src/material/diffuse_sh.dart';
import 'package:scene3d/src/material/ibl_ktx2.dart';
import 'package:scene3d/src/render/radiance_layout.dart';
import 'package:scene3d/src/texture/ktx2/ktx2.dart';
import 'package:vector_math/vector_math.dart';

const int _size = kMinRadianceCubeSize;
const int _vkFormatE5b9g9r9Ufloat = 123;

typedef _Radiance = Vector3 Function(Vector3 direction);

double _smooth(double low, double high, double x) {
  final t = ((x - low) / (high - low)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

Vector3 _mix(Vector3 a, Vector3 b, double t) => a + (b - a) * t;

/// A soft-edged card in the direction of [azimuth] and [elevation] (degrees,
/// zero facing +Z), [width] by [height] at a distance of one.
class _Card {
  _Card(
    double azimuth,
    double elevation,
    this.width,
    this.height,
    this.color, {
    this.softness = 0.06,
  }) {
    final a = azimuth * math.pi / 180;
    final e = elevation * math.pi / 180;
    forward = Vector3(
      math.sin(a) * math.cos(e),
      math.sin(e),
      math.cos(a) * math.cos(e),
    );
    final up = forward.y.abs() > 0.99 ? Vector3(0, 0, 1) : Vector3(0, 1, 0);
    right = up.cross(forward)..normalize();
    this.up = forward.cross(right);
  }

  final double width;
  final double height;
  final double softness;
  final Vector3 color;
  late final Vector3 forward;
  late final Vector3 right;
  late final Vector3 up;

  double cover(Vector3 d) {
    final z = d.dot(forward);
    if (z <= 1e-3) return 0;
    final x = (d.dot(right) / z).abs();
    final y = (d.dot(up) / z).abs();
    return (1 - _smooth(width / 2 - softness, width / 2 + softness, x)) *
        (1 - _smooth(height / 2 - softness, height / 2 + softness, y));
  }
}

Vector3 _over(Vector3 base, List<_Card> cards, Vector3 d) {
  var color = base;
  for (final card in cards) {
    final c = card.cover(d);
    if (c > 0) color = _mix(color, card.color, c);
  }
  return color;
}

/// Ground that fades into the haze of [horizon] with distance.
Vector3 _ground(Vector3 near, Vector3 horizon, Vector3 d) =>
    _mix(horizon * 0.75, near, math.sqrt(_smooth(0.0, 0.45, -d.y)));

/// Softboxes around a dark sweep, for product shots with crisp highlights.
_Radiance _softboxes() {
  final cards = [
    _Card(0, 72, 1.15, 0.8, Vector3(5.6, 5.6, 5.6), softness: 0.08),
    _Card(-62, 18, 0.5, 1.5, Vector3(3.9, 3.75, 3.5)),
    _Card(70, 14, 0.36, 1.4, Vector3(2.2, 2.4, 2.8)),
    _Card(165, 28, 0.9, 0.4, Vector3(3.6, 3.7, 3.9)),
  ];
  return (d) {
    final wall = _mix(
      Vector3(0.10, 0.10, 0.105),
      Vector3(0.20, 0.20, 0.21),
      _smooth(-0.1, 0.9, d.y),
    );
    final floor = _mix(
      Vector3(0.10, 0.10, 0.105),
      Vector3(0.26, 0.255, 0.25),
      _smooth(0.0, 0.8, -d.y),
    );
    return _over(d.y > 0 ? wall : floor, cards, d);
  };
}

/// A white room under rows of ceiling panels, over a warm floor.
_Radiance _gallery() {
  return (d) {
    final wall = Vector3(0.62, 0.61, 0.59);
    if (d.y > 0.02) {
      // The ceiling as a plane overhead, tiled with panels.
      final x = d.x / d.y;
      final z = d.z / d.y;
      final reach = math.sqrt(x * x + z * z);
      double panel(double v, double size) {
        final cell = (v / 1.5 + 0.5) - (v / 1.5 + 0.5).floorToDouble() - 0.5;
        return 1 - _smooth(size - 0.05, size + 0.05, cell.abs());
      }

      final ceiling = _mix(
        Vector3(0.85, 0.85, 0.85),
        Vector3(3.2, 3.1, 2.95),
        panel(x, 0.24) * panel(z, 0.4),
      );
      return _mix(ceiling, wall, _smooth(2.0, 3.2, reach));
    }
    final floor = Vector3(0.34, 0.27, 0.21);
    return _mix(wall, floor, _smooth(0.02, 0.35, -d.y));
  };
}

/// An even grey sky over grey ground, with no direction to the light.
_Radiance _overcast() {
  return (d) {
    final sky =
        Vector3(0.96, 1.0, 1.06) * (1.6 * (1 + 2 * math.max(d.y, 0)) / 3);
    final ground = _ground(
      Vector3(0.34, 0.335, 0.32),
      Vector3(0.52, 0.54, 0.565),
      d,
    );
    return _mix(ground, sky, _smooth(-0.06, 0.03, d.y));
  };
}

/// A low warm sun on a clear evening.
_Radiance _sunset() {
  final sun = Vector3(0.55, 0.10, 0.83)..normalize();
  return (d) {
    final toward = math.max(d.dot(sun), 0.0);
    final up = math.max(d.y, 0.0);
    final horizon = _mix(
      Vector3(0.60, 0.36, 0.34),
      Vector3(2.1, 0.95, 0.35),
      math.pow(toward, 3).toDouble(),
    );
    var color = _mix(
      horizon,
      Vector3(0.11, 0.17, 0.36),
      _smooth(0.0, 0.65, math.sqrt(up) * 0.85),
    );
    color += Vector3(2.2, 1.1, 0.4) * math.pow(toward, 48).toDouble();
    color += Vector3(46, 24, 9) * _smooth(0.9965, 0.9982, d.dot(sun));
    final ground = _ground(Vector3(0.15, 0.11, 0.095), horizon * 0.55, d);
    return _mix(ground, color, _smooth(-0.05, 0.015, d.y)) * 1.7;
  };
}

/// Moonlight, with a few warm windows low on the horizon.
_Radiance _night() {
  final moon = Vector3(-0.45, 0.62, 0.64)..normalize();
  final windows = [
    for (final (azimuth, elevation, width) in const [
      (35.0, 5.0, 0.16),
      (58.0, 8.0, 0.10),
      (118.0, 6.0, 0.20),
      (-96.0, 5.0, 0.14),
      (-140.0, 9.0, 0.10),
    ])
      _Card(
        azimuth,
        elevation,
        width,
        0.12,
        Vector3(3.4, 1.9, 0.8),
        softness: 0.03,
      ),
  ];
  return (d) {
    final up = math.max(d.y, 0.0);
    var color = _mix(
      Vector3(0.060, 0.075, 0.125),
      Vector3(0.016, 0.024, 0.055),
      _smooth(0.0, 0.8, up),
    );
    final toward = d.dot(moon);
    color +=
        Vector3(0.20, 0.25, 0.34) *
        math.pow(math.max(toward, 0.0), 12).toDouble();
    color += Vector3(11, 12.5, 15) * _smooth(0.9905, 0.9945, toward);
    color = _over(color, windows, d);
    final ground = _ground(
      Vector3(0.045, 0.050, 0.068),
      Vector3(0.085, 0.10, 0.15),
      d,
    );
    return _mix(ground, color, _smooth(-0.04, 0.01, d.y)) * 1.5;
  };
}

final Map<String, _Radiance Function()> _presets = {
  'softboxes': _softboxes,
  'gallery': _gallery,
  'overcast': _overcast,
  'sunset': _sunset,
  'night': _night,
};

/// One cube level of linear RGB floats.
class _Level {
  _Level(this.size)
    : faces = [for (var i = 0; i < 6; i++) Float32List(size * size * 3)];
  final int size;
  final List<Float32List> faces;

  void set(int face, int x, int y, double r, double g, double b) {
    final o = (y * size + x) * 3;
    faces[face][o] = r;
    faces[face][o + 1] = g;
    faces[face][o + 2] = b;
  }
}

_Level _render(_Radiance radiance) {
  final level = _Level(_size);
  const taps = 2;
  for (var face = 0; face < 6; face++) {
    for (var y = 0; y < _size; y++) {
      for (var x = 0; x < _size; x++) {
        final sum = Vector3.zero();
        for (var j = 0; j < taps; j++) {
          for (var i = 0; i < taps; i++) {
            sum.add(
              radiance(
                radianceCubeFaceDirection(
                  face,
                  (x + (i + 0.5) / taps) / _size,
                  (y + (j + 0.5) / taps) / _size,
                ),
              ),
            );
          }
        }
        sum.scale(1 / (taps * taps));
        level.set(face, x, y, sum.x, sum.y, sum.z);
      }
    }
  }
  return level;
}

_Level _halved(_Level from) {
  final to = _Level(from.size ~/ 2);
  for (var face = 0; face < 6; face++) {
    final source = from.faces[face];
    for (var y = 0; y < to.size; y++) {
      for (var x = 0; x < to.size; x++) {
        final a = (y * 2 * from.size + x * 2) * 3;
        final b = a + from.size * 3;
        double mean(int c) =>
            (source[a + c] +
                source[a + 3 + c] +
                source[b + c] +
                source[b + 3 + c]) /
            4;
        to.set(face, x, y, mean(0), mean(1), mean(2));
      }
    }
  }
  return to;
}

/// GGX-prefilters [mips] for [roughness], as the engine's own bake does.
_Level _prefilter(List<_Level> mips, double roughness, int size) {
  const samples = 2048;
  final a = roughness * roughness;
  final a2 = a * a;
  final texelArea = 4 * math.pi / (6 * _size * _size);
  // The lobe in tangent space, the same for every texel.
  final lx = Float64List(samples);
  final ly = Float64List(samples);
  final lz = Float64List(samples);
  final pick = Uint8List(samples);
  for (var i = 0; i < samples; i++) {
    final phi = 2 * math.pi * i / samples;
    final k = 0.5 + i * 0.6180339887498949;
    final xi = k - k.floorToDouble();
    final cos = math.sqrt((1 - xi) / (1 + (a2 - 1) * xi));
    final sin = math.sqrt(math.max(1 - cos * cos, 0));
    lx[i] = 2 * cos * math.cos(phi) * sin;
    ly[i] = 2 * cos * math.sin(phi) * sin;
    lz[i] = 2 * cos * cos - 1;
    final d = cos * cos * (a2 - 1) + 1;
    final pdf = a2 / (math.pi * d * d) * 0.25 + 1e-4;
    final lod =
        0.5 * math.log(1 / (samples * pdf) / texelArea) / math.ln2 + 1.5;
    pick[i] = lod.round().clamp(0, mips.length - 1);
  }
  final out = _Level(size);
  for (var face = 0; face < 6; face++) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final n = radianceCubeFaceDirection(
          face,
          (x + 0.5) / size,
          (y + 0.5) / size,
        );
        final up = n.z.abs() < 0.999 ? Vector3(0, 0, 1) : Vector3(1, 0, 0);
        final t = up.cross(n)..normalize();
        final b = n.cross(t);
        var red = 0.0, green = 0.0, blue = 0.0, total = 0.0;
        for (var i = 0; i < samples; i++) {
          final weight = lz[i];
          if (weight <= 0) continue;
          final dx = t.x * lx[i] + b.x * ly[i] + n.x * weight;
          final dy = t.y * lx[i] + b.y * ly[i] + n.y * weight;
          final dz = t.z * lx[i] + b.z * ly[i] + n.z * weight;
          final level = mips[pick[i]];
          final (f, u, v) = _faceOf(dx, dy, dz);
          final px = (u * level.size).floor().clamp(0, level.size - 1);
          final py = (v * level.size).floor().clamp(0, level.size - 1);
          final o = (py * level.size + px) * 3;
          final source = level.faces[f];
          red += source[o] * weight;
          green += source[o + 1] * weight;
          blue += source[o + 2] * weight;
          total += weight;
        }
        out.set(face, x, y, red / total, green / total, blue / total);
      }
    }
  }
  return out;
}

// radianceCubeFaceCoords without the allocations. main checks they agree.
(int, double, double) _faceOf(double x, double y, double z) {
  final ax = x.abs(), ay = y.abs(), az = z.abs();
  final int face;
  final double s, t, m;
  if (ax >= ay && ax >= az) {
    m = ax;
    face = x > 0 ? 0 : 1;
    s = x > 0 ? -z : z;
    t = -y;
  } else if (ay >= az) {
    m = ay;
    face = y > 0 ? 2 : 3;
    s = x;
    t = y > 0 ? z : -z;
  } else {
    m = az;
    face = z > 0 ? 4 : 5;
    s = z > 0 ? x : -x;
    t = -y;
  }
  return (face, 0.5 * s / m + 0.5, 0.5 * t / m + 0.5);
}

/// Diffuse coefficients with the cosine lobe and the `1/pi` folded in.
List<Vector3> _diffuse(_Level level) {
  final sh = List.generate(kDiffuseShCoefficientCount, (_) => Vector3.zero());
  final n = level.size;
  for (var face = 0; face < 6; face++) {
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        final u = 2 * (x + 0.5) / n - 1;
        final v = 2 * (y + 0.5) / n - 1;
        final area = 4 / (n * n * math.pow(1 + u * u + v * v, 1.5));
        final d = radianceCubeFaceDirection(face, (x + 0.5) / n, (y + 0.5) / n);
        final o = (y * n + x) * 3;
        final c = Vector3(
          level.faces[face][o],
          level.faces[face][o + 1],
          level.faces[face][o + 2],
        );
        final basis = [
          0.282095,
          0.488603 * d.y,
          0.488603 * d.z,
          0.488603 * d.x,
          1.092548 * d.x * d.y,
          1.092548 * d.y * d.z,
          0.315392 * (3 * d.z * d.z - 1),
          1.092548 * d.x * d.z,
          0.546274 * (d.x * d.x - d.y * d.y),
        ];
        for (var k = 0; k < sh.length; k++) {
          sh[k].add(c * (basis[k] * area));
        }
      }
    }
  }
  for (var k = 1; k < 4; k++) {
    sh[k].scale(2 / 3);
  }
  for (var k = 4; k < 9; k++) {
    sh[k].scale(1 / 4);
  }
  return sh;
}

int _packRgb9e5(double r, double g, double b) {
  final peak = math.max(r, math.max(g, b)).clamp(0.0, 65408.0);
  if (peak <= 0) return 0;
  var exponent = ((math.log(peak) / math.ln2).floor() + 16).clamp(0, 31);
  if ((peak * math.pow(2.0, 24 - exponent)).round() > 511) exponent++;
  final scale = math.pow(2.0, 24 - exponent);
  int pack(double v) => (v * scale).round().clamp(0, 511);
  return pack(r) | pack(g) << 9 | pack(b) << 18 | exponent << 27;
}

Uint8List _packLevel(_Level level) {
  final texels = level.size * level.size;
  final out = ByteData(texels * 6 * 4);
  for (var face = 0; face < 6; face++) {
    final source = level.faces[face];
    for (var i = 0; i < texels; i++) {
      out.setUint32(
        (face * texels + i) * 4,
        _packRgb9e5(source[i * 3], source[i * 3 + 1], source[i * 3 + 2]),
        Endian.little,
      );
    }
  }
  return out.buffer.asUint8List();
}

Uint8List? _zstd(Uint8List bytes, Directory scratch) {
  final file = File('${scratch.path}/level')..writeAsBytesSync(bytes);
  try {
    final result = Process.runSync('zstd', [
      '--ultra',
      '-22',
      '-q',
      '-c',
      file.path,
    ], stdoutEncoding: null);
    if (result.exitCode != 0) return null;
    return Uint8List.fromList(result.stdout as List<int>);
  } on ProcessException {
    return null;
  }
}

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: bake_environment_presets <output directory> [name]');
    exitCode = 64;
    return;
  }
  final random = math.Random(1);
  for (var i = 0; i < 1000; i++) {
    final d = Vector3.random(random) - Vector3.all(0.5);
    final (face, u, v) = _faceOf(d.x, d.y, d.z);
    final want = radianceCubeFaceCoords(d);
    if (face != want.face ||
        (u - want.u).abs() > 1e-5 ||
        (v - want.v).abs() > 1e-5) {
      throw StateError('the cube lookup disagrees with the engine at $d');
    }
  }
  final output = Directory(args.first)..createSync(recursive: true);
  final names = args.length > 1 ? args.skip(1) : _presets.keys;
  final scratch = Directory.systemTemp.createTempSync('environment_presets');
  try {
    for (final name in names) {
      final watch = Stopwatch()..start();
      final mips = [_render(_presets[name]!())];
      while (mips.last.size > 1) {
        mips.add(_halved(mips.last));
      }
      final levels = [
        mips.first,
        for (var band = 1; band < kPrefilterBandCount; band++)
          _prefilter(mips, radianceBandRoughness(band), _size >> band),
      ];
      final sh = _diffuse(mips[1]);
      final packed = [for (final level in levels) _packLevel(level)];
      final squeezed = [for (final bytes in packed) _zstd(bytes, scratch)];
      final compressed = squeezed.every((bytes) => bytes != null);
      final file = writeKtx2(
        Ktx2Texture(
          vkFormat: _vkFormatE5b9g9r9Ufloat,
          typeSize: 4,
          pixelWidth: _size,
          pixelHeight: _size,
          faceCount: 6,
          supercompression: compressed
              ? Ktx2Supercompression.zstandard
              : Ktx2Supercompression.none,
          levels: [
            for (var i = 0; i < packed.length; i++)
              Ktx2Level(
                data: compressed ? squeezed[i]! : packed[i],
                uncompressedByteLength: packed[i].length,
              ),
          ],
          keyValues: {
            kDiffuseShKtx2Key: encodeDiffuseShSidecar(sh),
            'KTXwriter': Uint8List.fromList('scene3d\u0000'.codeUnits),
          },
        ),
      );
      // Read back the way an app will.
      final decoded = decodeKtx2RadianceCube(file);
      if (decoded.diffuseSphericalHarmonics == null) {
        throw StateError('$name came back with no diffuse term');
      }
      final summary = describeDiffuseSphericalHarmonics(sh);
      File('${output.path}/$name.ktx2').writeAsBytesSync(file);
      stdout.writeln(
        '$name ${file.length} bytes, mean ${summary.mean}, '
        '${watch.elapsedMilliseconds} ms',
      );
    }
  } finally {
    scratch.deleteSync(recursive: true);
  }
}
