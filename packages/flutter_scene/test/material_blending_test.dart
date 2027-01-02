// ignore_for_file: implementation_imports
import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/material_blending.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/scene_encoder.dart' show compareTreeOrder;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

class _StubGeometry extends Geometry {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) => throw UnsupportedError('stub');
}

class _StubMaterial extends Material {
  _StubMaterial({this.opaque = true});

  final bool opaque;

  @override
  bool isOpaque() => opaque;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) => throw UnsupportedError('stub');
}

RenderItem _itemOf(Node node) =>
    RenderItem(geometry: _StubGeometry(), material: _StubMaterial())
      ..sourceNode = node;

void main() {
  group('blending', () {
    test('every mode that does not cover leaves the destination alpha '
        'alone', () {
      // The modes that cover what is behind by their alpha.
      const covering = {
        MaterialBlending.normal,
        MaterialBlending.orderIndependent,
        MaterialBlending.depthPrepass,
      };
      for (final mode in MaterialBlending.values) {
        final equation = blendEquationFor(mode);
        expect(equation.alphaBlendOperation, gpu.BlendOperation.add);
        if (covering.contains(mode)) {
          expect(equation.sourceAlphaBlendFactor, gpu.BlendFactor.one);
          expect(
            equation.destinationAlphaBlendFactor,
            gpu.BlendFactor.oneMinusSourceAlpha,
          );
        } else {
          expect(equation.sourceAlphaBlendFactor, gpu.BlendFactor.zero);
          expect(equation.destinationAlphaBlendFactor, gpu.BlendFactor.one);
        }
      }
    });

    test('each mode combines color as documented', () {
      final expected = {
        MaterialBlending.normal: (
          gpu.BlendOperation.add,
          gpu.BlendFactor.one,
          gpu.BlendFactor.oneMinusSourceAlpha,
        ),
        MaterialBlending.additive: (
          gpu.BlendOperation.add,
          gpu.BlendFactor.one,
          gpu.BlendFactor.one,
        ),
        MaterialBlending.multiply: (
          gpu.BlendOperation.add,
          gpu.BlendFactor.destinationColor,
          gpu.BlendFactor.oneMinusSourceAlpha,
        ),
        MaterialBlending.screen: (
          gpu.BlendOperation.add,
          gpu.BlendFactor.one,
          gpu.BlendFactor.oneMinusSourceColor,
        ),
        MaterialBlending.subtract: (
          gpu.BlendOperation.reverseSubtract,
          gpu.BlendFactor.one,
          gpu.BlendFactor.one,
        ),
      };
      for (final MapEntry(key: mode, value: (op, source, dest))
          in expected.entries) {
        final equation = blendEquationFor(mode);
        expect(equation.colorBlendOperation, op, reason: mode.name);
        expect(equation.sourceColorBlendFactor, source, reason: mode.name);
        expect(equation.destinationColorBlendFactor, dest, reason: mode.name);
      }
    });

    test('the order independent and depth pre-pass modes blend as normal '
        'where they draw sorted', () {
      for (final mode in [
        MaterialBlending.orderIndependent,
        MaterialBlending.depthPrepass,
      ]) {
        final equation = blendEquationFor(mode);
        final normal = blendEquationFor(MaterialBlending.normal);
        expect(equation.colorBlendOperation, normal.colorBlendOperation);
        expect(equation.sourceColorBlendFactor, normal.sourceColorBlendFactor);
        expect(
          equation.destinationColorBlendFactor,
          normal.destinationColorBlendFactor,
        );
        // Null is premultiplied source over.
        expect(blendStateFor(mode), isNull);
      }
    });

    test('the order independent layer sums in one target and multiplies in '
        'the other', () {
      const sum = MaterialBlendState.accumulate;
      for (final factor in [
        sum.sourceColorFactor,
        sum.destinationColorFactor,
        sum.sourceAlphaFactor,
        sum.destinationAlphaFactor,
      ]) {
        expect(factor, MaterialBlendFactor.one);
      }
      const reveal = MaterialBlendState.reveal;
      expect(reveal.sourceColorFactor, MaterialBlendFactor.zero);
      expect(reveal.sourceAlphaFactor, MaterialBlendFactor.zero);
      expect(
        reveal.destinationColorFactor,
        MaterialBlendFactor.oneMinusSourceAlpha,
      );
      expect(
        reveal.destinationAlphaFactor,
        MaterialBlendFactor.oneMinusSourceAlpha,
      );
    });

    test('a depth draw ahead of a blend leaves color alone', () {
      const keep = MaterialBlendState.keepDestination;
      expect(keep.sourceColorFactor, MaterialBlendFactor.zero);
      expect(keep.destinationColorFactor, MaterialBlendFactor.one);
      expect(keep.sourceAlphaFactor, MaterialBlendFactor.zero);
      expect(keep.destinationAlphaFactor, MaterialBlendFactor.one);
    });

    test('one surface alone composites as source over', () {
      // What the layer's two targets hold after one premultiplied surface,
      // and the premultiplied layer the composite makes of them.
      const color = [0.3, 0.2, 0.1];
      const alpha = 0.4;
      final premultiplied = [for (final c in color) c * alpha];
      const revealage = 1 - alpha;
      const coverage = 1 - revealage;
      for (var i = 0; i < 3; i++) {
        final average = premultiplied[i] / alpha;
        expect(average * coverage, closeTo(premultiplied[i], 1e-9));
      }
      expect(coverage, closeTo(alpha, 1e-9));
    });

    test('several surfaces share their coverage by alpha, in any order', () {
      // Two surfaces a and b over a background, through the layer's sums.
      double layered(List<(double, double)> surfaces, double background) {
        var sumColor = 0.0;
        var sumAlpha = 0.0;
        var revealage = 1.0;
        for (final (color, alpha) in surfaces) {
          sumColor += color * alpha;
          sumAlpha += alpha;
          revealage *= 1 - alpha;
        }
        return sumColor / sumAlpha * (1 - revealage) + background * revealage;
      }

      const a = (0.9, 0.5);
      const b = (0.1, 0.25);
      expect(layered([a, b], 0.5), layered([b, a], 0.5));
      // Sorted blending gives two answers for the two orders, and the
      // layer's lies between them.
      double over(List<(double, double)> backToFront, double background) {
        var result = background;
        for (final (color, alpha) in backToFront) {
          result = color * alpha + result * (1 - alpha);
        }
        return result;
      }

      final one = over([a, b], 0.5);
      final other = over([b, a], 0.5);
      final layer = layered([a, b], 0.5);
      expect(layer, greaterThan(one < other ? one : other));
      expect(layer, lessThan(one < other ? other : one));
    });

    test('only an opaque material blending normally draws opaque', () {
      final opaque = _StubMaterial();
      expect(opaque.drawsOpaque, isTrue);
      for (final mode in MaterialBlending.values.skip(1)) {
        opaque.blending = mode;
        expect(opaque.drawsOpaque, isFalse, reason: mode.name);
        expect(opaque.depthPrepassParticipates, isFalse, reason: mode.name);
      }
      expect(_StubMaterial(opaque: false).drawsOpaque, isFalse);
    });

    test('a custom blend state draws an opaque material translucent', () {
      final material = _StubMaterial()
        ..blendState = MaterialBlendState.additive;
      expect(material.drawsOpaque, isFalse);
      expect(material.depthPrepassParticipates, isFalse);
      material.blendState = null;
      expect(material.drawsOpaque, isTrue);
    });
  });

  group('tree order', () {
    test('the pre-pass numbers nodes in pre-order', () {
      final a = Node(name: 'a');
      final a1 = Node(name: 'a1');
      final a2 = Node(name: 'a2');
      final b = Node(name: 'b');
      final root = Node()
        ..addAll([
          a..addAll([a1, a2]),
          b,
        ]);
      root.debugMountInto(RenderScene());
      root.scenePrePass(0);
      final indices = [root, a, a1, a2, b].map((n) => n.treeIndex).toList();
      for (var i = 1; i < indices.length; i++) {
        expect(indices[i], indices[i - 1] + 1);
      }
    });

    test('ties sort into tree order, then creation order', () {
      // Long enough that the sort is not a stable insertion sort.
      final root = Node();
      final items = <RenderItem>[];
      for (var i = 0; i < 40; i++) {
        final group = Node(name: 'g$i');
        final leaf = Node(name: 'l$i');
        root.add(group..add(leaf));
        items
          ..add(_itemOf(group))
          ..add(_itemOf(leaf))
          ..add(_itemOf(leaf));
      }
      root.debugMountInto(RenderScene());
      root.scenePrePass(0);
      final shuffled = [...items]..shuffle(math.Random(7));
      shuffled.sort(compareTreeOrder);
      expect(shuffled, items);
    });
  });
}
