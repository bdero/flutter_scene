// ignore: implementation_imports
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:flutter_test/flutter_test.dart';

extension type const _GlowFeature._(String name) implements FmatFeature {
  static const rim = _GlowFeature._('rim');
  static const pulse = _GlowFeature._('pulse');
}

const _glow = FmatSource<_GlowFeature>('shaders/glow.fmat');

void main() {
  test('a definition holds its source and features', () {
    final definition = FmatDefinition.unrecorded(_glow, const {
      _GlowFeature.rim,
    });
    expect(definition.source, _glow);
    expect(definition.features, {_GlowFeature.rim});
    expect(definition.has(_GlowFeature.rim), isTrue);
    expect(definition.has(_GlowFeature.pulse), isFalse);
    expect(
      () => definition.features.add(_GlowFeature.pulse),
      throwsA(anything),
    );
  });

  test('the same source and features are one definition', () {
    final a = FmatDefinition.unrecorded(_glow, const [
      _GlowFeature.pulse,
      _GlowFeature.rim,
    ]);
    final b = FmatDefinition.unrecorded(_glow, const [
      _GlowFeature.rim,
      _GlowFeature.pulse,
      _GlowFeature.rim,
    ]);
    expect(b, same(a));
    expect(a.key, 'shaders/glow.fmat#pulse,rim');

    expect(FmatDefinition.unrecorded(_glow), isNot(same(a)));
    expect(FmatDefinition.unrecorded(_glow).key, 'shaders/glow.fmat#');
    expect(
      FmatDefinition.unrecorded(
        const FmatSource<_GlowFeature>('shaders/other.fmat'),
        const [_GlowFeature.pulse, _GlowFeature.rim],
      ),
      isNot(same(a)),
    );
  });
}
