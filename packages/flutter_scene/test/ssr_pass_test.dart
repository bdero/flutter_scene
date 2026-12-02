import 'package:scene_world_3d/src/render/render_graph.dart';
import 'package:scene_world_3d/src/render/ssr_pass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ssrUsesExactHalfResolutionDepth matches halfResolutionDimension', () {
    expect(
      ssrUsesExactHalfResolutionDepth(
        fullWidth: 1920,
        fullHeight: 1080,
        traceWidth: 1920,
        traceHeight: 1080,
      ),
      isFalse,
    );
    expect(
      ssrUsesExactHalfResolutionDepth(
        fullWidth: 1920,
        fullHeight: 1080,
        traceWidth: scaledResolutionDimension(1920, 0.5),
        traceHeight: scaledResolutionDimension(1080, 0.5),
      ),
      isTrue,
    );
    expect(
      ssrUsesExactHalfResolutionDepth(
        fullWidth: 1921,
        fullHeight: 1081,
        traceWidth: scaledResolutionDimension(1921, 0.5),
        traceHeight: scaledResolutionDimension(1081, 0.5),
      ),
      isTrue,
    );
    expect(
      ssrUsesExactHalfResolutionDepth(
        fullWidth: 1920,
        fullHeight: 1080,
        traceWidth: scaledResolutionDimension(1920, 0.75),
        traceHeight: scaledResolutionDimension(1080, 0.75),
      ),
      isFalse,
    );
  });

  test(
    'ssrTraceDepthUvMap aligns exact 2x texels (tx, ty) to (2*tx, 2*ty)',
    () {
      for (final (fullW, fullH) in const [(1920, 1080), (1921, 1081)]) {
        final traceW = halfResolutionDimension(fullW);
        final traceH = halfResolutionDimension(fullH);
        final map = ssrTraceDepthUvMap(
          fullWidth: fullW,
          fullHeight: fullH,
          traceWidth: traceW,
          traceHeight: traceH,
          exactHalfRes: true,
        );
        for (final tx in [0, 1, traceW ~/ 2, traceW - 1]) {
          final traceU = (tx + 0.5) / traceW;
          final mappedU = traceU * map[0] + map[2];
          expect(mappedU, closeTo((2 * tx + 0.5) / fullW, 1e-12));
        }
        for (final ty in [0, 1, traceH ~/ 2, traceH - 1]) {
          final traceV = (ty + 0.5) / traceH;
          final mappedV = traceV * map[1] + map[3];
          expect(mappedV, closeTo((2 * ty + 0.5) / fullH, 1e-12));
        }
      }
    },
  );

  test('ssrTraceDepthUvMap returns identity when not exact 2x', () {
    expect(
      ssrTraceDepthUvMap(
        fullWidth: 1920,
        fullHeight: 1080,
        traceWidth: 1920,
        traceHeight: 1080,
        exactHalfRes: false,
      ),
      equals(const <double>[1.0, 1.0, 0.0, 0.0]),
    );
    expect(
      ssrTraceDepthUvMap(
        fullWidth: 1920,
        fullHeight: 1080,
        traceWidth: 1440,
        traceHeight: 810,
        exactHalfRes: false,
      ),
      equals(const <double>[1.0, 1.0, 0.0, 0.0]),
    );
  });
}
