import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/light.dart';

/// Forces shadow receiver culling off, so parity tests can render the same
/// frame with and without it.
bool debugDisableShadowReceiverCulling = false;

/// Screen pixels the camera frustum is widened by before it bounds receivers,
/// covering temporal anti-aliasing's subpixel projection jitter.
const double _jitterPaddingPixels = 4.0;

/// The camera frustum, widened by a few pixels on every side, that bounds
/// every fragment a view can shade.
Frustum shadowReceiverFrustum(Matrix4 viewProjection, Size2D pixelSize) {
  final sx = 1.0 / (1.0 + 2.0 * _jitterPaddingPixels / pixelSize.width);
  final sy = 1.0 / (1.0 + 2.0 * _jitterPaddingPixels / pixelSize.height);
  return Frustum.matrix(
    Matrix4.diagonal3Values(sx, sy, 1.0).multiplied(viewProjection),
  );
}

/// How far, in world units, a cascade's shadow lookups can reach from the
/// shaded point: the normal-offset bias, the filter kernel, and the soft
/// shadow blocker search. Mirrors `material_shadow_sampling.glsl`.
///
/// [maxSoftness] is the largest penumbra radius any receiver samples with,
/// which a material may raise above the light's own (see
/// `PreprocessedMaterial.adjustEngineLighting`).
double shadowReceiverMargin(
  DirectionalLight light,
  double boxSize,
  double maxSoftness,
) {
  final texel = boxSize / light.shadowMapResolution;
  final softness = maxSoftness.abs();
  // BiasDirectionalShadowPosition scales normal offset by up to 1.0.
  final normalOffset = light.shadowNormalBias.abs();
  // The kernel radius floors at a texel; bilinear taps and texel rounding
  // add up to two more.
  final kernel = math.max(softness, texel) + 2.0 * texel;
  final blockerSearch =
      light.effectiveShadowFilter == DirectionalShadowFilter.pcss
      ? math.tan(light.angularRadius.abs()) * 7.0 * boxSize + texel
      : 0.0;
  return normalOffset + kernel + blockerSearch;
}

