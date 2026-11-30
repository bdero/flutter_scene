import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'capture.dart';
import 'finder.dart';
import 'frames.dart';
import 'keyboard.dart';
import 'pointer.dart';
import 'text.dart';

/// Thrown for a tool call with bad arguments or a target that is missing or
/// ambiguous. The message is written for the agent.
class DriverError implements Exception {
  /// Creates an error with [message].
  const DriverError(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => 'DriverError: $message';
}

/// One driver tool, shaped for an MCP host to register.
class DriverTool {
  /// Creates a tool definition.
  const DriverTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    this.returnsImage = false,
  });

  /// The tool name.
  final String name;

  /// A one-line description for the agent.
  final String description;

  /// The JSON Schema for the arguments.
  final Map<String, Object?> inputSchema;

  /// Whether [UiDriver.call] returns `{mimeType, width, height, base64}`
  /// image content rather than JSON.
  final bool returnsImage;
}

/// Operates a running app from inside its own process, as a person at the
/// mouse and keyboard would, without touching the OS cursor, keyboard focus,
/// or window order.
///
/// Host it in a dev-only build and expose [tools] through the app's agent
/// transport, dispatching each call to [call].
class UiDriver {
  /// Creates a driver. [timing] is replaced in tests by one that pumps a
  /// fake clock.
  UiDriver({DriverTiming timing = const DriverTiming()})
    : _timing = timing,
      pointer = PointerInjector(timing: timing),
      keys = KeyInjector(timing: timing),
      text = TextInjector(timing: timing);

  final DriverTiming _timing;

  /// The synthesized mouse and trackpad.
  final PointerInjector pointer;

  /// The synthesized keyboard.
  final KeyInjector keys;

  /// The synthesized text input.
  final TextInjector text;

  /// Releases held buttons and keys and removes the synthesized mouse.
  Future<void> dispose() async {
    pointer.dispose();
    await keys.dispose();
  }

  /// The view input goes to when a call names none: the implicit view when
  /// it renders, else the first open view. A multi-window app can leave the
  /// implicit view unused.
  int get defaultViewId {
    final views = renderViews();
    final implicit = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (implicit != null && views.containsKey(implicit.viewId)) {
      return implicit.viewId;
    }
    final ids = views.keys.toList()..sort();
    if (ids.isEmpty) throw const DriverError('No views are open');
    return ids.first;
  }

  /// Every open view.
  List<Map<String, Object?>> listViews() {
    final defaultId = defaultViewId;
    return [
      for (final MapEntry(key: id, value: view) in renderViews().entries)
        {
          'viewId': id,
          'width': view.size.width,
          'height': view.size.height,
          'devicePixelRatio': view.flutterView.devicePixelRatio,
          'default': id == defaultId,
        },
    ];
  }

  /// Makes the app active, as the click that starts a person's session
  /// would, without involving the OS: the framework hears `resumed` the way
  /// the engine reports it. Until then, desktop focus is parked on the root
  /// scope and shortcuts never see a key. Returns whether anything changed.
  Future<bool> activate() async {
    if (SchedulerBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      return false;
    }
    ServicesBinding.instance.channelBuffers.push(
      SystemChannels.lifecycle.name,
      SystemChannels.lifecycle.codec.encodeMessage(
        AppLifecycleState.resumed.toString(),
      ),
      (_) {},
    );
    await _timing.frame();
    return true;
  }

  /// The app's lifecycle state and where keyboard input goes.
  Map<String, Object?> appState() => {
    'lifecycle': SchedulerBinding.instance.lifecycleState?.name,
    'focus': focusSummary(),
  };

  /// Where keyboard input goes now: the primary focus node and the widget
  /// that owns it, or null when nothing has focus.
  Map<String, Object?>? focusSummary() {
    final node = FocusManager.instance.primaryFocus;
    if (node == null) return null;
    final context = node.context;
    final object = context?.findRenderObject();
    return {
      'node': node.toStringShort(),
      'widget': ?context?.widget.runtimeType.toString(),
      if (object != null) 'viewId': ?viewIdOf(object),
      'textField': TextInjector.focusedField() != null,
    };
  }

  // --- targeting ------------------------------------------------------------

  /// How long a target that is not on screen yet (a menu still opening) is
  /// waited for, forcing frames, before the call fails.
  static const Duration findTimeout = Duration(milliseconds: 1500);

