import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_scene/scene.dart';
import 'package:scene_groom/scene_groom.dart';
import 'package:vector_math/vector_math.dart';

/// Loads the shared converted Alembic fixture. A stride allows a smaller
/// screen-space groom to retain the source points and widths of selected hairs.
Future<StrandGeometry> loadFurStrands({int stride = 1}) async =>
    strandGeometry(await loadFurStrandBytes(), stride: stride);

Future<ByteData> loadFurStrandBytes() async {
  final packed = await rootBundle.load(
    'assets/fur_strands/silver-down.strands.gz',
  );
  return GroomArchive.inflate(
    packed.buffer.asUint8List(packed.offsetInBytes, packed.lengthInBytes),
  );
}

Future<GroomMetadata> loadFurStrandMetadata(String path) async =>
    GroomMetadata.fromJson(
      (jsonDecode(await rootBundle.loadString(path)) as Map)
          .cast<String, Object?>(),
    );

/// An authored coat profile for fitting the imported groom to a character.
typedef StrandFit =
    ({
      double length,
      double width,
      Vector3 comb,
      Vector3 rootColor,
      Vector3 tipColor,
    })
    Function(Vector3 root, int strand);

/// Loads centerlines from a static, build-time Alembic conversion.
StrandGeometry strandGeometry(
  ByteData data, {
  int stride = 1,
  bool adjustableDensity = false,
  GroomMetadata? metadata,
  double Function(Vector3 root)? cutout,
  StrandFit? fit,
  double Function(Vector3 position)? strandClearance,
  ({List<FurSegment> segments, bool Function(Vector3, int) select})? guards,
}) {
  return fitFurStrands(
    data,
    stride: stride,
    metadata: metadata,
    cutout: cutout,
    fit: fit,
    strandClearance: strandClearance,
    guards: guards,
  ).buildGeometry(adjustableDensity: adjustableDensity);
}

/// Places a fixture root on an authored surface in the groom's local space.
typedef StrandPlacement =
    ({Vector3 position, Vector3 normal}) Function(Vector3 root);

/// Fitted centerlines shared by the ribbon and weighted visibility examples.
FittedFurStrands fitFurStrands(
  ByteData data, {
  int stride = 1,
  GroomMetadata? metadata,
  double Function(Vector3 root)? cutout,
  StrandFit? fit,
  StrandPlacement? placement,
  bool Function(Vector3 root, int index)? selectRoot,
  Quaternion? sourceRotation,
  double Function(Vector3 position)? strandClearance,
  GroomClearance? clearanceVolume,
  ({List<FurSegment> segments, bool Function(Vector3, int) select})? guards,
}) {
  if (stride < 1) throw ArgumentError.value(stride, 'stride');
  final archive = GroomArchive.fromBytes(data);
  final strandCount = archive.strandCount;

  if (metadata != null && metadata.strandIds.length != strandCount) {
    throw const FormatException(
      'Groom metadata does not match the strand cache.',
    );
  }
  final point = Vector3.zero();
  final root = Vector3.zero();
  final tip = Vector3.zero();
  final previous = Vector3.zero();
  final previousSurfaceSample = Vector3.zero();
  void loadPosition(Vector3 into, int index) {
    archive.readPosition(index, into);
    sourceRotation?.rotate(into);
  }

  final activeCurves = Uint8List(strandCount);
  final widths = Float32List(strandCount);
  var selectedPoints = 0;
  var selectedStrands = 0;
  var previousOffset = 0;
  for (var strand = 0; strand < strandCount; strand++) {
    final end = archive.offset(strand + 1);
    if (strand % stride == 0) {
      loadPosition(root, previousOffset);
      final selected = selectRoot?.call(root, strand) ?? true;
      final width = selected ? (cutout?.call(root) ?? 1.0) : 0.0;
      if (width > 0) {
        widths[strand] = width;
        activeCurves[strand] = 1;
        selectedPoints += end - previousOffset;
        selectedStrands++;
      }
    }
    previousOffset = end;
  }

  if (selectedStrands == 0) {
    throw const FormatException('The filter removed every strand.');
  }
  final positions = Float32List(selectedPoints * 3);
  final normals = Float32List(selectedPoints * 3);
  final depths = Float32List(selectedPoints * 3);
  final radii = Float32List(selectedPoints);
  final colors = fit == null ? null : Float32List(selectedPoints * 4);
  final offsets = Uint32List(selectedStrands + 1);

  var end = 0;
  var pointIndex = 0;
  var curveIndex = 0;
  for (var strand = 0; strand < strandCount; strand++) {
    final start = end;
    end = archive.offset(strand + 1);
    if (activeCurves[strand] == 0) continue;
    loadPosition(root, start);
    final sourceNormal = root.normalized();
    final placed = placement?.call(root);
    final normal = placed?.normal ?? sourceNormal;
    final rotation = placed == null
        ? null
        : Quaternion.fromTwoVectors(sourceNormal, normal);
    final widthScale = widths[strand];
    final profile = fit?.call(root, strand);
    final keepGuard = guards?.select(root, strand) ?? false;
    var curlLength = 0.0;
    if (profile != null) {
      loadPosition(tip, end - 1);
      curlLength = tip.distanceTo(root) * widthScale;
    }
    var clipped = false;
    for (var sample = start; sample < end; sample++) {
      loadPosition(point, sample);
      final u = (sample - start) / (end - start - 1);
      if (profile != null) {
        final lift = 1 + (profile.length - 1) * widthScale;
        point
          ..sub(root)
          ..scale(lift)
          ..add(root)
          ..addScaled(profile.comb, curlLength * u * u);
        final gradient = u * u * (3 - 2 * u);
        for (var channel = 0; channel < 3; channel++) {
          colors![pointIndex * 4 + channel] =
              profile.rootColor[channel] +
              (profile.tipColor[channel] - profile.rootColor[channel]) *
                  gradient;
        }
        colors![pointIndex * 4 + 3] = 1;
      }
      if (rotation != null) {
        point.sub(root);
        rotation.rotate(point);
        point.add(placed!.position);
      }
      point.copyIntoArray(positions, pointIndex * 3);
      normal.copyIntoArray(normals, pointIndex * 3);
      var clearance = strandClearance?.call(point) ?? 1.0;
      final volume = clearanceVolume;
      if (volume != null) {
        final factor = sample == start
            ? volume.sample(point)
            : volume.sampleSegment(previousSurfaceSample, point);
        if (!clipped && factor == 0) {
          if (sample != start) radii[pointIndex - 1] = 0;
          clipped = true;
        }
        clearance *= clipped ? 0 : factor;
        previousSurfaceSample.setFrom(point);
      }
      radii[pointIndex] =
          archive.radius(sample) *
          widthScale *
          (profile?.width ?? 1.0) *
          clearance;
      if (keepGuard) {
        if (sample > start &&
            (radii[pointIndex - 1] + radii[pointIndex]) > 1e-6) {
          guards!.segments.add(
            FurSegment(
              previous.clone(),
              point.clone(),
              radii[pointIndex - 1],
              radii[pointIndex],
            ),
          );
        }
        previous.setFrom(point);
      }
      for (var light = 0; light < 3; light++) {
        depths[pointIndex * 3 + light] = archive.opticalDepth(sample, light);
      }
      pointIndex++;
    }
    offsets[++curveIndex] = pointIndex;
  }

  return FittedFurStrands._(
    offsets: offsets,
    metadata: metadata == null || selectedStrands == strandCount
        ? metadata
        : GroomMetadata(
            strandIds: [
              for (var i = 0; i < strandCount; i++)
                if (activeCurves[i] != 0) metadata.strandIds[i],
            ],
            groupIds: [
              for (var i = 0; i < strandCount; i++)
                if (activeCurves[i] != 0) metadata.groupIds?[i] ?? 0,
            ],
            guideIds: [
              for (var i = 0; i < strandCount; i++)
                if (activeCurves[i] != 0) metadata.guideIds?[i] ?? -1,
            ],
            rootUvs: metadata.rootUvs == null
                ? null
                : [
                    for (var i = 0; i < strandCount; i++)
                      if (activeCurves[i] != 0) ...[
                        metadata.rootUvs![i * 2],
                        metadata.rootUvs![i * 2 + 1],
                      ],
                  ],
          ),
    positions: positions,
    radii: radii,
    normals: normals,
    colors: colors,
    lightDepth: depths,
  );
}

