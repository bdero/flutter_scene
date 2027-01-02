// The adaptive controller and the settings an app reads it through.

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/render_quality.dart';

const int window = AdaptiveQualityController.windowFrames;
const double budget = 1 / 60;
const double near = 1.2 * budget;

/// How many frames of [seconds] each fill a window.
int framesPerWindow(double seconds) =>
    (AdaptiveQualityController.windowSeconds / seconds - 1e-6).ceil().clamp(
      AdaptiveQualityController.minWindowFrames,
      window,
    );

void main() {
  AdaptiveQualityController controller({
    RenderQualityTier? tier = RenderQualityTier.high,
    RenderQualityTier? platformTier,
    double min = 0.5,
    double? cap,
    bool grace = false,
  }) {
    final c = AdaptiveQualityController(
      RenderQualitySettings(tier: tier, adaptive: true, minRenderScale: min)
        ..frameRateCap = cap,
      platformTier: platformTier,
    )..reset();
    if (!grace) c.debugEndGrace();
    return c;
  }

  void feed(AdaptiveQualityController c, double seconds, [int windows = 1]) {
    for (var i = 0; i < framesPerWindow(seconds) * windows; i++) {
      c.update(seconds);
    }
  }

  test('pick returns the value for its tier', () {
    String pick(RenderQualityTier tier) =>
        tier.pick(low: 'a', medium: 'b', high: 'c');
    expect(RenderQualityTier.values.map(pick), ['a', 'b', 'c']);
  });

  test('scale to its tier step, tier, scale to the minimum, tier', () {
    final c = controller();
    final steps = <String>[];
    for (var w = 0; w < 20; w++) {
      final scale = c.scale;
      final tier = c.tier;
      feed(c, near);
      if (c.scale != scale) steps.add('scale');
      if (c.tier != tier) {
        steps.add('${c.tier.name} at ${c.scale}');
        expect(c.scale, scale, reason: 'one change per window');
      }
    }
    expect(steps, [
      ...List.filled(4, 'scale'),
      'medium at 0.75',
      ...List.filled(5, 'scale'),
      'low at 0.5',
    ]);
  });

  test('a small overrun takes the step that would absorb it', () {
    final c = controller();
    feed(c, near);
    expect(c.scale, closeTo(math.sqrt(1 / 1.2), 1e-9));
    expect(c.tier, RenderQualityTier.high);
    expect(c.lastDecision.reason, RenderQualityDecisionReason.overrun);
    expect(c.lastDecision.meanFrameSeconds, closeTo(near, 1e-9));
    expect(c.lastDecision.targetFrameSeconds, closeTo(budget, 1e-9));
  });

  test('a second far window in a row steps the scale and the tier', () {
    final c = controller();
    feed(c, 2 * budget);
    expect(c.scale, 0.75, reason: 'held at the tier step');
    expect(c.tier, RenderQualityTier.high);
    expect(c.lastDecision.reason, RenderQualityDecisionReason.overrun);
    feed(c, 2 * budget);
    expect(c.scale, closeTo(0.75 * math.sqrt(0.5), 1e-9));
    expect(c.tier, RenderQualityTier.medium);
    expect(c.lastDecision.reason, RenderQualityDecisionReason.demotedTier);
    feed(c, 2 * budget);
    expect(c.scale, closeTo(0.5, 1e-9));
    expect(c.tier, RenderQualityTier.low);

    final extreme = controller(min: 0.1);
    feed(extreme, 10 * budget, 2);
    expect(extreme.scale, closeTo(0.75 * 0.6, 1e-9), reason: 'largest step');
  });

  test('far windows with an on-target window between keep the tier', () {
    final c = controller();
    for (var i = 0; i < 3; i++) {
      feed(c, 2 * budget);
      // Inside the cooldown, so nothing else moves.
      feed(c, budget);
      expect(c.scale, 0.75);
      expect(c.tier, RenderQualityTier.high);
      c.reset();
      c.debugEndGrace();
    }
    feed(c, 2 * budget);
    feed(c, budget);
    feed(c, 2 * budget);
    // At the tier step already, so this is the ordinary tier step, and the
    // scale is left alone.
    expect(c.scale, 0.75);
    expect(c.tier, RenderQualityTier.medium);
  });

  test('far windows either side of a discarded one are not in a row', () {
    final c = controller();
    feed(c, 2 * budget);
    c.restartMeasurement();
    c.debugEndGrace();
    feed(c, 2 * budget);
    expect(c.scale, 0.75, reason: 'the tier stepped without the scale');
  });

  test('far windows count while global illumination steps', () {
    final c = controller();
    for (var i = 0; i < window * 3; i++) {
      c.update(2 * budget, globalIlluminationSteps: 2);
    }
    expect(c.globalIlluminationSteps, 2);
    expect(c.tier, RenderQualityTier.medium);
    expect(c.scale, closeTo(math.sqrt(0.5), 1e-9));
  });

  test('a null tier is promoted past its start, a set one is not', () {
    final auto = controller(tier: null, platformTier: RenderQualityTier.medium);
    expect(auto.tier, RenderQualityTier.medium);
    feed(auto, budget, AdaptiveQualityController.tierRecoveryWindows - 1);
    expect(auto.tier, RenderQualityTier.medium);
    feed(auto, budget);
    expect(auto.tier, RenderQualityTier.high);
    expect(auto.lastDecision.reason, RenderQualityDecisionReason.promoted);
    feed(auto, budget, 50);
    expect(auto.tier, RenderQualityTier.high);

    final set = controller(tier: RenderQualityTier.medium);
    feed(set, budget, 50);
    expect(set.tier, RenderQualityTier.medium);
    expect(set.lastDecision.reason, RenderQualityDecisionReason.none);
  });

  test('a promotion that overruns is undone and tried ever less often', () {
    // Fits at medium and never at high, on a display that rounds a miss up
    // to the next refresh.
    final c = controller(tier: null, platformTier: RenderQualityTier.medium);
    final changes = <int>[];
    const windows = 1000;
    for (var w = 0; w < windows; w++) {
      final tier = c.tier;
      feed(c, tier == RenderQualityTier.high ? 2 * budget : budget);
      if (c.tier != tier) changes.add(w);
      expect(c.scale, 1.0);
      expect(c.tier, isNot(RenderQualityTier.low));
    }
    // Two changes per attempt, one attempt per longest backoff once settled.
    expect(changes.length, lessThanOrEqualTo(36));
    final settled = changes.where((w) => w > windows - 200).length;
    expect(settled, lessThanOrEqualTo(6));
  });

  // The second is a small miss on a display that doubles the period for it.
  for (final overrun in [1.3, 2.0]) {
    test('a load between two scales settles at ${overrun}x', () {
      final c = controller();
      var changes = 0;
      for (var w = 0; w < 1000; w++) {
        final scale = c.scale;
        feed(c, scale > 0.8 ? overrun * budget : budget);
        if (c.scale != scale) changes++;
        expect(c.tier, RenderQualityTier.high);
      }
      expect(changes, lessThanOrEqualTo(40));
    });
  }

  test('a frame rate cap is not an overrun', () {
    final capped = controller(cap: 30);
    feed(capped, 1 / 30, 40);
    expect(capped.scale, 1.0);
    expect(capped.tier, RenderQualityTier.high);
    expect(capped.lastDecision.reason, RenderQualityDecisionReason.none);
    feed(capped, 1.2 / 30);
    expect(capped.scale, lessThan(1.0), reason: 'the cap is the budget');
    expect(capped.lastDecision.targetFrameSeconds, closeTo(1 / 30, 1e-9));

    final fast = controller(cap: 120);
    expect(fast.settings.targetFrameSeconds, closeTo(budget, 1e-9));
  });

  test('one long frame in a window is not an overrun', () {
    final c = controller();
    for (var w = 0; w < 10; w++) {
      for (var i = 0; i < window; i++) {
        c.update(i == 7 ? 0.4 : budget);
      }
    }
    expect(c.scale, 1.0);
    expect(c.lastDecision.reason, RenderQualityDecisionReason.none);
  });

  test('a discarded window starts over', () {
    final c = controller();
    for (var i = 0; i < window - 1; i++) {
      c.update(near);
    }
    c.restartMeasurement();
    c.debugEndGrace();
    for (var i = 0; i < window - 1; i++) {
      c.update(near);
    }
    expect(c.scale, 1.0);
    c.update(near);
    expect(c.scale, lessThan(1.0));
  });

  group('a very slow device', () {
    // Simulated seconds of steady [seconds] frames, from launch, until [c]
    // has nothing left to lower.
    double timeToFloor(AdaptiveQualityController c, double seconds) {
      var elapsed = 0.0;
      while (c.tier != RenderQualityTier.low || c.scale > 0.5) {
        c.update(seconds);
        elapsed += seconds;
        if (elapsed > 60) fail('still at ${c.tier} and ${c.scale}');
      }
      return elapsed;
    }

    for (final (milliseconds, limit) in [(250, 6), (700, 10)]) {
      test('reaches the floor in time at $milliseconds ms a frame', () {
        final c = controller(tier: null, platformTier: RenderQualityTier.high);
        c.restartMeasurement();
        expect(timeToFloor(c, milliseconds / 1000), lessThanOrEqualTo(limit));
      });
    }

    test('is still governed when its frames straddle the pause length', () {
      final c = controller(grace: true);
      for (var i = 0; i < 24; i++) {
        c.update(i.isEven ? 0.45 : 0.55);
      }
      expect(c.tier, RenderQualityTier.low);
    });
  });

  test('a long gap in an on-target run changes nothing', () {
    for (final gaps in [1, 2]) {
      final c = controller();
      for (var i = 0; i < window * 40; i++) {
        // In the middle of a window.
        final gap = i % (window * 5) - window ~/ 2;
        c.update(gap >= 0 && gap < gaps ? 2.0 : budget);
      }
      expect(c.lastDecision.reason, RenderQualityDecisionReason.none);
      expect(c.scale, 1.0);
      expect(c.tier, RenderQualityTier.high);
    }
  });

  test('a gap on a slow device still discards the window', () {
    final c = controller();
    c
      ..update(0.25)
      ..update(0.25)
      ..update(0.25)
      ..update(4.0)
      ..update(0.25)
      ..update(0.25)
      ..update(0.25);
    expect(c.scale, 1.0);
    c.update(0.25);
    expect(c.scale, lessThan(1.0));
  });

  group('settling in', () {
    // Windows of the slow frames below, each a second long.
    final grace = AdaptiveQualityController.graceSeconds.round();

    test('a slow start changes nothing, the same burst later does', () {
      final c = controller(tier: null, platformTier: RenderQualityTier.high);
      final started = controller(
        tier: null,
        platformTier: RenderQualityTier.high,
        grace: true,
      );
      for (final (each, held) in [(started, true), (c, false)]) {
        feed(each, 3 * budget, grace);
        expect(each.tier == RenderQualityTier.high, held);
        expect(each.scale == 1.0, held);
      }
      feed(started, budget, 20);
      expect(started.lastDecision.reason, RenderQualityDecisionReason.none);

      feed(started, 3 * budget, grace);
      expect(started.scale, lessThan(1.0));
      expect(started.tier, isNot(RenderQualityTier.high));
    });

    test('a device that stays slow still steps down after it', () {
      final c = controller(grace: true);
      feed(c, 3 * budget, grace);
      expect(c.lastDecision.reason, RenderQualityDecisionReason.none);
      feed(c, 3 * budget);
      expect(c.scale, 0.75);
      feed(c, 3 * budget);
      expect(c.tier, RenderQualityTier.medium);
    });

    test('starting over begins it again, with recovery still allowed', () {
      final c = controller();
      feed(c, near);
      final lowered = c.scale;
      expect(lowered, lessThan(1.0));
      c.restartMeasurement();
      feed(c, 3 * budget, grace);
      expect(c.scale, lowered);

      // Use up the cooldown, so the next good window steps up.
      feed(c, budget, AdaptiveQualityController.cooldownWindows);
      expect(c.scale, lowered);
      c.restartMeasurement();
      feed(c, budget);
      expect(c.scale, 1.0);
    });

    test('a window that built a pipeline does not step down', () {
      final c = controller();
      for (var w = 0; w < 5; w++) {
        for (var i = 0; i < framesPerWindow(3 * budget); i++) {
          c.update(3 * budget, builtPipelines: i == 3);
        }
      }
      expect(c.lastDecision.reason, RenderQualityDecisionReason.none);
      feed(c, 3 * budget);
      expect(c.scale, 0.75);
    });

    test('a promotion is judged on a window that built nothing', () {
      final c = controller(tier: null, platformTier: RenderQualityTier.medium);
      feed(c, budget, AdaptiveQualityController.tierRecoveryWindows);
      expect(c.tier, RenderQualityTier.high);
      // The new tier's own pipelines, for longer than a step up is on trial.
      for (var i = 0; i < window * 4; i++) {
        c.update(2 * budget, builtPipelines: true);
      }
      expect(c.tier, RenderQualityTier.high);
      feed(c, 2 * budget);
      expect(c.tier, RenderQualityTier.medium, reason: 'undone at once');
      expect(c.scale, 1.0);
    });
  });

  group('RenderQualitySettings', () {
    void frames(RenderQualitySettings settings, double seconds, int windows) {
      settings.debugEndGrace();
      for (var i = 0; i < window * windows; i++) {
        settings.frameRendered(seconds);
      }
    }

    test(
      'changes fires once per tier or scale change, after the frame',
      () async {
        final settings = RenderQualitySettings(
          tier: RenderQualityTier.high,
          adaptive: true,
        );
        final seen = <(RenderQualityTier, double)>[];
        settings.changes.addListener(
          () => seen.add((settings.effectiveTier, settings.renderScale)),
        );
        frames(settings, budget, 3);
        await null;
        expect(seen, isEmpty);

        frames(settings, near, 1);
        expect(seen, isEmpty, reason: 'the frame is still rendering');
        await null;
        expect(seen, [(RenderQualityTier.high, settings.renderScale)]);
        expect(settings.renderScale, lessThan(1.0));

        // Settings that are not in effect, and global illumination steps, are
        // not changes.
        settings.targetFrameRate = 30;
        settings.maxPixelRatio = 2;
        for (var i = 0; i < framesPerWindow(near * 4); i++) {
          settings.frameRendered(near * 4, globalIlluminationSteps: 3);
        }
        await null;
        expect(settings.globalIlluminationSteps, 1);
        expect(seen, hasLength(1));
      },
    );

    test('changes follows the tier and adaptive setters at once', () {
      final settings = RenderQualitySettings(tier: RenderQualityTier.high);
      final seen = <RenderQualityTier>[];
      settings.changes.addListener(() => seen.add(settings.effectiveTier));
      settings.tier = RenderQualityTier.low;
      settings.tier = RenderQualityTier.low;
      expect(seen, [RenderQualityTier.low]);
      settings.adaptive = true;
      expect(seen, hasLength(1), reason: 'nothing in effect changed');
      settings.tier = null;
      expect(seen.last, RenderQualitySettings.platformDefaultTier);
    });

    test('turning adaptive off restores the tier and scale', () async {
      final settings = RenderQualitySettings(
        tier: RenderQualityTier.high,
        adaptive: true,
      );
      frames(settings, 2 * budget, 3);
      expect(settings.effectiveTier, RenderQualityTier.low);
      expect(settings.renderScale, closeTo(0.5, 1e-9));
      settings.adaptive = false;
      expect(settings.effectiveTier, RenderQualityTier.high);
      expect(settings.renderScale, 1.0);
      expect(settings.lastDecision.reason, RenderQualityDecisionReason.none);
    });

    test('setting a tier restarts from it', () {
      final settings = RenderQualitySettings(
        tier: RenderQualityTier.high,
        adaptive: true,
      );
      frames(settings, 2 * budget, 2);
      settings.tier = RenderQualityTier.medium;
      expect(settings.effectiveTier, RenderQualityTier.medium);
    });

    test('maxPixelRatio caps and rejects nonsense', () {
      final settings = RenderQualitySettings();
      expect(settings.capPixelRatio(3), 3);
      settings.maxPixelRatio = 1.5;
      expect(settings.capPixelRatio(3), 1.5);
      expect(settings.capPixelRatio(1), 1);
      for (final bad in [0.0, -1.0, double.nan, double.infinity]) {
        expect(() => settings.maxPixelRatio = bad, throwsArgumentError);
      }
      expect(
        () => RenderQualitySettings(maxPixelRatio: 0),
        throwsArgumentError,
      );
      settings.maxPixelRatio = null;
      expect(settings.capPixelRatio(3), 3);
    });

    test('a decision writes JSON', () {
      final settings = RenderQualitySettings(
        tier: RenderQualityTier.high,
        adaptive: true,
      );
      frames(settings, 2 * budget, 2);
      final json = settings.lastDecision.toJson();
      expect(json['reason'], 'demotedTier');
      expect(json['meanFrameSeconds'], closeTo(2 * budget, 1e-9));
      expect(json['targetFrameSeconds'], closeTo(budget, 1e-9));
    });
  });
}
