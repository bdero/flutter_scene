/// The Animation panel: clip selection, the track list, and a dopesheet
/// timeline with scrub preview, transport playback, and key editing.
///
/// The document is always the rest pose. Scrubbing poses the live scene
/// through the controller's transient preview
/// ([EditorController.previewAnimationTime]); leaving the clip restores the
/// rest state ([EditorController.endAnimationPreview]). Every key edit is a
/// command, one undo step per gesture.
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_scene_editor_core/flutter_scene_editor_core.dart'
    show CommandException;
import 'package:scene/scene.dart' hide NodeChange;
import 'package:scene/schema.dart' show ComponentPropertyKind;
import 'package:vector_math/vector_math.dart' as vm;

import '../animation/clip_dialogs.dart';
import '../animation/player_clips.dart';
import '../controller/editor_controller.dart';
import 'curve_editor.dart';

/// Shared animation-editing state: which player and clip are active, the
/// playhead, and whether record is armed. The shell owns one; the panel
/// drives it and the inspector reads it (keyframe dots).
class AnimationEditingState extends ChangeNotifier {
  LocalId? _playerNode;
  LocalId? _clipId;
  double _playhead = 0;
  bool _record = false;

  /// The node carrying the active animationPlayer component.
  LocalId? get playerNode => _playerNode;

  /// The active clip resource.
  LocalId? get clipId => _clipId;

  /// The playhead time in seconds.
  double get playhead => _playhead;

  /// Whether record mode is armed (edits become keys).
  bool get record => _record;

  /// Whether a clip is being edited.
  bool get active => _playerNode != null && _clipId != null;

  /// Activates a clip on a player (or deactivates with nulls).
  void activate(LocalId? playerNode, LocalId? clipId) {
    if (_playerNode == playerNode && _clipId == clipId) return;
    _playerNode = playerNode;
    _clipId = clipId;
    _record = false;
    notifyListeners();
  }

  /// Moves the playhead.
  void seek(double t) {
    if (_playhead == t) return;
    _playhead = t;
    notifyListeners();
  }

  /// Arms or disarms record mode.
  set record(bool value) {
    if (_record == value) return;
    _record = value;
    notifyListeners();
  }
}

/// Exposes the [AnimationEditingState] to descendant widgets (the
/// inspector's keyframe dots and record routing).
class AnimationEditingScope extends InheritedNotifier<AnimationEditingState> {
  /// Creates the scope.
  const AnimationEditingScope({
    super.key,
    required AnimationEditingState super.notifier,
    required super.child,
  });

  /// The nearest editing state, or null outside a scope.
  static AnimationEditingState? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AnimationEditingScope>()
      ?.notifier;
}

/// The authored length of [clip] in seconds (its duration, else the last
/// key or sample across every track).
double clipLength(SceneDocument document, AnimationClipResource clip) {
  if (clip.durationSeconds case final seconds?) return seconds;
  final rate = clip.frameRate;
  var end = 0.0;
  void consider(double t) {
    if (t > end) end = t;
  }

  for (final track in clip.tracks) {
    switch (track.data) {
      case SampledTrackData(:final timeline):
        final bytes = document.payload(timeline)?.bytes;
        if (bytes != null && bytes.lengthInBytes >= 4) {
          final floats = bytes.buffer.asFloat32List(
            bytes.offsetInBytes,
            bytes.lengthInBytes ~/ 4,
          );
          if (floats.isNotEmpty) consider(floats.last);
        }
      case KeyframedTrackData(:final lanes):
        for (final lane in lanes) {
          switch (lane) {
            case ScalarCurveLane(:final keys):
              if (keys.isNotEmpty) consider(rate.secondsAt(keys.last.frame));
            case RotationCurveLane(:final keys):
              if (keys.isNotEmpty) consider(rate.secondsAt(keys.last.frame));
            case DiscreteCurveLane(:final keys):
              if (keys.isNotEmpty) consider(rate.secondsAt(keys.last.frame));
          }
        }
    }
  }
  for (final event in clip.events) {
    consider(rate.secondsAt(event.frame));
  }
  return end;
}

/// The union of key times across a keyframed track's lanes (the dopesheet's
/// aggregated diamonds), in seconds on [rate], sorted ascending.
/// `rate.nearestFrame` turns one back into the frame it came from.
List<double> trackKeyTimes(AnimationTrackSpec track, FrameRate rate) {
  final frames = <int>{};
  if (track.data case KeyframedTrackData(:final lanes)) {
    for (final lane in lanes) {
      switch (lane) {
        case ScalarCurveLane(:final keys):
          frames.addAll(keys.map((k) => k.frame));
        case RotationCurveLane(:final keys):
          frames.addAll(keys.map((k) => k.frame));
        case DiscreteCurveLane(:final keys):
          frames.addAll(keys.map((k) => k.frame));
      }
    }
  }
  return [for (final frame in frames.toList()..sort()) rate.secondsAt(frame)];
}

/// The JSON-shaped live value of [property] on [nodeId] for keying (the
/// shapes `keyAnimationValue` accepts), or null when unavailable.
Object? animationKeyValue(
  EditorController controller,
  LocalId nodeId,
  String property,
) {
  final value = controller.liveAnimatableValue(nodeId, property);
  return switch (value) {
    vm.Vector2 v => {'x': v.x, 'y': v.y},
    vm.Vector3 v => {'x': v.x, 'y': v.y, 'z': v.z},
    vm.Vector4 v => {'x': v.x, 'y': v.y, 'z': v.z, 'w': v.w},
    vm.Quaternion q => {'x': q.x, 'y': q.y, 'z': q.z, 'w': q.w},
    num() || bool() || String() => value,
    _ => null,
  };
}

/// The name path from [playerNode] down to [nodeId] (`''` when they are the
/// same node), or null when [nodeId] is not in the player's subtree.
String? animationPathFromPlayer(
  EditorController controller,
  LocalId playerNode,
  LocalId nodeId,
) {
  if (playerNode == nodeId) return '';
  final doc = controller.displayDocument;
  final parents = <LocalId, LocalId>{};
  for (final node in doc.nodes.values) {
    for (final child in node.children) {
      parents[child] = node.id;
    }
  }
  final segments = <String>[];
  var current = nodeId;
  while (current != playerNode) {
    final node = doc.nodes[current];
    if (node == null) return null;
    segments.add(node.name);
    final parent = parents[current];
    if (parent == null) return null;
    current = parent;
  }
  return segments.reversed.join('/');
}