  Future<({int viewId, Offset point, UiMatch? match})> _resolve(
    Map<String, Object?> args,
  ) async {
    final x = args['x'];
    final y = args['y'];
    if (x != null || y != null) {
      if (x is! num || y is! num) {
        throw const DriverError('x and y must both be numbers');
      }
      return (
        viewId: _int(args, 'viewId') ?? defaultViewId,
        point: Offset(x.toDouble(), y.toDouble()),
        match: null,
      );
    }
    final UiQuery? query;
    try {
      query = UiQuery.fromJson(args);
    } on ArgumentError catch (e) {
      throw DriverError('${e.message}');
    }
    if (query == null) {
      throw const DriverError(
        'Name a target with x and y, or with text, tooltip, label, '
        'identifier, key, or type',
      );
    }
    final waitMs = _int(args, 'waitMs');
    final timeout = waitMs == null
        ? findTimeout
        : Duration(milliseconds: waitMs);
    final clock = Stopwatch()..start();
    var matches = findAll(query);
    while (matches.where((m) => m.hittable).isEmpty &&
        clock.elapsed < timeout) {
      await _timing.frame();
      await _timing.delay(const Duration(milliseconds: 16));
      matches = findAll(query);
    }
    final match = _pick(query, matches, _int(args, 'index'));
    var point = match.pointAt(_num(args, 'fx') ?? 0.5, _num(args, 'fy') ?? 0.5);
    final ox = _num(args, 'ox');
    final oy = _num(args, 'oy');
    point = Offset(
      ox == null ? point.dx : match.rect.left + ox,
      oy == null ? point.dy : match.rect.top + oy,
    );
    return (viewId: match.viewId, point: point, match: match);
  }

  UiMatch _pick(UiQuery query, List<UiMatch> matches, int? index) {
    if (matches.isEmpty) throw DriverError('Nothing matches $query');
    if (index != null) {
      if (index < 0 || index >= matches.length) {
        throw DriverError(
          'index $index is out of range; $query has ${matches.length} '
          'matches',
        );
      }
      return matches[index];
    }
    final hittable = matches.where((m) => m.hittable).toList();
    if (hittable.length == 1) return hittable.single;
    if (matches.length == 1) {
      throw DriverError(
        '$query matches one widget, but something covers it: '
        '${jsonEncode(matches.single.toJson())}',
      );
    }
    final candidates = (hittable.isEmpty ? matches : hittable).take(10);
    throw DriverError(
      '$query is ambiguous (${matches.length} matches, ${hittable.length} '
      'hittable); pass index or narrow the query. Candidates: '
      '${jsonEncode([for (final m in candidates) m.toJson()])}',
    );
  }

  static int? _int(Map<String, Object?> args, String name) {
    final value = args[name];
    if (value == null) return null;
    if (value is! num) throw DriverError('$name must be a number');
    return value.toInt();
  }

  static double? _num(Map<String, Object?> args, String name) {
    final value = args[name];
    if (value == null) return null;
    if (value is! num) throw DriverError('$name must be a number');
    return value.toDouble();
  }

  static int _buttons(Map<String, Object?> args) =>
      switch (args['button'] ?? 'primary') {
        'primary' || 'left' => kPrimaryButton,
        'secondary' || 'right' => kSecondaryButton,
        'middle' => kMiddleMouseButton,
        final other => throw DriverError('Unknown button "$other"'),
      };

  List<LogicalKeyboardKey> _modifiers(Map<String, Object?> args) {
    final value = args['modifiers'];
    if (value == null) return const [];
    if (value is! List) {
      throw const DriverError('modifiers must be a list of key names');
    }
    try {
      return [for (final name in value) KeyInjector.keyNamed('$name')];
    } on KeySpecError catch (e) {
      throw DriverError(e.message);
    }
  }

  Future<T> _withModifiers<T>(
    Map<String, Object?> args,
    Future<T> Function() action,
  ) async {
    await keys.hold(_modifiers(args));
    try {
      return await action();
    } finally {
      await keys.releaseAll();
    }
  }

  Map<String, Object?> _report(
    ({int viewId, Offset point, UiMatch? match}) target,
  ) => {
    'viewId': target.viewId,
    'x': target.point.dx,
    'y': target.point.dy,
    if (target.match != null) 'target': target.match!.toJson(),
  };

  // --- tree -----------------------------------------------------------------

