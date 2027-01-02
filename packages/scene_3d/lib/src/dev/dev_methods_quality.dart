import 'package:scene_3d/src/render/render_quality.dart';
import 'package:scene_3d/src/scene.dart';

import 'dev_command.dart';
import 'dev_error.dart';
import 'dev_json.dart';
import 'dev_methods_scene.dart' show sceneArgument;
import 'dev_service.dart';

/// The longest synthetic load a frame takes, in milliseconds.
const double _maxLoadMs = 1000;

/// The method that reads and steers how a scene scales its quality.
List<SceneDevMethod> qualityMethods(SceneDevService service) => [
  SceneDevMethod(
    'quality',
    summary:
        'Reads or sets how the scene scales its quality, its tier, adaptive '
        'scaling, pixel ratio cap and frame rate target. "load" slows the '
        'app down on purpose, to watch adaptive scaling react.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'tier',
        SceneDevArgumentType.string,
        summary:
            'low, medium or high, or auto for the platform default. With '
            'adaptive on, a named tier is the ceiling.',
      ),
      SceneDevArgument(
        'adaptive',
        SceneDevArgumentType.boolean,
        summary: 'Whether the scene steps its own quality from frame times.',
      ),
      SceneDevArgument(
        'maxPixelRatio',
        SceneDevArgumentType.number,
        summary: 'Cap on the display pixel ratio. 0 or null removes it.',
      ),
      SceneDevArgument(
        'targetFrameRate',
        SceneDevArgumentType.number,
        summary: 'Frames per second adaptive scaling holds to, above 0.',
      ),
      SceneDevArgument(
        'load',
        SceneDevArgumentType.number,
        summary:
            'Test hook. Milliseconds of synthetic CPU work added to every '
            'frame, up to 1000. 0 removes it.',
      ),
    ],
    handler: (args) async => _quality(service.sceneOf(args), args),
  ),
];

Never _invalid(String message) =>
    throw SceneDevException(SceneDevException.invalidArgument, message);

Map<String, Object?> _quality(Scene scene, SceneDevArgs args) {
  final quality = scene.renderQuality;
  // Everything is checked before anything changes.
  final tierName = args.string('tier');
  final tier = RenderQualityTier.values.asNameMap()[tierName];
  if (tierName != null && tierName != 'auto' && tier == null) {
    _invalid('quality: "tier" must be low, medium, high or auto.');
  }
  final adaptive = args.boolean('adaptive');
  final cap = args.number('maxPixelRatio');
  if (cap != null && (!(cap >= 0) || !cap.isFinite)) {
    _invalid('quality: "maxPixelRatio" must be 0 or more.');
  }
  final target = args.number('targetFrameRate');
  if (target != null && (!(target > 0) || !target.isFinite)) {
    _invalid('quality: "targetFrameRate" must be above 0.');
  }
  final load = args.number('load');
  if (load != null && !(load >= 0 && load <= _maxLoadMs)) {
    _invalid('quality: "load" must be from 0 to ${_maxLoadMs.toInt()}.');
  }

  if (tierName != null) quality.tier = tier;
  if (adaptive != null) quality.adaptive = adaptive;
  if (args.values.containsKey('maxPixelRatio')) {
    quality.maxPixelRatio = cap == 0 ? null : cap;
  }
  if (target != null) quality.targetFrameRate = target;
  if (load != null) {
    scene.devFrameLoad = Duration(microseconds: (load * 1000).round());
  }
  if (args.values.keys.any((key) => key != 'scene')) {
    // Whatever changed, the rate so far was measured without it.
    scene.renderStats.restartRate();
    scene.renderScene.notifySceneMutated();
  }

  return {
    'tier': quality.tier?.name ?? 'auto',
    'effectiveTier': quality.effectiveTier.name,
    'adaptive': quality.adaptive,
    'renderScale': quality.renderScale,
    'renderSize': _renderSize(scene),
    'maxPixelRatio': quality.maxPixelRatio,
    'targetFrameRate': quality.targetFrameRate,
    'frameRateCap': quality.frameRateCap,
    'framesPerSecond': scene.renderStats.framesPerSecond,
    'lastDecision': quality.lastDecision.toJson(),
    'pacedFrameCount': scene.pacedFrameCount,
    'load': scene.devFrameLoad.inMicroseconds / 1000,
  };
}

// The pixels the first view last rendered at. A frame that held its image has
// no views.
List<int>? _renderSize(Scene scene) {
  final stats = scene.renderStats;
  for (final frame in stats.history.reversed.followedBy([?stats.latest])) {
    for (final view in frame.views) {
      if (!view.offscreen && frame.drewScene) return [view.width, view.height];
    }
  }
  return null;
}