/// Planes that reject casters unable to shadow any receiver a cascade tile
/// serves, or null when they cannot be built.
///
/// The shader samples the first cascade whose tile contains a fragment, so a
/// tile's receivers are the fragments inside both [receiverFrustum] and the
/// tile's light-space prism (from [lightSpaceMatrix]). A caster matters only
/// if it lies in that volume swept toward the sun. The sweep is bounded by the
/// receiver volume's faces that point away from the sun plus planes through
/// its silhouette along the light direction. Every returned plane contains the
/// whole sweep, then is pushed out by [margin], so culling against them never
/// drops a caster the unculled map would have used.
///
/// Planes use the [Frustum] convention (inside where `n.p + c >= 0`) and skip
/// the tile's own lateral planes, which the light frustum already tests.
List<Plane>? shadowReceiverCullingPlanes({
  required Frustum receiverFrustum,
  required Matrix4 lightSpaceMatrix,
  required double margin,
}) {
  final m = lightSpaceMatrix.storage;
  // Orthographic rows 0 and 1 are the light's right and up axes over the box
  // half-width; row 2 is its travel direction over the depth range.
  final rxRaw = m[0];
  final ryRaw = m[4];
  final rzRaw = m[8];
  final uxRaw = m[1];
  final uyRaw = m[5];
  final uzRaw = m[9];
  final txRaw = m[2];
  final tyRaw = m[6];
  final tzRaw = m[10];
  final rightScale = math.sqrt(rxRaw * rxRaw + ryRaw * ryRaw + rzRaw * rzRaw);
  final upScale = math.sqrt(uxRaw * uxRaw + uyRaw * uyRaw + uzRaw * uzRaw);
  final travelScale = math.sqrt(txRaw * txRaw + tyRaw * tyRaw + tzRaw * tzRaw);
  if (rightScale == 0.0 || upScale == 0.0 || travelScale == 0.0) {
    return null;
  }
  final invRightScale = 1.0 / rightScale;
  final invUpScale = 1.0 / upScale;
  final invTravelScale = 1.0 / travelScale;
  final rx = rxRaw * invRightScale;
  final ry = ryRaw * invRightScale;
  final rz = rzRaw * invRightScale;
  final upx = uxRaw * invUpScale;
  final upy = uyRaw * invUpScale;
  final upz = uzRaw * invUpScale;
  final tx = txRaw * invTravelScale;
  final ty = tyRaw * invTravelScale;
  final tz = tzRaw * invTravelScale;

  // Store the 6 normalized frustum planes + 4 lateral prism half-spaces
  // (-1 <= row.p + w <= 1, normalized) in flat scratch storage.
  _storeNormalizedHalfSpace(0, receiverFrustum.plane0);
  _storeNormalizedHalfSpace(1, receiverFrustum.plane1);
  _storeNormalizedHalfSpace(2, receiverFrustum.plane2);
  _storeNormalizedHalfSpace(3, receiverFrustum.plane3);
  _storeNormalizedHalfSpace(4, receiverFrustum.plane4);
  _storeNormalizedHalfSpace(5, receiverFrustum.plane5);
  _storeHalfSpace(6, rx, ry, rz, (m[12] + 1.0) * invRightScale);
  _storeHalfSpace(7, -rx, -ry, -rz, (1.0 - m[12]) * invRightScale);
  _storeHalfSpace(8, upx, upy, upz, (m[13] + 1.0) * invUpScale);
  _storeHalfSpace(9, -upx, -upy, -upz, (1.0 - m[13]) * invUpScale);

  // The receiver volume's vertices, projected onto the light plane.
  final h = _halfSpacesScratch;
  var pointCount = 0;
  for (var i = 0; i < _kHalfSpaceCount - 2; i++) {
    final ia = i * 4;
    final ax = h[ia];
    final ay = h[ia + 1];
    final az = h[ia + 2];
    final ac = h[ia + 3];
    for (var j = i + 1; j < _kHalfSpaceCount - 1; j++) {
      final ib = j * 4;
      final bx = h[ib];
      final by = h[ib + 1];
      final bz = h[ib + 2];
      final bc = h[ib + 3];
      final abx = ay * bz - az * by;
      final aby = az * bx - ax * bz;
      final abz = ax * by - ay * bx;
      for (var k = j + 1; k < _kHalfSpaceCount; k++) {
        final ic = k * 4;
        final cx = h[ic];
        final cy = h[ic + 1];
        final cz = h[ic + 2];
        final cc = h[ic + 3];
        final bcx = by * cz - bz * cy;
        final bcy = bz * cx - bx * cz;
        final bcz = bx * cy - by * cx;
        final det = ax * bcx + ay * bcy + az * bcz;
        if (det.abs() < 1e-9) continue;
        final cax = cy * az - cz * ay;
        final cay = cz * ax - cx * az;
        final caz = cx * ay - cy * ax;
        final invDet = 1.0 / det;
        final px = (bcx * -ac + cax * -bc + abx * -cc) * invDet;
        final py = (bcy * -ac + cay * -bc + aby * -cc) * invDet;
        final pz = (bcz * -ac + caz * -bc + abz * -cc) * invDet;
        if (!_insideAllHalfSpaces(px, py, pz)) continue;
        _pointsXScratch[pointCount] = rx * px + ry * py + rz * pz;
        _pointsYScratch[pointCount] = upx * px + upy * py + upz * pz;
        pointCount++;
      }
    }
  }
  final hullLen = _convexHullScratch(pointCount);
  if (hullLen < 3) return null;

  final planes = <Plane>[];
  // Receiver faces that point away from the sun still bound the sweep.
  for (var i = 0; i < 6; i++) {
    final base = i * 4;
    final nx = h[base];
    final ny = h[base + 1];
    final nz = h[base + 2];
    if (nx * tx + ny * ty + nz * tz < -1e-9) {
      planes.add(
        Plane.normalconstant(Vector3(nx, ny, nz), h[base + 3] + margin),
      );
    }
  }
  // The tile's sides in light-plane coordinates. A hull edge lying on one is
  // looser than the light frustum's own side plane, so it is skipped.
  final minX = (-1.0 - m[12]) * invRightScale;
  final maxX = (1.0 - m[12]) * invRightScale;
  final minY = (-1.0 - m[13]) * invUpScale;
  final maxY = (1.0 - m[13]) * invUpScale;
  final sideTolerance = 1e-5 / math.min(rightScale, upScale);
  bool onSide(double a, double b, double side) =>
      (a - side).abs() < sideTolerance && (b - side).abs() < sideTolerance;
  // Silhouette planes run along the light, through each hull edge.
  for (var i = 0; i < hullLen; i++) {
    final ai = _hullIndicesScratch[i];
    final bi = _hullIndicesScratch[(i + 1) % hullLen];
    final ax = _pointsXScratch[ai];
    final ay = _pointsYScratch[ai];
    final bx = _pointsXScratch[bi];
    final by = _pointsYScratch[bi];
    if (onSide(ax, bx, minX) ||
        onSide(ax, bx, maxX) ||
        onSide(ay, by, minY) ||
        onSide(ay, by, maxY)) {
      continue;
    }
    final nx = -(by - ay);
    final ny = bx - ax;
    final length = math.sqrt(nx * nx + ny * ny);
    if (length < 1e-12) continue;
    final invLength = 1.0 / length;
    final ux = nx * invLength;
    final uy = ny * invLength;
    planes.add(
      Plane.normalconstant(
        Vector3(rx * ux + upx * uy, ry * ux + upy * uy, rz * ux + upz * uy),
        -(ux * ax + uy * ay) + margin,
      ),
    );
  }
  return planes;
}