/// The active clip's track index matching ([nodeId], [property]), or null.
int? animationTrackIndexFor(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
  String property,
) {
  final clipId = editing.clipId;
  final playerNode = editing.playerNode;
  if (clipId == null || playerNode == null) return null;
  final clip = controller.displayDocument.resources[clipId];
  if (clip is! AnimationClipResource) return null;
  final path = animationPathFromPlayer(controller, playerNode, nodeId);
  final name = controller.displayDocument.nodes[nodeId]?.name;
  for (var i = 0; i < clip.tracks.length; i++) {
    final track = clip.tracks[i];
    if (track.property != property) continue;
    if (track.target == nodeId) return i;
    if (path != null && track.targetPath == path) return i;
    // Single-segment paths resolve by recursive name search at bind time.
    if (name != null && name.isNotEmpty && track.targetPath == name) return i;
  }
  return null;
}

/// Whether the active clip's track for ([nodeId], [property]) has a key at
/// the playhead (within half a millisecond).
bool animationKeyedAtPlayhead(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
  String property,
) {
  final index = animationTrackIndexFor(controller, editing, nodeId, property);
  final clip = editing.clipId == null
      ? null
      : controller.displayDocument.resources[editing.clipId!];
  if (index == null || clip is! AnimationClipResource) return false;
  for (final t in trackKeyTimes(clip.tracks[index], clip.frameRate)) {
    if ((t - editing.playhead).abs() < 5e-4) return true;
  }
  return false;
}

/// Keys [property] of [nodeId] at the playhead into the active clip,
/// creating the track when missing. [value] overrides the live value (a
/// record-mode edit keys the value being written). Returns false when there
/// is no active editable clip, the node sits outside the player's subtree,
/// or the value shape is unsupported.
Future<bool> keyAnimationPropertyAtPlayhead(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
  String property, {
  Object? value,
}) async {
  final clipId = editing.clipId;
  final playerNode = editing.playerNode;
  if (clipId == null || playerNode == null) return false;
  if (controller.document.resources[clipId] is! AnimationClipResource) {
    return false; // Read-only (prefab or imported) clip.
  }
  final path = animationPathFromPlayer(controller, playerNode, nodeId);
  if (path == null) return false;
  var index = animationTrackIndexFor(controller, editing, nodeId, property);
  if (index == null) {
    await controller.run('addAnimationTrack', {
      'clipId': clipId.toToken(),
      'property': property,
      'target': nodeId.toToken(),
      'path': path,
    });
    final clip = controller.document.resources[clipId];
    if (clip is! AnimationClipResource) return false;
    index = clip.tracks.length - 1;
  }
  final keyed = value ?? animationKeyValue(controller, nodeId, property);
  if (keyed == null) return false;
  // The key supersedes an unkeyed edit; dropping it first keeps the re-pose
  // after the key from painting the stale edit back over it.
  final pending = controller.pendingAnimationEdits[(nodeId, property)];
  controller.clearPendingAnimationEdit(nodeId, property);
  final rate = (controller.document.resources[clipId] as AnimationClipResource)
      .frameRate;
  try {
    await controller.run('keyAnimationValue', {
      'clipId': clipId.toToken(),
      'track': index,
      'frame': rate.nearestFrame(editing.playhead),
      'value': keyed,
    });
  } on CommandException {
    if (pending != null) {
      controller.setPendingAnimationEdit(nodeId, property, pending);
    }
    return false;
  }
  return true;
}

/// Why [nodeId] cannot be keyed into the active clip, or null when it can.
///
/// Keying fails for structural reasons the user cannot see (a node outside
/// the player's subtree, a read-only clip), so the reason is surfaced rather
/// than the dot silently doing nothing.
String? animationKeyBlockedReason(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
) {
  final clipId = editing.clipId;
  final playerNode = editing.playerNode;
  if (clipId == null || playerNode == null) {
    return 'Open a clip in the Animation panel first.';
  }
  if (controller.document.resources[clipId] is! AnimationClipResource) {
    return 'This clip is read-only (it comes from a prefab or an imported '
        'library). Extract it into this document to edit it.';
  }
  if (animationPathFromPlayer(controller, playerNode, nodeId) == null) {
    final player = controller.displayDocument.nodes[playerNode];
    final name = player == null || player.name.isEmpty
        ? 'the player'
        : '"${player.name}"';
    return 'This node is outside $name\'s subtree, so the clip cannot bind '
        'it. Move the Animation Player onto a common ancestor, or add one '
        'to this node.';
  }
  return null;
}

/// Whether a transform or property write on [nodeId] can become keys in the
/// active clip. Checked before any key is written so transform recording is
/// all-or-nothing, never a partial key set with the rest silently dropped.
bool canKeyAnimation(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
) {
  final clipId = editing.clipId;
  final playerNode = editing.playerNode;
  if (clipId == null || playerNode == null) return false;
  if (controller.document.resources[clipId] is! AnimationClipResource) {
    return false; // Read-only (prefab or imported) clip.
  }
  return animationPathFromPlayer(controller, playerNode, nodeId) != null;
}

/// Routes a transform write while a clip is open, returning the channels
/// left for the rest pose.
///
/// With record armed the whole write becomes keys at the playhead. With
/// record off, a channel the clip animates becomes an unkeyed preview edit
/// ([EditorController.setPendingAnimationEdit]), since the clip would hide a
/// rest-pose edit; other channels still edit the rest pose. Installed on the
/// controller as its transform hook, so viewport gizmo drags and the
/// inspector's transform rows both route through it.
Future<TransformWrite> routeTransformForAnimation(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
  TransformWrite write,
) async {
  if (!editing.active) return write;
  final (:translation, :scale, :rotation) = write;
  if (editing.record) {
    if (!canKeyAnimation(controller, editing, nodeId)) return write;
    var keyed = false;
    Future<void> key(String property, Object? value) async {
      if (value == null) return;
      if (await keyAnimationPropertyAtPlayhead(
        controller,
        editing,
        nodeId,
        property,
        value: value,
      )) {
        keyed = true;
      }
    }

    await key(AnimationTrackProperties.translation, translation);
    await key(AnimationTrackProperties.rotation, rotation);
    await key(AnimationTrackProperties.scale, scale);
    return keyed ? (translation: null, scale: null, rotation: null) : write;
  }
  T? pend<T extends Object>(String property, T? value) {
    if (value == null) return null;
    if (animationTrackIndexFor(controller, editing, nodeId, property) == null) {
      return value;
    }
    return controller.setPendingAnimationEdit(nodeId, property, value)
        ? null
        : value;
  }

  return (
    translation: pend(AnimationTrackProperties.translation, translation),
    scale: pend(AnimationTrackProperties.scale, scale),
    rotation: pend(AnimationTrackProperties.rotation, rotation),
  );
}