  static bool _interesting(Widget widget) {
    if (widgetText(widget) != null) return true;
    if (widget is RawTooltip) return true;
    if (widget is Semantics &&
        (widget.properties.label != null ||
            widget.properties.identifier != null)) {
      return true;
    }
    if (widget.key is ValueKey<String>) return true;
    final type = widget.runtimeType.toString();
    return const [
      'Button',
      'Checkbox',
      'Switch',
      'Slider',
      'Dropdown',
      'MenuItem',
      'Tab',
    ].any(type.contains);
  }

  /// A compact, document-ordered list of the labeled and interactive widgets
  /// on screen, so an agent can read the UI as text before looking at pixels.
  Map<String, Object?> tree({int? viewId, bool onlyHittable = false}) {
    final root = WidgetsBinding.instance.rootElement;
    final views = renderViews();
    final nodes = <Map<String, Object?>>[];
    final seen = <RenderObject>{};
    void visit(Element element, int depth) {
      var childDepth = depth;
      if (_interesting(element.widget)) {
        final object = element.findRenderObject();
        if (object is RenderBox &&
            object.attached &&
            object.hasSize &&
            seen.add(object)) {
          final id = viewIdOf(object);
          final view = id == null ? null : views[id];
          if (view != null && (viewId == null || id == viewId)) {
            final rect = MatrixUtils.transformRect(
              object.getTransformTo(null),
              Offset.zero & object.size,
            );
            final onScreen = rect.overlaps(Offset.zero & view.size);
            if (onScreen && !rect.isEmpty) {
              final result = HitTestResult();
              WidgetsBinding.instance.hitTestInView(result, rect.center, id!);
              final hittable = result.path.any(
                (e) => identical(e.target, object),
              );
              if (hittable || !onlyHittable) {
                nodes.add({
                  'depth': depth,
                  ...UiMatch(
                    element: element,
                    viewId: id,
                    rect: rect,
                    hittable: hittable,
                  ).toJson(),
                });
                childDepth = depth + 1;
              }
            }
          }
        }
      }
      element.visitChildren((child) => visit(child, childDepth));
    }

    root?.visitChildren((child) => visit(child, 0));
    return {'views': listViews(), 'nodes': nodes};
  }

  // --- tools ----------------------------------------------------------------

  static const Map<String, Object?> _targetProps = {
    'x': {'type': 'number', 'description': 'Logical x in the view.'},
    'y': {'type': 'number', 'description': 'Logical y in the view.'},
    'viewId': {'type': 'integer'},
    'text': {'type': 'string'},
    'tooltip': {'type': 'string'},
    'label': {'type': 'string', 'description': 'Semantics label.'},
    'identifier': {'type': 'string', 'description': 'Semantics identifier.'},
    'key': {'type': 'string', 'description': 'ValueKey<String> value.'},
    'type': {'type': 'string', 'description': 'Widget type name.'},
    'contains': {'type': 'boolean', 'description': 'Substring matching.'},
    'index': {'type': 'integer', 'description': 'Pick among matches.'},
    'fx': {'type': 'number', 'description': 'Fraction across (0.5).'},
    'fy': {'type': 'number', 'description': 'Fraction down (0.5).'},
    'ox': {
      'type': 'number',
      'description': 'Logical offset from the left edge (overrides fx).',
    },
    'oy': {
      'type': 'number',
      'description': 'Logical offset from the top edge (overrides fy).',
    },
    'waitMs': {
      'type': 'integer',
      'description': 'How long to wait for the target to appear (1500).',
    },
  };

  static const Map<String, Object?> _modifierProp = {
    'modifiers': {
      'type': 'array',
      'items': {'type': 'string'},
      'description': 'Keys held during the gesture, e.g. ["shift"].',
    },
  };