// Fixed scratch storage for [shadowReceiverCullingPlanes]: 10 half-spaces
// intersect in at most C(10, 3) = 120 vertices.
const int _kHalfSpaceCount = 10;
const int _kMaxIntersections = 120;
final Float64List _halfSpacesScratch = Float64List(_kHalfSpaceCount * 4);
final Float64List _pointsXScratch = Float64List(_kMaxIntersections);
final Float64List _pointsYScratch = Float64List(_kMaxIntersections);
final Int32List _hullIndicesScratch = Int32List(_kMaxIntersections * 2);

void _storeNormalizedHalfSpace(int index, Plane plane) {
  final n = plane.normal;
  final nx = n.x;
  final ny = n.y;
  final nz = n.z;
  final invLen = 1.0 / math.sqrt(nx * nx + ny * ny + nz * nz);
  final base = index * 4;
  _halfSpacesScratch[base] = nx * invLen;
  _halfSpacesScratch[base + 1] = ny * invLen;
  _halfSpacesScratch[base + 2] = nz * invLen;
  _halfSpacesScratch[base + 3] = plane.constant * invLen;
}

void _storeHalfSpace(int index, double nx, double ny, double nz, double c) {
  final base = index * 4;
  _halfSpacesScratch[base] = nx;
  _halfSpacesScratch[base + 1] = ny;
  _halfSpacesScratch[base + 2] = nz;
  _halfSpacesScratch[base + 3] = c;
}

// Tolerant, so roundoff never drops a real vertex (which would shrink the
// hull); a stray near-vertex only enlarges it.
bool _insideAllHalfSpaces(double px, double py, double pz) {
  final tolerance =
      1e-6 * math.max(1.0, math.max(px.abs(), math.max(py.abs(), pz.abs())));
  final h = _halfSpacesScratch;
  for (var base = 0; base < _kHalfSpaceCount * 4; base += 4) {
    if (h[base] * px + h[base + 1] * py + h[base + 2] * pz + h[base + 3] <
        -tolerance) {
      return false;
    }
  }
  return true;
}

double _crossIdx(int oi, int ai, int bi) {
  final ox = _pointsXScratch[oi];
  final oy = _pointsYScratch[oi];
  return (_pointsXScratch[ai] - ox) * (_pointsYScratch[bi] - oy) -
      (_pointsYScratch[ai] - oy) * (_pointsXScratch[bi] - ox);
}

/// Counter-clockwise convex hull (monotone chain) over the first [pointCount]
/// entries of [_pointsXScratch]/[_pointsYScratch], writing hull vertex indices
/// into [_hullIndicesScratch] and returning the hull length.
int _convexHullScratch(int pointCount) {
  if (pointCount < 3) return pointCount;
  // Insertion sort in place by (x, y); clipped frustum prisms yield ~8-24
  // vertices, so this stays fast with zero allocations or comparator closures.
  for (var i = 1; i < pointCount; i++) {
    final x = _pointsXScratch[i];
    final y = _pointsYScratch[i];
    var j = i - 1;
    while (j >= 0 &&
        (_pointsXScratch[j] > x ||
            (_pointsXScratch[j] == x && _pointsYScratch[j] > y))) {
      _pointsXScratch[j + 1] = _pointsXScratch[j];
      _pointsYScratch[j + 1] = _pointsYScratch[j];
      j--;
    }
    _pointsXScratch[j + 1] = x;
    _pointsYScratch[j + 1] = y;
  }

  final hull = _hullIndicesScratch;
  var hullLen = 0;
  for (var i = 0; i < pointCount; i++) {
    while (hullLen >= 2 &&
        _crossIdx(hull[hullLen - 2], hull[hullLen - 1], i) <= 0) {
      hullLen--;
    }
    hull[hullLen++] = i;
  }
  final lowerLength = hullLen + 1;
  for (var i = pointCount - 2; i >= 0; i--) {
    while (hullLen >= lowerLength &&
        _crossIdx(hull[hullLen - 2], hull[hullLen - 1], i) <= 0) {
      hullLen--;
    }
    hull[hullLen++] = i;
  }
  return hullLen - 1;
}