class FittedFurStrands {
  FittedFurStrands._({
    required Uint32List offsets,
    required Float32List positions,
    required Float32List radii,
    required Float32List normals,
    required Float32List? colors,
    required Float32List lightDepth,
    required GroomMetadata? metadata,
  }) : _offsets = offsets,
       _positions = positions,
       _radii = radii,
       _normals = normals,
       _colors = colors,
       _lightDepth = lightDepth,
       _metadata = metadata;

  final Uint32List _offsets;
  final Float32List _positions, _radii, _normals, _lightDepth;
  final Float32List? _colors;
  final GroomMetadata? _metadata;

  StrandGeometry buildGeometry({bool adjustableDensity = false}) {
    return GroomAsset(
      offsets: _offsets,
      positions: _positions,
      radii: _radii,
      normals: _normals,
      colors: _colors,
      metadata: _metadata,
      attributes: {
        'light_depth': MeshAttributeData(_lightDepth, components: 3),
      },
    ).buildGeometry(
      radiusSpace: StrandRadiusSpace.world,
      adjustableDensity: adjustableDensity,
      opacitySampleLimit: adjustableDensity ? 1800 : 0,
    );
  }

  StrandVisibilityGroom buildVisibilityGroom(
    Node anchor, {
    required double radiusScale,
    required int curveBudget,
    int shadowCurveBudget = 2100,
    ({Vector3 position, double amount}) Function(
      Vector3 root,
      Vector3 position,
      Vector3 normal,
      double tip,
    )?
    wetPose,
  }) {
    final colors = _colors;
    if (colors == null) {
      throw StateError(
        'The visibility example requires fitted strand pigment.',
      );
    }
    final pigment = Float32List(_positions.length);
    final widths = Float32List(_radii.length);
    for (var point = 0; point < _radii.length; point++) {
      pigment.setRange(point * 3, point * 3 + 3, colors, point * 4);
      widths[point] = _radii[point] * radiusScale;
    }
    final wetPositions = wetPose == null
        ? null
        : Float32List(_positions.length);
    final wetMask = wetPose == null ? null : Float32List(_radii.length);
    if (wetPose != null) {
      for (var curve = 0; curve < _offsets.length - 1; curve++) {
        final first = _offsets[curve], last = _offsets[curve + 1] - 1;
        final root = Vector3.array(_positions, first * 3);
        final normal = Vector3.array(_normals, first * 3);
        for (var point = first; point <= last; point++) {
          final wet = wetPose(
            root,
            Vector3.array(_positions, point * 3),
            normal,
            (point - first) / (last - first),
          );
          wet.position.copyIntoArray(wetPositions!, point * 3);
          wetMask![point] = wet.amount;
        }
      }
    }
    return StrandVisibilityGroom(
      anchor: anchor,
      offsets: _offsets,
      positions: _positions,
      radii: widths,
      pigment: pigment,
      normals: _normals,
      wetPositions: wetPositions,
      wetMask: wetMask,
      curveBudget: curveBudget,
      shadowCurveBudget: shadowCurveBudget,
    );
  }
}