/// Routes an edit of an animatable [property] on [nodeId] while a clip is
/// open. With record armed it keys [value] at the playhead, after
/// [beforeKey] agrees; with record off, a property the clip animates shows
/// as an unkeyed preview edit. Returns false when neither took the edit, so
/// the caller writes the rest value.
Future<bool> routePropertyForAnimation(
  EditorController controller,
  AnimationEditingState editing,
  LocalId nodeId,
  String property,
  Object value, {
  Future<bool> Function()? beforeKey,
}) async {
  if (!editing.active) return false;
  if (editing.record) {
    // A declined precondition (making a shared material unique) drops the
    // edit rather than writing the rest value behind the user's back.
    if (beforeKey != null && !await beforeKey()) return true;
    return keyAnimationPropertyAtPlayhead(
      controller,
      editing,
      nodeId,
      property,
      value: value,
    );
  }
  if (animationTrackIndexFor(controller, editing, nodeId, property) == null) {
    return false;
  }
  return controller.setPendingAnimationEdit(nodeId, property, value);
}

/// The Animation panel widget.
/// A toolbar action, shown as an icon button inline or as a menu item once
/// the toolbar is too narrow. [checked] marks a toggle.
typedef _ToolAction = ({
  String tooltip,
  String label,
  Widget icon,
  VoidCallback onPressed,
  bool? checked,
});

class AnimationPanel extends StatefulWidget {
  const AnimationPanel({
    super.key,
    required this.controller,
    required this.editing,
  });

  final EditorController controller;
  final AnimationEditingState editing;

  @override
  State<AnimationPanel> createState() => _AnimationPanelState();
}

