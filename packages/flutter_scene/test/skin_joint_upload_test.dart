// Covers the deferred joint upload: a skin computes its matrices into a ring
// slot on each tick, uploads only when the scene flushes it, and reuses an
// unflushed slot so the previous slot is always one the GPU was given. Also
// covers the drawn-frame bookkeeping the joint palettes read.

// ignore_for_file: invalid_use_of_internal_member

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

void main() {
  test('an unflushed slot is reused and a flushed one advances', () {
    if (!gpuAvailable()) return;
    final skin = Skin();
    skin.joints.add(Node());
    skin.inverseBindMatrices.add(Matrix4.identity());

    final first = skin.getJointsTexture();
    // A held frame flushes nothing, so the next tick writes the same slot.
    expect(skin.getJointsTexture(), same(first));

    skin.flushJointsUpload();
    final second = skin.getJointsTexture();
    expect(second, isNot(same(first)));
    expect(skin.getPreviousJointsTexture(), same(first));
  });

  test('committed frames feed the previous palette', () {
    if (!gpuAvailable()) return;
    final joint = Node();
    final skin = Skin();
    skin.joints.add(joint);
    skin.inverseBindMatrices.add(Matrix4.identity());
    // A palette row's w is the joint's x translation.
    double translation({bool previous = false}) =>
        skin.jointPalette(null, 12, previous: previous)[3];

    joint.localTransform = Matrix4.translationValues(1, 0, 0);
    final first = skin.getJointsTexture();
    skin.commitJointMatrices(uploadTexture: false);
    expect(translation(), 1);
    expect(translation(previous: true), 1);

    // Not uploaded, so the texture slot stays put.
    joint.localTransform = Matrix4.translationValues(2, 0, 0);
    expect(skin.getJointsTexture(), same(first));
    skin.commitJointMatrices(uploadTexture: false);
    expect(translation(), 2);
    expect(translation(previous: true), 1);

    // A held frame commits nothing, so the previous pose is the last drawn.
    joint.localTransform = Matrix4.translationValues(3, 0, 0);
    skin.getJointsTexture();
    joint.localTransform = Matrix4.translationValues(4, 0, 0);
    skin.getJointsTexture();
    skin.commitJointMatrices(uploadTexture: false);
    expect(translation(), 4);
    expect(translation(previous: true), 2);
  });
}
