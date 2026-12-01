// The effects of the audio contract are backend-neutral: flutter_scene does
// not depend on flutter_soloud, so their parameters carry their own default
// values and ranges. This test keeps those equal to the ones of the
// flutter_soloud filters that play them, so an effect added with its
// defaults sounds as the SoLoud filter does out of the box. Where the
// contract's range is wider (a cutoff above 8000 Hz) or its unit differs
// (equalizer gains in dB), the binding converts and clamps.

import 'package:flutter_scene/audio.dart';
import 'package:flutter_soloud/flutter_soloud.dart' as sl;
import 'package:flutter_test/flutter_test.dart';

/// The default value and the range flutter_soloud gives a parameter.
typedef _Native = ({double def, double min, double max});

void _expectAligned(AudioEffectParameter parameter, _Native native) {
  final reason = 'parameter "${parameter.name}"';
  expect(parameter.value, native.def, reason: '$reason: default');
  expect(parameter.min, native.min, reason: '$reason: minimum');
  expect(parameter.max, native.max, reason: '$reason: maximum');
}

void main() {
  test('low-pass and high-pass match the biquad filter', () {
    _Native of(sl.BiquadResonantEnum p) => (def: p.def, min: p.min, max: p.max);
    for (final effect in [LowPassEffect(), HighPassEffect()]) {
      final [wet, cutoff, resonance] = effect.parameters;
      _expectAligned(wet, of(sl.BiquadResonantEnum.wet));
      final frequency = sl.BiquadResonantEnum.frequency;
      expect(cutoff.value, frequency.def);
      expect(cutoff.min, frequency.min);
      // The binding clamps the rest of the contract's range.
      expect(cutoff.max, greaterThan(frequency.max));
      _expectAligned(resonance, of(sl.BiquadResonantEnum.resonance));
    }
  });

  test('reverb matches the freeverb filter', () {
    _Native of(sl.FreeverbEnum p) => (def: p.def, min: p.min, max: p.max);
    final effect = ReverbEffect();
    _expectAligned(effect.wet, of(sl.FreeverbEnum.wet));
    _expectAligned(effect.roomSize, of(sl.FreeverbEnum.roomSize));
    _expectAligned(effect.damping, of(sl.FreeverbEnum.damp));
  });

  test('echo matches the echo filter', () {
    _Native of(sl.EchoEnum p) => (def: p.def, min: p.min, max: p.max);
    final effect = EchoEffect();
    _expectAligned(effect.wet, of(sl.EchoEnum.wet));
    _expectAligned(effect.delay, of(sl.EchoEnum.delay));
    _expectAligned(effect.decay, of(sl.EchoEnum.decay));
  });

  test('limiter matches the limiter filter', () {
    _Native of(sl.LimiterEnum p) => (def: p.def, min: p.min, max: p.max);
    final effect = LimiterEffect();
    _expectAligned(effect.wet, of(sl.LimiterEnum.wet));
    _expectAligned(effect.threshold, of(sl.LimiterEnum.threshold));
    _expectAligned(effect.ceiling, of(sl.LimiterEnum.outputCeiling));
  });

  test('compressor matches the compressor filter', () {
    _Native of(sl.CompressorEnum p) => (def: p.def, min: p.min, max: p.max);
    final effect = CompressorEffect();
    _expectAligned(effect.wet, of(sl.CompressorEnum.wet));
    _expectAligned(effect.threshold, of(sl.CompressorEnum.threshold));
    _expectAligned(effect.ratio, of(sl.CompressorEnum.ratio));
    _expectAligned(effect.makeupGain, of(sl.CompressorEnum.makeupGain));
  });

  test('equalizer matches the first three bands of the parametric EQ', () {
    _Native of(int index) => (
      def: sl.ParametricEqParam.getDefault(index),
      min: sl.ParametricEqParam.getMin(index),
      max: sl.ParametricEqParam.getMax(index),
    );
    final effect = EqEffect();
    _expectAligned(effect.wet, of(sl.ParametricEqParam.wet));
    // The contract's gains are in dB, SoLoud's linear: 0 dB is a gain of 1.
    for (final (i, band) in [effect.low, effect.mid, effect.high].indexed) {
      expect(band.value, 0);
      expect(of(sl.ParametricEqParam.bandGain(i)).def, 1);
    }
    // The equalizer starts with three bands, one per gain.
    expect(sl.ParametricEqParam.getDefault(sl.ParametricEqParam.numBands), 3);
  });
}
