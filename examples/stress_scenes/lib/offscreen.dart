/// Identical offscreen workload for the macOS Flutter GPU and Dart Metal hosts.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:scene3d/scene.dart';
import 'package:scene_core/gpu_backend.dart' as gpu;

import 'orrery.dart';
import 'instanced_city.dart';
import 'stress_scenes.dart';
import 'tiled_terrain.dart';

const benchmarkWarmup = 30, benchmarkSamples = 180, _depth = 3;
const benchmarkWidth = 960, benchmarkHeight = 540;

enum CityCulling { cpu, gpu }

typedef BenchSubmission = ({
  FrameCompletion frame,
  Duration? Function()? gpuTime,
  Map<String, int> Function()? metrics,
});

BenchSubmission _submit(FrameCompletion Function() encode) =>
    (frame: encode(), gpuTime: null, metrics: null);

Map<String, int> _stats(List<int> values) {
  values.sort();
  int percentile(double p) => values[((values.length - 1) * p).round()];
  return {
    'p50': percentile(.50),
    'p95': percentile(.95),
    'p99': percentile(.99),
  };
}

/// [submit] can capture backend timestamps during encoding and read them after
/// completion. End-to-end timing uses the same Dart clock on both hosts.
Future<void> runOffscreenBenchmark(
  String backend, {
  List<CityCulling> city = const [],
  CityVisibility? visibility,
  bool terrain = false,
  bool merged = false,
  DrawTiles? drawTiles,
  BenchSubmission Function(BenchSubmission Function())? frameScope,
  Future<void> Function(String, gpu.Texture)? capture,
  BenchSubmission Function(FrameCompletion Function()) submit = _submit,
}) async {
  await Scene.preload(compute: city.contains(CityCulling.gpu));
  final resources = BenchResources();
  final targets = List.generate(
    _depth,
    (_) => ExternalRenderTarget.allocate(
      width: benchmarkWidth,
      height: benchmarkHeight,
    ),
  );
  try {
    final workloads = terrain
        ? ['terrain_16k']
        : city.isEmpty
        ? ['orrery', ...comparisonScenarios, 'lights_256_10k']
        : [for (final mode in city) 'city_${mode.name}'];
    for (final name in workloads) {
      final Scene scene;
      final Camera camera;
      final void Function(int) animate;
      InstancedCity? towers;
      TiledTerrain? tiles;
      if (terrain) {
        tiles = TiledTerrain(drawTiles: drawTiles, merged: merged);
        scene = tiles.scene;
        camera = tiles.camera;
        animate = tiles.animate;
      } else if (city.isNotEmpty) {
        final model = InstancedCity(
          gpuCulling: name == 'city_gpu',
          visibility: visibility,
        );
        towers = model;
        scene = model.scene;
        camera = model.camera;
        // Sweep every draw-distance step during the measured frames.
        animate = (i) =>
            model.animate((i - benchmarkWarmup) * 16 / benchmarkSamples);
      } else if (name == 'orrery') {
        final model = Orrery();
        scene = model.scene;
        camera = model.camera;
        animate = (i) => model.animate(i / 60);
      } else {
        final scenario = name == 'lights_256_10k'
            ? LitField(resources)
            : scenarioNamed(name, resources);
        scenario.build();
        scene = Scene()..add(scenario.mount);
        camera = scenario.camera;
        animate = scenario.perFrame;
      }
      final pending = Queue<Future<void>>();
      final cpu = <int>[],
          latency = <int>[],
          submitToDone = <int>[],
          gpuTime = <int>[];
      final metrics = <String, List<int>>{};
      void record(String name, int value) =>
          (metrics[name] ??= <int>[]).add(value);

      var draws = 0, vertices = 0, indirectDraws = 0;
      // Direct draws expose their instance counts without a GPU readback.
      final directInstances = <int>[];
      final clock = Stopwatch()..start();

      Future<void> batch(int start, int count) async {
        for (var i = start; i < start + count; i++) {
          final waitStart = clock.elapsedMicroseconds;
          if (pending.length == _depth) await pending.removeFirst();
          final target = targets[i % _depth];
          final begin = clock.elapsedMicroseconds;
          var animated = 0, updated = 0;
          BenchSubmission render() {
            animate(i);
            animated = clock.elapsedMicroseconds;
            scene.update(1 / 60);
            updated = clock.elapsedMicroseconds;
            return submit(
              () => scene.renderViewsToTargets([
                RenderViewGroup([
                  RenderView(camera: camera, externalTarget: target),
                ]),
              ]),
            );
          }

          final submission = frameScope == null ? render() : frameScope(render);
          final encoded = clock.elapsedMicroseconds;
          record('waitUs', begin - waitStart);
          record('animateUs', animated - begin);
          record('updateUs', updated - animated);
          record('renderUs', encoded - updated);
          final stats = scene.renderStats.latest!;
          record('traversalUs', stats.counters.traversalMicros);
          var passes = 0;
          for (final view in stats.views) {
            for (final pass in view.passes) {
              passes += pass.cpuMicros;
            }
          }
          record('passesUs', passes);
          if (submission.frame.skipped) {
            throw StateError('$name skipped frame $i');
          }
          towers?.checkDraw();
          final counters = stats.counters;
          if (counters.draws == 0) throw StateError('$name drew nothing');
          draws += counters.draws;
          indirectDraws += counters.indirectDraws;
          if (towers != null && !towers.gpuCulling) {
            directInstances.add(counters.instances);
          }
          vertices += counters.vertices;
          cpu.add(encoded - begin);
          pending.add(
            submission.frame.whenGpuDone.then((_) {
              final done = clock.elapsedMicroseconds;
              latency.add(done - begin);
              submitToDone.add(done - encoded);
              final duration = submission.gpuTime?.call();
              if (duration != null) gpuTime.add(duration.inMicroseconds);
              submission.metrics?.call().forEach(record);
            }),
          );
        }
        await Future.wait(pending);
        pending.clear();
      }

      try {
        await batch(0, 1);
        if (terrain || name == 'orrery') {
          stdout.writeln('OFFSCREEN_READY');
          await stdout.flush();
        }
        await batch(1, benchmarkWarmup - 1);
        cpu.clear();
        latency.clear();
        submitToDone.clear();
        gpuTime.clear();
        metrics.clear();
        draws = vertices = indirectDraws = 0;
        directInstances.clear();
        clock.reset();
        await batch(benchmarkWarmup, benchmarkSamples);
        clock.stop();
        if (gpuTime.isNotEmpty && gpuTime.length != benchmarkSamples) {
          throw StateError('Incomplete GPU timings for $name');
        }
        if (metrics.values.any((values) => values.length != benchmarkSamples)) {
          throw StateError('Incomplete frame metrics for $name');
        }
        if (capture != null) {
          await capture(
            name,
            targets[(benchmarkWarmup + benchmarkSamples - 1) % _depth].color,
          );
        }
        final report = {
          'metrics': metrics.map((k, v) => MapEntry(k, _stats(v))),
          'backend': backend,
          'scenario': name,
          if (visibility != null) 'visibility': visibility.name,
          'width': benchmarkWidth,
          'height': benchmarkHeight,
          'depth': _depth,
          'warmup': benchmarkWarmup,
          'samples': benchmarkSamples,
          'draws': draws,
          if (indirectDraws == 0) 'vertices': vertices,
          if (towers != null) 'indirectDraws': indirectDraws,
          if (directInstances.isNotEmpty) 'directInstances': directInstances,
          if (towers != null) 'lots': towers.count,
          'wallUs': clock.elapsedMicroseconds,
          'cpuUs': _stats(cpu),
          'latencyUs': _stats(latency),
          'submitToDoneUs': _stats(submitToDone),
          if (gpuTime.isNotEmpty) 'gpuUs': _stats(gpuTime),
          'peakRss': ProcessInfo.maxRss,
        };
        stdout.writeln('OFFSCREEN_JSON ${jsonEncode(report)}');
        await stdout.flush();
      } finally {
        await Future.wait(pending);
        scene.dispose();
        tiles?.dispose();
      }
    }
  } finally {
    for (final target in targets) {
      gpu.gpuHost.releaseTexture(target.color);
    }
  }
}
