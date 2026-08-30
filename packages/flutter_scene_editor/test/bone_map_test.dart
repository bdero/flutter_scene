// Covers bone-map auto-proposal: the normalization that lets rigs differing
// only by export convention map with no hand editing, and the ambiguity rule
// that refuses to guess.

import 'package:flutter_test/flutter_test.dart';

// ignore: implementation_imports
import 'package:flutter_scene_editor/src/animation/bone_map_editor.dart';

void main() {
  test('a namespace prefix maps onto the bare rig name', () {
    final proposal = proposeBoneMap(
      ['mixamorig:Hips', 'mixamorig:LeftArm'],
      ['Hips', 'LeftArm', 'RightArm'],
    );
    expect(proposal, {
      'mixamorig:Hips': 'Hips',
      'mixamorig:LeftArm': 'LeftArm',
    });
  });

  test('separators and case do not block a match', () {
    final proposal = proposeBoneMap(
      ['left_upper_arm', 'Spine.001'],
      ['LeftUpperArm', 'spine001'],
    );
    expect(proposal, {
      'left_upper_arm': 'LeftUpperArm',
      'Spine.001': 'spine001',
    });
  });

  test('an ambiguous match is skipped rather than guessed', () {
    // Both rig names normalize to "hips", so neither is a confident target.
    final proposal = proposeBoneMap(['Hips'], ['hips', 'HIPS']);
    expect(proposal, isEmpty);
  });

  test('a name that already binds is not mapped onto itself', () {
    expect(proposeBoneMap(['Hips'], ['Hips']), isEmpty);
  });

  test('a name with no counterpart is left unmapped', () {
    expect(proposeBoneMap(['Tail'], ['Hips', 'Spine']), isEmpty);
  });
}