class _AnimationPanelState extends State<AnimationPanel>
    with SingleTickerProviderStateMixin {
  static const double _rowHeight = 26;
  static const double _rulerHeight = 26;
  static const double _trackListWidth = 240;

  double _pixelsPerSecond = 160;
  bool _snap = true;
  bool _playing = false;
  bool _curveMode = false;
  int _selectedTrack = 0;
  Ticker? _ticker;
  Duration _lastTick = Duration.zero;
  final ScrollController _vertical = ScrollController();
  final ScrollController _verticalTimeline = ScrollController();
  bool _syncingScroll = false;

  // A drag in flight: the track index, the grabbed key time, and its
  // current (unsnapped) preview delta. Committed on release.
  (int, double, double)? _keyDrag;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
    widget.editing.addListener(_onChanged);
    _vertical.addListener(() => _mirrorScroll(_vertical, _verticalTimeline));
    _verticalTimeline.addListener(
      () => _mirrorScroll(_verticalTimeline, _vertical),
    );
  }

  void _mirrorScroll(ScrollController from, ScrollController to) {
    if (_syncingScroll || !from.hasClients || !to.hasClients) return;
    _syncingScroll = true;
    to.jumpTo(from.offset.clamp(0.0, to.position.maxScrollExtent));
    _syncingScroll = false;
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    widget.editing.removeListener(_onChanged);
    _ticker?.dispose();
    _vertical.dispose();
    _verticalTimeline.dispose();
    super.dispose();
  }

  EditorController get controller => widget.controller;
  AnimationEditingState get editing => widget.editing;

  // --- model access -------------------------------------------------------

  /// Nodes in the display document carrying an animationPlayer component.
  List<NodeSpec> _playerNodes() => [
    for (final node in controller.displayDocument.nodes.values)
      if (node.components.any((c) => c.type == 'animationPlayer')) node,
  ];

  ComponentSpec? _playerSpec(LocalId nodeId) {
    final node = controller.displayDocument.nodes[nodeId];
    if (node == null) return null;
    for (final component in node.components) {
      if (component.type == 'animationPlayer') return component;
    }
    return null;
  }

  // The SOURCE document's player spec, the one clip-list edits rewrite (the
  // composed copy holds inlined external refs that must never bake back).
  /// The clip resources the active player references (editable ones live in
  /// the source document).
  List<AnimationClipResource> _playerClips(LocalId nodeId) {
    final spec = _playerSpec(nodeId);
    final clips = spec?.properties['clips'];
    if (clips is! ListValue) return const [];
    return [
      for (final value in clips.values)
        if (value is ResourceRefValue &&
            controller.displayDocument.resources[value.id]
                is AnimationClipResource)
          controller.displayDocument.resources[value.id]!
              as AnimationClipResource,
    ];
  }

  AnimationClipResource? get _activeClip {
    final id = editing.clipId;
    if (id == null) return null;
    final resource = controller.displayDocument.resources[id];
    return resource is AnimationClipResource ? resource : null;
  }

  /// Whether the active clip is authored in the open document (editable);
  /// prefab and imported clips are read-only until extracted.
  bool get _clipEditable =>
      editing.clipId != null &&
      controller.document.resources[editing.clipId!] is AnimationClipResource;

  double get _length {
    final clip = _activeClip;
    if (clip == null) return 0;
    final length = clipLength(controller.displayDocument, clip);
    return length <= 0 ? 1 : length;
  }

  // --- preview ------------------------------------------------------------

  void _applyPreview() {
    final playerNode = editing.playerNode;
    final clip = _activeClip;
    if (playerNode == null || clip == null) return;
    controller.previewAnimationTime(playerNode, clip.name, editing.playhead);
  }

  // The active clip's frame grid, which its keys and events sit on.
  FrameRate get _rate => _activeClip?.frameRate ?? FrameRate.fps60;

  void _seek(double t, {bool snap = true}) {
    var time = t.clamp(0.0, _length);
    if (snap && _snap) {
      time = _rate.secondsAt(_rate.nearestFrame(time)).clamp(0.0, _length);
    }
    editing.seek(time);
    _applyPreview();
  }

  void _togglePlay() {
    if (_playing) {
      _ticker?.stop();
      setState(() => _playing = false);
      return;
    }
    _ticker ??= createTicker(_onPlayTick);
    _lastTick = Duration.zero;
    _ticker!.start();
    setState(() => _playing = true);
  }

  void _onPlayTick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 0.0
        : (elapsed - _lastTick).inMicroseconds / 1e6;
    _lastTick = elapsed;
    if (dt <= 0) return;
    var next = editing.playhead + dt;
    if (next > _length) next = _length <= 0 ? 0 : next % _length;
    editing.seek(next);
    _applyPreview();
  }

  void _stop() {
    _ticker?.stop();
    _playing = false;
    editing.seek(0);
    final playerNode = editing.playerNode;
    if (playerNode != null) controller.endAnimationPreview(playerNode);
    setState(() {});
  }

  // Leaves clip editing but keeps the player, so the panel's auto-adopt
  // (which only fills an empty player slot) does not reopen the clip.
  void _closeClip() {
    final playerNode = editing.playerNode;
    if (playerNode == null) return;
    _ticker?.stop();
    _playing = false;
    controller.endAnimationPreview(playerNode);
    editing.activate(playerNode, null);
    setState(() {});
  }

  Future<void> _renameClip() async {
    final clip = _activeClip;
    if (clip == null || !_clipEditable) return;
    final name = await promptForName(
      context,
      'Rename clip',
      confirmLabel: 'Rename',
      initialValue: clip.name,
    );
    if (name == null || name.isEmpty || name == clip.name) return;
    await controller.run('setAnimationClipMetadata', {
      'clipId': clip.id.toToken(),
      'name': name,
    });
    // The preview addresses the clip by name.
    if (mounted) _applyPreview();
  }

  void _deactivate() {
    _ticker?.stop();
    _playing = false;
    final playerNode = editing.playerNode;
    if (playerNode != null) controller.endAnimationPreview(playerNode);
    if (editing.record) editing.record = false;
    editing.activate(null, null);
    setState(() {});
  }

  // --- edits --------------------------------------------------------------

  Future<void> _createClip() async {
    final playerNode = editing.playerNode;
    if (playerNode == null ||
        sourcePlayerSpec(controller, playerNode) == null) {
      return;
    }
    final name = await promptForName(context, 'New clip name');
    if (name == null || name.isEmpty) return;
    final clipId = await createClipForPlayer(controller, playerNode, name);
    if (clipId != null) editing.activate(playerNode, clipId);
  }

  // Imported tracks are dense samples; converting decimates them into
  // editable curve lanes so the graph editor can open them.
  Future<void> _convertTrack(int index) async {
    final clipId = editing.clipId;
    if (clipId == null) return;
    final tolerance = await promptForName(
      context,
      'Decimation tolerance (0 keeps every sample)',
      confirmLabel: 'Convert',
      initialValue: '0.001',
    );
    if (tolerance == null) return;
    final parsed = double.tryParse(tolerance.trim());
    if (parsed == null || parsed < 0) {
      if (mounted) {
        await showAnimationError(
          context,
          'Convert track',
          'Tolerance must be a number at or above zero.',
        );
      }
      return;
    }
    try {
      await controller.run('convertAnimationTrackToKeyframed', {
        'clipId': clipId.toToken(),
        'track': index,
        'tolerance': parsed,
      });
    } on CommandException catch (error) {
      if (mounted) await showAnimationError(context, 'Convert track', error);
    }
  }

  Future<void> _addExistingClips() async {
    final playerNode = editing.playerNode;
    if (playerNode == null ||
        sourcePlayerSpec(controller, playerNode) == null) {
      return;
    }
    final present = {
      for (final entry in playerClipEntries(controller, playerNode))
        if (entry.id != null) entry.id!,
    };
    final chosen = await pickExistingClips(context, [
      for (final clip in documentClips(controller))
        if (!present.contains(clip.id)) clip,
    ]);
    if (chosen == null || chosen.isEmpty) return;
    await addExistingClips(controller, playerNode, chosen);
    editing.activate(playerNode, chosen.first);
  }

  Future<void> _linkLibraryClips() async {
    final playerNode = editing.playerNode;
    if (playerNode == null ||
        sourcePlayerSpec(controller, playerNode) == null) {
      return;
    }
    final path = await pickAnimationLibraryFile();
    if (path == null || !mounted) return;
    LibraryClips? library;
    try {
      library = await resolveAnimationLibrary(controller, path);
    } catch (error) {
      if (mounted) await showAnimationError(context, 'Library import', error);
      return;
    }
    if (!mounted) return;
    if (library == null) {
      await showAnimationError(
        context,
        'Library import',
        'No animation clips found in $path.',
      );
      return;
    }
    final chosen = await pickClipNames(context, library.asset, library.clips);
    if (chosen == null || chosen.isEmpty) return;
    await addLibraryClips(controller, playerNode, library.asset, chosen);
  }

  LocalId? _trackTargetNode(AnimationTrackSpec track) {
    if (track.target != null) return track.target;
    // Resolve the path against the display document from the player node.
    var current = editing.playerNode;
    if (track.targetPath.isEmpty) return current;
    for (final segment in track.targetPath.split('/')) {
      if (current == null) return null;
      final node = controller.displayDocument.nodes[current];
      if (node == null) return null;
      LocalId? next;
      final queue = List.of(node.children);
      while (queue.isNotEmpty) {
        final childId = queue.removeAt(0);
        final child = controller.displayDocument.nodes[childId];
        if (child == null) continue;
        if (child.name == segment) {
          next = childId;
          break;
        }
        queue.addAll(child.children);
      }
      current = next;
    }
    return current;
  }

  Future<void> _keyTrackAtPlayhead(int trackIndex) async {
    final clip = _activeClip;
    if (clip == null || !_clipEditable) return;
    final track = clip.tracks[trackIndex];
    final target = _trackTargetNode(track);
    if (target == null) return;
    final value = animationKeyValue(controller, target, track.property);
    if (value == null) return;
    await controller.run('keyAnimationValue', {
      'clipId': editing.clipId!.toToken(),
      'track': trackIndex,
      'frame': clip.frameRate.nearestFrame(editing.playhead),
      'value': value,
    });
  }

  Future<void> _deleteKey(int trackIndex, double t) async {
    final clip = _activeClip;
    if (clip == null || !_clipEditable) return;
    final track = clip.tracks[trackIndex];
    if (track.data case KeyframedTrackData(:final lanes)) {
      for (final lane in lanes) {
        final laneName = switch (lane) {
          ScalarCurveLane(:final lane) => lane,
          RotationCurveLane() => 'q',
          DiscreteCurveLane() => 'v',
        };
        await controller.run('deleteAnimationKeys', {
          'clipId': editing.clipId!.toToken(),
          'track': trackIndex,
          'lane': laneName,
          'frames': [clip.frameRate.nearestFrame(t)],
        });
      }
    }
  }

  Future<void> _commitKeyDrag() async {
    final drag = _keyDrag;
    _keyDrag = null;
    if (drag == null || !_clipEditable) return;
    final (trackIndex, from, delta) = drag;
    // Keys sit on whole frames, so a drag always lands on one.
    final rate = _rate;
    final fromFrame = rate.nearestFrame(from);
    final moved = rate.nearestFrame(from + delta) - fromFrame;
    if (moved == 0) {
      setState(() {});
      return;
    }
    await controller.run('moveAnimationKeys', {
      'clipId': editing.clipId!.toToken(),
      'track': trackIndex,
      'frames': [fromFrame],
      'delta': moved,
    });
  }

  Future<void> _addTrack() async {
    final clip = _activeClip;
    final playerNode = editing.playerNode;
    if (clip == null || playerNode == null || !_clipEditable) return;
    // Target the selected node when it sits under the player, else the
    // player's own node.
    final selection = controller.selection.primary;
    final target =
        (selection != null &&
            controller.displayDocument.nodes[selection] != null)
        ? selection
        : playerNode;
    final options = _animatableProperties(target);
    if (options.isEmpty || !mounted) return;
    final choice = await showMenu<String>(
      context: context,
      position: _menuPosition(context),
      items: [
        for (final option in options)
          PopupMenuItem(value: option, height: 32, child: Text(option)),
      ],
    );
    if (choice == null) return;
    await controller.run('addAnimationTrack', {
      'clipId': editing.clipId!.toToken(),
      'property': choice,
      'target': target.toToken(),
    });
  }

  /// The animatable property paths of the node with [nodeId], schema-driven.
  List<String> _animatableProperties(LocalId nodeId) {
    final node = controller.displayDocument.nodes[nodeId];
    if (node == null) return const [];
    const animatableKinds = {
      ComponentPropertyKind.number,
      ComponentPropertyKind.integer,
      ComponentPropertyKind.vec2,
      ComponentPropertyKind.vec3,
      ComponentPropertyKind.vec4,
      ComponentPropertyKind.boolean,
      ComponentPropertyKind.string,
    };
    return [
      AnimationTrackProperties.translation,
      AnimationTrackProperties.rotation,
      AnimationTrackProperties.scale,
      'visible',
      for (final component in node.components)
        if (component.type != 'animationPlayer')
          for (final def in controller.componentSchema(component.type))
            if (animatableKinds.contains(def.kind) && !def.transient)
              AnimationTrackProperties.component(component.type, def.name),
    ];
  }

  RelativeRect _menuPosition(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    final offset = box?.localToGlobal(Offset.zero) ?? Offset.zero;
    return RelativeRect.fromLTRB(offset.dx, offset.dy, offset.dx, offset.dy);
  }

  // --- build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final players = _playerNodes();

    // Keep the active player valid.
    if (editing.playerNode != null &&
        players.every((n) => n.id != editing.playerNode)) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _deactivate());
    }

    // Adopt a player without making the user hunt for the dropdown: the
    // selected node's, else the only one in the scene.
    if (editing.playerNode == null && players.isNotEmpty) {
      final selected = controller.selection.primary;
      final adopt = players.any((n) => n.id == selected)
          ? selected
          : (players.length == 1 ? players.single.id : null);
      if (adopt != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || editing.playerNode != null) return;
          editing.activate(adopt, _playerClips(adopt).firstOrNull?.id);
        });
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toolbar(scheme, players),
        Expanded(
          child: _activeClip == null
              ? Center(child: _emptyState(scheme, players))
              : _timeline(scheme),
        ),
      ],
    );
  }

  /// The empty state always offers the next action, so an empty Animation
  /// panel is never a dead end.
  Widget _emptyState(ColorScheme scheme, List<NodeSpec> players) {
    final selected = controller.selection.primary;
    final selectedHasPlayer =
        selected != null && players.any((n) => n.id == selected);
    final style = TextStyle(color: scheme.onSurfaceVariant);
    if (players.isEmpty || (editing.playerNode == null && !selectedHasPlayer)) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            players.isEmpty
                ? 'No node in this scene has an Animation Player.'
                : 'Pick a player above, or add one to the selected node.',
            style: style,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: selected == null ? null : _addPlayerToSelection,
            child: Text(
              selected == null
                  ? 'Select a node first'
                  : 'Add Animation Player to selection',
            ),
          ),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('This player has no clip selected.', style: style),
        const SizedBox(height: 8),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            FilledButton.tonal(
              onPressed: _createClip,
              child: const Text('New clip'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: _addExistingClips,
              child: const Text('Add existing'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: _linkLibraryClips,
              child: const Text('Link library'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _addPlayerToSelection() async {
    final selected = controller.selection.primary;
    if (selected == null) return;
    await controller.run('addComponent', {
      'nodeId': selected.toToken(),
      'componentType': 'animationPlayer',
    });
    editing.activate(selected, null);
  }

  /// Width of a toolbar icon button, for deciding what fits inline.
  static const double _toolButtonWidth = 40;

  /// Room the player and clip pickers keep before anything else is inlined.
  static const double _pickerWidth = 120;

  Widget _toolbar(ColorScheme scheme, List<NodeSpec> players) {
    final playerNode = editing.playerNode;
    final clips = playerNode == null
        ? const <AnimationClipResource>[]
        : _playerClips(playerNode);
    final clipActions = playerNode == null
        ? const <_ToolAction>[]
        : _clipActions();
    final viewActions = _activeClip == null
        ? const <_ToolAction>[]
        : _viewActions(scheme);
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth - 12;
        final pickers = (playerNode == null ? 1 : 2) * _pickerWidth;
        final transport = _activeClip == null
            ? 0.0
            : 3 * _toolButtonWidth + 72 + (_clipEditable ? 0 : 140);
        // Too narrow for the pickers beside the transport: the pickers get a
        // row of their own.
        final stacked = width < pickers + transport + _toolButtonWidth;
        // Clip management collapses into the overflow menu first, then the
        // view controls; the pickers and transport always stay.
        var room = width - transport - (stacked ? 0 : pickers);
        final allInline =
            room >=
            (clipActions.length + viewActions.length) * _toolButtonWidth;
        if (!allInline) room -= _toolButtonWidth;
        final viewInline =
            allInline || room >= viewActions.length * _toolButtonWidth;
        final overflow = [
          if (!allInline) ...clipActions,
          if (!viewInline) ...viewActions,
        ];
        final pickerRow = [
          Flexible(child: _playerPicker(players)),
          const SizedBox(width: 8),
          if (playerNode != null) Flexible(child: _clipPicker(clips)),
        ];
        final controls = [
          if (allInline) ...clipActions.map(_toolButton),
          const Spacer(),
          if (_activeClip != null) ..._transport(scheme),
          if (viewInline) ...viewActions.map(_toolButton),
          if (overflow.isNotEmpty) _overflowMenu(overflow),
        ];
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          color: scheme.surfaceContainerHighest,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (stacked) ...[
                SizedBox(height: 36, child: Row(children: pickerRow)),
                SizedBox(height: 36, child: Row(children: controls)),
              ] else
                SizedBox(
                  height: 36,
                  child: Row(children: [...pickerRow, ...controls]),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _playerPicker(List<NodeSpec> players) {
    final playerNode = editing.playerNode;
    return DropdownButton<LocalId>(
      key: const ValueKey('animation.playerPicker'),
      value: players.any((n) => n.id == playerNode) ? playerNode : null,
      hint: const Text('Player'),
      underline: const SizedBox.shrink(),
      isExpanded: true,
      items: [
        for (final node in players)
          DropdownMenuItem(
            value: node.id,
            child: Text(
              node.name.isEmpty ? '(unnamed)' : node.name,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (id) {
        _deactivate();
        if (id != null) {
          final first = _playerClips(id).firstOrNull;
          editing.activate(id, first?.id);
        }
      },
    );
  }

  Widget _clipPicker(List<AnimationClipResource> clips) {
    final playerNode = editing.playerNode!;
    return DropdownButton<LocalId>(
      key: const ValueKey('animation.clipPicker'),
      value: clips.any((c) => c.id == editing.clipId) ? editing.clipId : null,
      hint: const Text('Clip'),
      underline: const SizedBox.shrink(),
      isExpanded: true,
      items: [
        const DropdownMenuItem(child: Text('(none)')),
        for (final clip in clips)
          DropdownMenuItem(
            value: clip.id,
            child: Text(
              clip.name.isEmpty ? '(unnamed)' : clip.name,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
      onChanged: (id) {
        _stop();
        if (id == null) {
          _closeClip();
          return;
        }
        editing.activate(playerNode, id);
      },
    );
  }

  List<_ToolAction> _clipActions() => [
    if (editing.clipId != null)
      (
        tooltip:
            'Close the clip and leave animation mode (the scene returns to '
            'its rest pose)',
        label: 'Close clip',
        icon: const Icon(Icons.close, size: 16),
        onPressed: _closeClip,
        checked: null,
      ),
    if (_activeClip != null && _clipEditable)
      (
        tooltip: 'Rename clip',
        label: 'Rename clip',
        icon: const Icon(Icons.edit, size: 16),
        onPressed: _renameClip,
        checked: null,
      ),
    (
      tooltip: 'New clip',
      label: 'New clip',
      icon: const Icon(Icons.add, size: 18),
      onPressed: _createClip,
      checked: null,
    ),
    (
      tooltip: 'Add an existing clip from this document',
      label: 'Add existing clip',
      icon: const Icon(Icons.playlist_add, size: 18),
      onPressed: _addExistingClips,
      checked: null,
    ),
    (
      tooltip: 'Link clips from an animation library',
      label: 'Link library clips',
      icon: const Icon(Icons.library_add, size: 16),
      onPressed: _linkLibraryClips,
      checked: null,
    ),
  ];

  List<_ToolAction> _viewActions(ColorScheme scheme) => [
    (
      tooltip: _snap
          ? 'The playhead snaps to frames ($_rate a second)'
          : 'The playhead moves freely',
      label: 'Snap to frames',
      icon: Icon(
        Icons.grid_on,
        size: 16,
        color: _snap ? scheme.primary : scheme.onSurfaceVariant,
      ),
      onPressed: () => setState(() => _snap = !_snap),
      checked: _snap,
    ),
    (
      tooltip: _curveMode ? 'Dopesheet' : 'Curve editor',
      label: 'Curve editor',
      icon: Icon(_curveMode ? Icons.view_timeline : Icons.show_chart, size: 16),
      onPressed: () => setState(() => _curveMode = !_curveMode),
      checked: _curveMode,
    ),
    (
      tooltip: 'Zoom out',
      label: 'Zoom out',
      icon: const Icon(Icons.zoom_out, size: 16),
      onPressed: () => _zoom(1 / 1.5),
      checked: null,
    ),
    (
      tooltip: 'Zoom in',
      label: 'Zoom in',
      icon: const Icon(Icons.zoom_in, size: 16),
      onPressed: () => _zoom(1.5),
      checked: null,
    ),
  ];

  void _zoom(double factor) => setState(
    () => _pixelsPerSecond = (_pixelsPerSecond * factor).clamp(20.0, 1000.0),
  );

  Widget _toolButton(_ToolAction action) => IconButton(
    tooltip: action.tooltip,
    icon: action.icon,
    onPressed: action.onPressed,
  );

  Widget _overflowMenu(List<_ToolAction> actions) {
    return PopupMenuButton<VoidCallback>(
      tooltip: 'More clip and view actions',
      icon: const Icon(Icons.more_horiz, size: 18),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        for (final action in actions)
          if (action.checked case final checked?)
            CheckedPopupMenuItem(
              value: action.onPressed,
              checked: checked,
              child: Text(action.label),
            )
          else
            PopupMenuItem(
              value: action.onPressed,
              child: Row(
                children: [
                  SizedBox(width: 24, child: action.icon),
                  const SizedBox(width: 8),
                  Text(action.label),
                ],
              ),
            ),
      ],
    );
  }

  List<Widget> _transport(ColorScheme scheme) => [
    if (!_clipEditable)
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Text(
          'Read-only (prefab clip)',
          style: TextStyle(color: scheme.tertiary, fontSize: 12),
        ),
      ),
    IconButton(
      tooltip: _playing ? 'Pause' : 'Play',
      icon: Icon(_playing ? Icons.pause : Icons.play_arrow, size: 20),
      onPressed: _togglePlay,
    ),
    IconButton(
      tooltip: 'Stop and restore the rest pose',
      icon: const Icon(Icons.stop, size: 20),
      onPressed: _stop,
    ),
    SizedBox(
      width: 72,
      child: Text(
        '${editing.playhead.toStringAsFixed(2)}s',
        textAlign: TextAlign.center,
        style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
      ),
    ),
    IconButton(
      tooltip: editing.record
          ? 'Disarm record'
          : 'Arm record (property edits become keys)',
      icon: Icon(
        Icons.fiber_manual_record,
        size: 18,
        color: editing.record ? scheme.error : scheme.onSurfaceVariant,
      ),
      onPressed: _clipEditable ? () => editing.record = !editing.record : null,
    ),
  ];

  Widget _timeline(ColorScheme scheme) {
    final clip = _activeClip!;
    final record = editing.record && _clipEditable;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: record
            ? Border.all(color: scheme.error, width: 2)
            : const Border(),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: math.min(_trackListWidth, constraints.maxWidth * 0.4),
              child: _trackList(scheme, clip),
            ),
            VerticalDivider(width: 1, color: scheme.outlineVariant),
            Expanded(
              child: _curveMode
                  ? AnimationCurveEditor(
                      source: ClipCurveSource(
                        controller: controller,
                        editing: editing,
                        trackIndex: _selectedTrack.clamp(
                          0,
                          clip.tracks.isEmpty ? 0 : clip.tracks.length - 1,
                        ),
                      ),
                      playhead: editing.playhead,
                      onScrub: _seek,
                    )
                  : _dopesheet(scheme, clip),
            ),
          ],
        ),
      ),
    );
  }

  Widget _trackList(ColorScheme scheme, AnimationClipResource clip) {
    return Column(
      children: [
        SizedBox(
          height: _rulerHeight,
          child: Row(
            children: [
              const SizedBox(width: 8),
              Text(
                'Tracks',
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 12),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Add track (for the selected node)',
                icon: const Icon(Icons.add, size: 16),
                onPressed: _clipEditable ? _addTrack : null,
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: _vertical,
            itemExtent: _rowHeight,
            itemCount: clip.tracks.length,
            itemBuilder: (context, index) {
              final track = clip.tracks[index];
              final label = track.targetPath.isEmpty
                  ? track.property
                  : '${track.targetPath} · ${track.property}';
              return InkWell(
                onTap: () => setState(() => _selectedTrack = index),
                child: Container(
                  height: _rowHeight,
                  color: _selectedTrack == index
                      ? scheme.primaryContainer.withValues(alpha: 0.35)
                      : null,
                  child: Row(
                    children: [
                      const SizedBox(width: 8),
                      Expanded(
                        child: Tooltip(
                          message: label,
                          waitDuration: const Duration(milliseconds: 600),
                          child: Text(
                            label,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: track.muted
                                  ? scheme.onSurfaceVariant
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                      if (track.data is SampledTrackData &&
                          !track.property.startsWith(
                            AnimationTrackProperties.pathPrefix,
                          ))
                        _tinyIconButton(
                          icon: Icons.auto_graph,
                          tooltip:
                              'Convert to keyframes (imported samples cannot '
                              'be curve edited)',
                          color: scheme.tertiary,
                          onPressed: _clipEditable
                              ? () => _convertTrack(index)
                              : null,
                        ),
                      _tinyIconButton(
                        icon: Icons.fiber_manual_record,
                        tooltip: 'Key at playhead',
                        color: scheme.onSurfaceVariant,
                        onPressed: _clipEditable
                            ? () => _keyTrackAtPlayhead(index)
                            : null,
                      ),
                      _tinyIconButton(
                        icon: track.muted
                            ? Icons.visibility_off
                            : Icons.visibility,
                        tooltip: track.muted ? 'Unmute' : 'Mute',
                        color: track.muted
                            ? scheme.tertiary
                            : scheme.onSurfaceVariant,
                        onPressed: _clipEditable
                            ? () => controller.run('setAnimationTrackFlags', {
                                'clipId': editing.clipId!.toToken(),
                                'track': index,
                                'muted': !track.muted,
                              })
                            : null,
                      ),
                      _tinyIconButton(
                        icon: track.locked ? Icons.lock : Icons.lock_open,
                        tooltip: track.locked ? 'Unlock' : 'Lock',
                        color: track.locked
                            ? scheme.tertiary
                            : scheme.onSurfaceVariant,
                        onPressed: _clipEditable
                            ? () => controller.run('setAnimationTrackFlags', {
                                'clipId': editing.clipId!.toToken(),
                                'track': index,
                                'locked': !track.locked,
                              })
                            : null,
                      ),
                      _tinyIconButton(
                        icon: Icons.close,
                        tooltip: 'Remove track',
                        color: scheme.onSurfaceVariant,
                        onPressed: _clipEditable
                            ? () => controller.run('removeAnimationTrack', {
                                'clipId': editing.clipId!.toToken(),
                                'track': index,
                              })
                            : null,
                      ),
                      const SizedBox(width: 4),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _tinyIconButton({
    required IconData icon,
    required String tooltip,
    required Color color,
    VoidCallback? onPressed,
  }) {
    return SizedBox(
      width: 24,
      height: 24,
      child: IconButton(
        padding: EdgeInsets.zero,
        iconSize: 14,
        tooltip: tooltip,
        icon: Icon(
          icon,
          color: onPressed == null ? color.withValues(alpha: 0.4) : color,
        ),
        onPressed: onPressed,
      ),
    );
  }

  Widget _dopesheet(ColorScheme scheme, AnimationClipResource clip) {
    final width = _length * _pixelsPerSecond + 120;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewWidth = constraints.maxWidth;
        return Listener(
          onPointerSignal: (event) {},
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width < viewWidth ? viewWidth : width,
              child: Column(
                children: [
                  GestureDetector(
                    key: const ValueKey('animation.ruler'),
                    behavior: HitTestBehavior.opaque,
                    onTapDown: (d) =>
                        _seek(d.localPosition.dx / _pixelsPerSecond),
                    onHorizontalDragUpdate: (d) =>
                        _seek(d.localPosition.dx / _pixelsPerSecond),
                    child: CustomPaint(
                      size: Size(double.infinity, _rulerHeight),
                      painter: _RulerPainter(
                        scheme: scheme,
                        pixelsPerSecond: _pixelsPerSecond,
                        length: _length,
                        playhead: editing.playhead,
                        fps: _rate.framesPerSecond,
                        events: [
                          for (final e in clip.events)
                            clip.frameRate.secondsAt(e.frame),
                        ],
                      ),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTapDown: (d) {
                        final index = _rowAt(d.localPosition.dy);
                        if (index != null) {
                          _seek(d.localPosition.dx / _pixelsPerSecond);
                          _keyTrackAtPlayhead(index);
                        }
                      },
                      onSecondaryTapDown: (d) => _keyContextMenu(d, clip),
                      onHorizontalDragStart: (d) {
                        final hit = _keyAt(d.localPosition, clip);
                        if (hit != null) {
                          setState(() => _keyDrag = (hit.$1, hit.$2, 0));
                        } else {
                          _seek(d.localPosition.dx / _pixelsPerSecond);
                        }
                      },
                      onHorizontalDragUpdate: (d) {
                        final drag = _keyDrag;
                        if (drag == null) {
                          _seek(d.localPosition.dx / _pixelsPerSecond);
                          return;
                        }
                        setState(
                          () => _keyDrag = (
                            drag.$1,
                            drag.$2,
                            drag.$3 + d.delta.dx / _pixelsPerSecond,
                          ),
                        );
                      },
                      onHorizontalDragEnd: (_) => _commitKeyDrag(),
                      child: ListView.builder(
                        controller: _verticalTimeline,
                        itemExtent: _rowHeight,
                        itemCount: clip.tracks.length,
                        itemBuilder: (context, index) => CustomPaint(
                          size: Size(double.infinity, _rowHeight),
                          painter: _TrackRowPainter(
                            scheme: scheme,
                            pixelsPerSecond: _pixelsPerSecond,
                            playhead: editing.playhead,
                            keyTimes: trackKeyTimes(
                              clip.tracks[index],
                              clip.frameRate,
                            ),
                            sampled:
                                clip.tracks[index].data is SampledTrackData,
                            sampledEnd:
                                clip.tracks[index].data is SampledTrackData
                                ? clipLength(
                                    controller.displayDocument,
                                    _singleTrackClip(clip, index),
                                  )
                                : 0,
                            muted: clip.tracks[index].muted,
                            drag: _keyDrag != null && _keyDrag!.$1 == index
                                ? (_keyDrag!.$2, _keyDrag!.$3)
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  // A one-track wrapper so clipLength reports the sampled track's own end.
  AnimationClipResource _singleTrackClip(
    AnimationClipResource clip,
    int index,
  ) => clip.copyWith(
    clearDuration: true,
    tracks: [clip.tracks[index]],
    events: const [],
  );

  int? _rowAt(double dy) {
    final offset = _verticalTimeline.hasClients ? _verticalTimeline.offset : 0;
    final index = ((dy + offset) / _rowHeight).floor();
    final count = _activeClip?.tracks.length ?? 0;
    return index >= 0 && index < count ? index : null;
  }

  (int, double)? _keyAt(Offset position, AnimationClipResource clip) {
    final index = _rowAt(position.dy);
    if (index == null) return null;
    final t = position.dx / _pixelsPerSecond;
    double? best;
    for (final keyTime in trackKeyTimes(clip.tracks[index], clip.frameRate)) {
      final distance = (keyTime - t).abs() * _pixelsPerSecond;
      if (distance < 6 && (best == null || distance < (best - t).abs())) {
        best = keyTime;
      }
    }
    return best == null ? null : (index, best);
  }

  Future<void> _keyContextMenu(
    TapDownDetails details,
    AnimationClipResource clip,
  ) async {
    final hit = _keyAt(details.localPosition, clip);
    if (hit == null || !_clipEditable) return;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        details.globalPosition.dx,
        details.globalPosition.dy,
        details.globalPosition.dx,
        details.globalPosition.dy,
      ),
      items: const [
        PopupMenuItem(value: 'delete', height: 32, child: Text('Delete key')),
      ],
    );
    if (choice == 'delete') await _deleteKey(hit.$1, hit.$2);
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter({
    required this.scheme,
    required this.pixelsPerSecond,
    required this.length,
    required this.playhead,
    required this.fps,
    required this.events,
  });

  final ColorScheme scheme;
  final double pixelsPerSecond;
  final double length;
  final double playhead;
  // TODO(animation-frame-ruler): label the ruler in frames on this rate,
  // since keys and events sit on frames.
  final double fps;
  final List<double> events;

  @override
  void paint(Canvas canvas, Size size) {
    final background = Paint()..color = scheme.surfaceContainerHigh;
    canvas.drawRect(Offset.zero & size, background);
    final tick = Paint()
      ..color = scheme.outlineVariant
      ..strokeWidth = 1;
    // Second ticks with labels; finer ticks when zoomed in.
    final fine = pixelsPerSecond >= 200 ? 0.1 : 0.5;
    for (var t = 0.0; t <= length + 1; t += fine) {
      final x = t * pixelsPerSecond;
      final isSecond = (t - t.roundToDouble()).abs() < fine / 2;
      canvas.drawLine(
        Offset(x, isSecond ? size.height * 0.35 : size.height * 0.65),
        Offset(x, size.height),
        tick,
      );
      if (isSecond) {
        final painter = TextPainter(
          text: TextSpan(
            text: '${t.round()}s',
            style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 10),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        painter.paint(canvas, Offset(x + 3, 1));
      }
    }
    // The clip's end.
    final end = Paint()
      ..color = scheme.tertiary
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(length * pixelsPerSecond, 0),
      Offset(length * pixelsPerSecond, size.height),
      end,
    );
    // Event markers.
    final eventPaint = Paint()..color = scheme.secondary;
    for (final t in events) {
      final x = t * pixelsPerSecond;
      final path = Path()
        ..moveTo(x, size.height)
        ..lineTo(x - 4, size.height - 7)
        ..lineTo(x + 4, size.height - 7)
        ..close();
      canvas.drawPath(path, eventPaint);
    }
    _paintPlayhead(canvas, size, playhead * pixelsPerSecond, scheme);
  }

  @override
  bool shouldRepaint(_RulerPainter old) =>
      old.pixelsPerSecond != pixelsPerSecond ||
      old.length != length ||
      old.playhead != playhead ||
      old.events.length != events.length;
}

void _paintPlayhead(Canvas canvas, Size size, double x, ColorScheme scheme) {
  final paint = Paint()
    ..color = scheme.primary
    ..strokeWidth = 1.5;
  canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
}

class _TrackRowPainter extends CustomPainter {
  _TrackRowPainter({
    required this.scheme,
    required this.pixelsPerSecond,
    required this.playhead,
    required this.keyTimes,
    required this.sampled,
    required this.sampledEnd,
    required this.muted,
    required this.drag,
  });

  final ColorScheme scheme;
  final double pixelsPerSecond;
  final double playhead;
  final List<double> keyTimes;
  final bool sampled;
  final double sampledEnd;
  final bool muted;

  /// A key drag in flight on this row: (grabbed time, delta).
  final (double, double)? drag;

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = scheme.outlineVariant.withValues(alpha: 0.4)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(0, size.height - 0.5),
      Offset(size.width, size.height - 0.5),
      line,
    );
    final keyColor = muted
        ? scheme.onSurfaceVariant.withValues(alpha: 0.4)
        : scheme.onSurface;
    if (sampled) {
      // Dense imported data renders as a clip block, not editable diamonds.
      final block = Paint()..color = scheme.primaryContainer;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            0,
            size.height * 0.25,
            sampledEnd * pixelsPerSecond,
            size.height * 0.5,
          ),
          const Radius.circular(4),
        ),
        block,
      );
    }
    final paint = Paint()..color = keyColor;
    for (final t in keyTimes) {
      var x = t * pixelsPerSecond;
      if (drag != null && t == drag!.$1) x += drag!.$2 * pixelsPerSecond;
      final center = Offset(x, size.height / 2);
      final diamond = Path()
        ..moveTo(center.dx, center.dy - 5)
        ..lineTo(center.dx + 5, center.dy)
        ..lineTo(center.dx, center.dy + 5)
        ..lineTo(center.dx - 5, center.dy)
        ..close();
      canvas.drawPath(diamond, paint);
    }
    _paintPlayhead(canvas, size, playhead * pixelsPerSecond, scheme);
  }

  @override
  bool shouldRepaint(_TrackRowPainter old) =>
      old.pixelsPerSecond != pixelsPerSecond ||
      old.playhead != playhead ||
      old.muted != muted ||
      old.sampled != sampled ||
      old.drag != drag ||
      !_listEquals(old.keyTimes, keyTimes);
}

bool _listEquals(List<double> a, List<double> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
