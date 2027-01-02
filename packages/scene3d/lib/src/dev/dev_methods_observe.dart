import 'package:scene3d/src/animation.dart' show AnimationSource, PoseModifier;
import 'package:scene3d/src/memory_report.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/render/debug_view.dart';
import 'package:scene3d/src/scene.dart';

import 'dev_command.dart';
import 'dev_error.dart';
import 'dev_json.dart';
import 'dev_methods_scene.dart' show sceneArgument;
import 'dev_service.dart';

/// The audit kinds, cheapest first.
const List<String> auditKinds = [
  'coplanar_overlaps',
  'inverted_meshes',
  'depth_conflicts',
];

/// The methods that report what the renderer is doing.
List<SceneDevMethod> observeMethods(SceneDevService service) => [
  SceneDevMethod(
    'stats',
    summary:
        'The last rendered frame, per view and per pass, and the frame rate, '
        'frame period and CPU frame time over the retained history.',
    arguments: const [sceneArgument],
    handler: (args) async => _stats(service.sceneOf(args)),
  ),
  SceneDevMethod(
    'animation',
    summary:
        'What plays. Every animation source with its clips and weights, and '
        'for a graph its parameters, its tree, the state each machine is in, '
        'what brought it there, and which conditions hold for each way out.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'node',
        SceneDevArgumentType.string,
        summary: 'Only the sources on this node and below it.',
      ),
    ],
    handler: (args) async => _animation(service, args),
  ),
  SceneDevMethod(
    'memory',
    summary: 'What the engine keeps resident on the GPU, by category.',
    handler: (args) async => _memory(),
  ),
  SceneDevMethod(
    'audit',
    summary:
        'Checks the scene for surfaces that flicker against each other and '
        'for meshes wound inside out.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'kinds',
        SceneDevArgumentType.json,
        summary:
            'A list of coplanar_overlaps, inverted_meshes and '
            'depth_conflicts. Defaults to the first two. depth_conflicts '
            'renders, so it runs only when asked for.',
      ),
      SceneDevArgument(
        'view',
        SceneDevArgumentType.integer,
        summary: 'The view whose camera the checks look through.',
      ),
    ],
    handler: (args) => _audit(service, args),
  ),
  SceneDevMethod(
    'debug_view',
    summary:
        'Reads or sets the surface debug view, which shows one material '
        'channel in place of the lit result. Lists the views there are.',
    arguments: const [
      sceneArgument,
      SceneDevArgument(
        'id',
        SceneDevArgumentType.string,
        summary: 'The view to show. "none" restores the lit result.',
      ),
    ],
    handler: (args) async => _debugView(service.sceneOf(args), args),
  ),
];

Map<String, Object?> _stats(Scene scene) {
  final stats = scene.renderStats;
  final history = stats.history;
  var total = 0;
  var worst = 0;
  for (final frame in history) {
    total += frame.cpuMicros;
    if (frame.cpuMicros > worst) worst = frame.cpuMicros;
  }
  final periods = stats.framePeriods()..sort();
  return {
    'frameCount': stats.frameCount,
    'pacedFrameCount': scene.pacedFrameCount,
    'framesPerSecond': stats.framesPerSecond,
    'latest': stats.latest?.toJson(),
    'history': {
      'frames': history.length,
      'meanCpuMicros': history.isEmpty ? null : total / history.length,
      'worstCpuMicros': history.isEmpty ? null : worst,
      'medianPeriodMicros': _percentile(periods, 0.5),
      'p95PeriodMicros': _percentile(periods, 0.95),
    },
  };
}

Map<String, Object?> _animation(SceneDevService service, SceneDevArgs args) {
  final only = args.has('node') ? service.nodeOf(args) : null;
  final scene = only?.scene ?? service.sceneOf(args);
  final resolver = scene.renderScene.animationResolver;
  return {
    'sources': [
      for (final source in resolver?.sources ?? const <AnimationSource>[])
        if (only == null || _isUnder(source.animationNode, only.node))
          {
            'node': service.nodeRef(scene, source.animationNode),
            if (source.animationLayer != 0) 'layer': source.animationLayer,
            if (source.animationWeight != 1) 'weight': source.animationWeight,
            ...source.describeAnimation(),
          },
    ],
    'modifiers': [
      for (final modifier in resolver?.modifiers ?? const <PoseModifier>[])
        if (only == null || _isUnder(modifier.modifierNode, only.node))
          {
            'node': service.nodeRef(scene, modifier.modifierNode),
            ...modifier.describeModifier(),
          },
    ],
  };
}

bool _isUnder(Node node, Node ancestor) {
  for (Node? at = node; at != null; at = at.parent) {
    if (identical(at, ancestor)) return true;
  }
  return false;
}

