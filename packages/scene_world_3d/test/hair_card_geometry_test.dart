import 'dart:io';

import 'package:scene_world_3d/scene.dart';
import 'package:scene_world_3d/src/fmat/fmat.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

HairCardSample sample(double y, {double width = 2, double? v}) =>
    HairCardSample(position: Vector3(0, y, 0), width: width, v: v);

void main() {
  test('the built-in shader uses coverage and linearizes only pigment', () {
    final source = File('assets/materials/hair_card.fmat').readAsStringSync();
    final compiled = compileFmat(source);
    expect(compiled.material.alphaToCoverage, isTrue);
    expect(compiled.glsl, contains('SRGBToLinear(texel.rgb)'));
    expect(compiled.glsl, contains('ApplyAlphaToCoverage'));
  });

  test('atlas mapping uses curve length and retains local UVs', () {
    final data = buildHairCardMeshData([
      HairCardGuide(
        samples: [sample(0), sample(1, width: 1), sample(4, width: 0)],
        atlas: (u0: .25, v0: .25, u1: .5, v1: .75),
      ),
    ]);
    expect(data.positions.sublist(0, 6), [-1, 0, 0, 1, 0, 0]);
    expect(data.positions.sublist(6, 12), [-.5, 1, 0, .5, 1, 0]);
    expect(data.texCoords!.sublist(4, 8), [.25, .375, .5, .375]);
    expect(data.texCoords1!.sublist(4, 8), [0, .25, 1, .25]);
    expect(data.tangents!.sublist(0, 4), [1, 0, 0, 1]);
    expect(data.triangleCount, 3);
    expect(data.findWindingIssues(), isEmpty);
  });

  test('authored parameterization and roll survive UV atlas placement', () {
    final data = buildHairCardMeshData([
      HairCardGuide(
        samples: [
          HairCardSample(
            position: Vector3.zero(),
            width: 2,
            across: Vector3(0, 0, 1),
            v: 0,
          ),
          sample(1, v: .625),
          sample(4, v: 1),
        ],
      ),
    ]);
    expect(data.positions.sublist(0, 6), [0, 0, -1, 0, 0, 1]);
    expect(data.positions.sublist(6, 12), [0, 1, -1, 0, 1, 1]);
    expect(data.texCoords!.sublist(4, 8), [0, .625, 1, .625]);
  });

  test('duplicate points and mixed UV parameterizations fail early', () {
    expect(
      () => buildHairCardMeshData([
        HairCardGuide(samples: [sample(0), sample(0)]),
      ]),
      throwsArgumentError,
    );
    expect(
      () => HairCardGuide(samples: [sample(0, v: 0), sample(1)]),
      throwsArgumentError,
    );
  });
}