  /// The tools this driver serves.
  List<DriverTool> get tools => const [
    DriverTool(
      name: 'ui_list_views',
      description: 'List the open views (windows) with ids and sizes.',
      inputSchema: {'type': 'object', 'properties': {}},
    ),
    DriverTool(
      name: 'ui_tree',
      description:
          'Read the labeled and interactive widgets on screen as text, with '
          'rects, view ids, and whether each is hittable.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'viewId': {'type': 'integer'},
          'onlyHittable': {'type': 'boolean'},
        },
      },
    ),
    DriverTool(
      name: 'ui_find',
      description:
          'Find widgets by text, tooltip, semantics label or identifier, '
          'key, or type, across every view.',
      inputSchema: {'type': 'object', 'properties': _targetProps},
    ),
    DriverTool(
      name: 'ui_tap',
      description:
          'Click a widget or point with the synthesized mouse. count 2 '
          'double-clicks; button right opens context menus.',
      inputSchema: {
        'type': 'object',
        'properties': {
          ..._targetProps,
          ..._modifierProp,
          'button': {
            'type': 'string',
            'enum': ['primary', 'secondary', 'middle'],
          },
          'count': {'type': 'integer'},
        },
      },
    ),
    DriverTool(
      name: 'ui_long_press',
      description: 'Press and hold a widget or point.',
      inputSchema: {
        'type': 'object',
        'properties': {
          ..._targetProps,
          'holdMs': {'type': 'integer'},
        },
      },
    ),
    DriverTool(
      name: 'ui_hover',
      description: 'Move the synthesized mouse over a widget or point.',
      inputSchema: {'type': 'object', 'properties': _targetProps},
    ),
    DriverTool(
      name: 'ui_drag',
      description:
          'Drag from a widget or point to toX/toY, or by dx/dy, as a hand '
          'would (multi-step, timed).',
      inputSchema: {
        'type': 'object',
        'properties': {
          ..._targetProps,
          ..._modifierProp,
          'toX': {'type': 'number'},
          'toY': {'type': 'number'},
          'dx': {'type': 'number'},
          'dy': {'type': 'number'},
          'button': {
            'type': 'string',
            'enum': ['primary', 'secondary', 'middle'],
          },
          'steps': {'type': 'integer'},
          'durationMs': {'type': 'integer'},
        },
      },
    ),
    DriverTool(
      name: 'ui_scroll',
      description: 'Send a mouse wheel scroll of dx/dy logical pixels.',
      inputSchema: {
        'type': 'object',
        'properties': {
          ..._targetProps,
          ..._modifierProp,
          'dx': {'type': 'number'},
          'dy': {'type': 'number'},
        },
      },
    ),
    DriverTool(
      name: 'ui_pinch',
      description:
          'Send a trackpad pan/zoom/rotate gesture (scale above 1 zooms in).',
      inputSchema: {
        'type': 'object',
        'properties': {
          ..._targetProps,
          'scale': {'type': 'number'},
          'panX': {'type': 'number'},
          'panY': {'type': 'number'},
          'rotation': {'type': 'number', 'description': 'Radians.'},
        },
      },
    ),
    DriverTool(
      name: 'ui_key',
      description:
          'Press key chords such as "cmd+z", "shift+tab", "enter", "esc", '
          'in order.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'keys': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
        'required': ['keys'],
      },
    ),
    DriverTool(
      name: 'ui_type_text',
      description:
          'Type into the focused text field. replace clears it first; '
          'submit sends its input action (Enter).',
      inputSchema: {
        'type': 'object',
        'properties': {
          'text': {'type': 'string'},
          'replace': {'type': 'boolean'},
          'submit': {'type': 'boolean'},
        },
        'required': ['text'],
      },
    ),
    DriverTool(
      name: 'ui_wait_idle',
      description:
          'Force frames until animations stop or timeoutMs passes; reports '
          'whether the UI went idle.',
      inputSchema: {
        'type': 'object',
        'properties': {
          'timeoutMs': {'type': 'integer'},
        },
      },
    ),
    DriverTool(
      name: 'ui_screenshot',
      description:
          'Capture one view (window) as a PNG at physical resolution, after '
          'a fresh frame. Works while the window is hidden.',
      returnsImage: true,
      inputSchema: {
        'type': 'object',
        'properties': {
          'viewId': {'type': 'integer'},
        },
      },
    ),
  ];

  /// Runs tool [name] with [args]. Image tools return
  /// `{mimeType, width, height, base64}`.
  Future<Map<String, Object?>> call(
    String name,
    Map<String, Object?> args,
  ) async {
    if (const {
      'ui_tap',
      'ui_long_press',
      'ui_hover',
      'ui_drag',
      'ui_scroll',
      'ui_pinch',
      'ui_key',
      'ui_type_text',
    }.contains(name)) {
      await activate();
    }
    switch (name) {
      case 'ui_list_views':
        return {'views': listViews(), ...appState()};
      case 'ui_tree':
        return tree(
          viewId: _int(args, 'viewId'),
          onlyHittable: args['onlyHittable'] == true,
        );
      case 'ui_find':
        final UiQuery? query;
        try {
          query = UiQuery.fromJson(args);
        } on ArgumentError catch (e) {
          throw DriverError('${e.message}');
        }
        if (query == null) throw const DriverError('Give at least one field');
        return {
          'matches': [for (final m in findAll(query)) m.toJson()],
        };
      case 'ui_tap':
        final target = await _resolve(args);
        // Described before acting, since the action may unmount it.
        final report = _report(target);
        final count = _int(args, 'count') ?? 1;
        await _withModifiers(
          args,
          () => pointer.click(
            target.viewId,
            target.point,
            buttons: _buttons(args),
            count: count,
          ),
        );
        return report;
      case 'ui_long_press':
        final target = await _resolve(args);
        // Described before acting, since the action may unmount it.
        final report = _report(target);
        final hold = Duration(milliseconds: _int(args, 'holdMs') ?? 800);
        await pointer.click(target.viewId, target.point, hold: hold);
        return report;
      case 'ui_hover':
        final target = await _resolve(args);
        // Described before acting, since the action may unmount it.
        final report = _report(target);
        await pointer.moveTo(
          target.viewId,
          target.point,
          steps: 8,
          duration: const Duration(milliseconds: 80),
        );
        await _timing.frame();
        return report;
      case 'ui_drag':
        final target = await _resolve(args);
        // Described before acting, since the action may unmount it.
        final report = _report(target);
        final toX = _num(args, 'toX');
        final toY = _num(args, 'toY');
        final dx = _num(args, 'dx');
        final dy = _num(args, 'dy');
        final Offset to;
        if (toX != null && toY != null) {
          to = Offset(toX, toY);
        } else if (dx != null || dy != null) {
          to = target.point + Offset(dx ?? 0, dy ?? 0);
        } else {
          throw const DriverError('ui_drag needs toX and toY, or dx/dy');
        }
        await _withModifiers(
          args,
          () => pointer.drag(
            target.viewId,
            target.point,
            to,
            buttons: _buttons(args),
            steps: _int(args, 'steps') ?? 20,
            duration: Duration(milliseconds: _int(args, 'durationMs') ?? 300),
          ),
        );
        return {...report, 'toX': to.dx, 'toY': to.dy};
      case 'ui_scroll':
        final target = await _resolve(args);
        // Described before acting, since the action may unmount it.
        final report = _report(target);
        final delta = Offset(_num(args, 'dx') ?? 0, _num(args, 'dy') ?? 0);
        await _withModifiers(
          args,
          () => pointer.scroll(target.viewId, target.point, delta),
        );
        return report;
      case 'ui_pinch':
        final target = await _resolve(args);
        // Described before acting, since the action may unmount it.
        final report = _report(target);
        await pointer.panZoom(
          target.viewId,
          target.point,
          scale: _num(args, 'scale') ?? 1.0,
          pan: Offset(_num(args, 'panX') ?? 0, _num(args, 'panY') ?? 0),
          rotation: _num(args, 'rotation') ?? 0,
        );
        return report;
      case 'ui_key':
        final list = args['keys'];
        if (list is! List || list.isEmpty) {
          throw const DriverError('keys must be a non-empty list of chords');
        }
        final handled = <bool>[];
        for (final chord in list) {
          try {
            handled.add(await keys.chord('$chord'));
          } on KeySpecError catch (e) {
            throw DriverError(e.message);
          }
        }
        return {'handled': handled, 'focus': focusSummary()};
      case 'ui_type_text':
        final value = args['text'];
        if (value is! String) throw const DriverError('text must be a string');
        try {
          final result = await text.type(
            value,
            replace: args['replace'] == true,
            submit: args['submit'] == true,
          );
          return {'text': result};
        } on NoFocusedTextField catch (e) {
          throw DriverError('$e');
        }
      case 'ui_wait_idle':
        final timeout = Duration(milliseconds: _int(args, 'timeoutMs') ?? 3000);
        return (await settle(timeout: timeout)).toJson();
      case 'ui_screenshot':
        final viewId = _int(args, 'viewId') ?? defaultViewId;
        if (!renderViews().containsKey(viewId)) {
          throw DriverError('No view with id $viewId');
        }
        final shot = await captureView(viewId);
        return {
          'mimeType': 'image/png',
          'width': shot.width,
          'height': shot.height,
          'base64': base64Encode(shot.pngBytes),
        };
      default:
        throw DriverError('Unknown driver tool: $name');
    }
  }
}