// The smallest of [sorted] that [fraction] of them do not exceed.
int? _percentile(List<int> sorted, double fraction) => sorted.isEmpty
    ? null
    : sorted[(sorted.length * fraction).ceil().clamp(1, sorted.length) - 1];

Map<String, Object?> _memory() {
  final report = takeMemoryReport();
  return {
    'totalBytes': report.totalBytes,
    'categories': [
      for (final category in report.categories)
        {
          'name': category.name,
          'bytes': category.bytes,
          'count': category.count,
        },
    ],
  };
}

Future<Map<String, Object?>> _audit(
  SceneDevService service,
  SceneDevArgs args,
) async {
  final scene = service.sceneOf(args);
  final asked = args.raw('kinds');
  final kinds = <String>[];
  if (asked == null) {
    kinds.addAll(auditKinds.take(2));
  } else {
    for (final kind in asked is List ? asked : [asked]) {
      if (kind is! String || !auditKinds.contains(kind)) {
        throw SceneDevException(
          SceneDevException.invalidArgument,
          'audit: no kind "$kind".',
          hint: 'The kinds are ${auditKinds.join(', ')}.',
        );
      }
      kinds.add(kind);
    }
  }
  final views = service.host?.views ?? const [];
  final viewIndex = args.integer('view');
  if (viewIndex != null && (viewIndex < 0 || viewIndex >= views.length)) {
    throw SceneDevException(
      SceneDevException.notFound,
      'No view $viewIndex. There are ${views.length}.',
    );
  }
  final view = viewIndex != null
      ? views[viewIndex]
      : views.where((v) => identical(v.scene, scene)).firstOrNull;
  final camera = view?.camera;

  Map<String, Object?>? ref(Node? node) =>
      node == null ? null : service.nodeRef(scene, node);

  final result = <String, Object?>{};
  if (kinds.contains('coplanar_overlaps')) {
    result['coplanarOverlaps'] = [
      for (final overlap in scene.findCoplanarOverlaps(camera: camera))
        {
          'nodeA': ref(overlap.nodeA),
          'nodeB': ref(overlap.nodeB),
          'instanceA': ?overlap.instanceA,
          'instanceB': ?overlap.instanceB,
          'area': overlap.area,
          'separation': overlap.separation,
          'center': vec3Json(overlap.center),
          'normal': vec3Json(overlap.normal),
          'hint': ?overlap.hint,
        },
    ];
  }
  if (kinds.contains('inverted_meshes')) {
    result['invertedMeshes'] = [
      for (final issue in scene.findInvertedMeshes())
        {
          'node': ref(issue.node),
          'kind': issue.kind.name,
          'triangleCount': issue.triangleCount,
          'opposingTriangleCount': issue.opposingTriangleCount,
          'signedVolume': issue.signedVolume,
          'componentCount': issue.componentCount,
          'summary': issue.toString(),
        },
    ];
  }
  if (kinds.contains('depth_conflicts')) {
    if (!Scene.isReadyToRender) {
      throw const SceneDevException(
        SceneDevException.notReady,
        'depth_conflicts renders, and the engine has not finished loading.',
        hint: 'Call again once scenes reports ready.',
      );
    }
    final width = 960;
    final height = view == null || view.width <= 0
        ? 540
        : (width * view.height / view.width).round().clamp(1, 4096);
    final report = await scene.probeDepthConflicts(
      camera: camera,
      width: width,
      height: height,
    );
    result['depthConflicts'] = {
      'width': report.width,
      'height': report.height,
      'conflictFraction': report.conflictFraction,
      'conflicts': [
        for (final conflict in report.conflicts)
          {
            'nodeA': ref(conflict.nodeA),
            'nodeB': ref(conflict.nodeB),
            'pixelCount': conflict.pixelCount,
            'bounds': [
              conflict.bounds.left,
              conflict.bounds.top,
              conflict.bounds.right,
              conflict.bounds.bottom,
            ],
            'distance': conflict.distance,
          },
      ],
      'untested': [for (final node in report.untested) ref(node)],
    };
  }
  return result;
}

Map<String, Object?> _debugView(Scene scene, SceneDevArgs args) {
  final id = args.string('id');
  if (id != null) {
    if (DebugViewRegistry.byId(id) == null) {
      throw SceneDevException(
        SceneDevException.notFound,
        'No debug view "$id".',
        hint: 'Call debug_view with no id to list them.',
      );
    }
    scene.debugViewId = id;
    scene.renderScene.notifySceneMutated();
  }
  return {
    'active': scene.debugViewId,
    'views': [
      for (final entry in DebugViewRegistry.entries)
        {'id': entry.id, 'label': entry.label, 'group': entry.group.name},
    ],
  };
}
