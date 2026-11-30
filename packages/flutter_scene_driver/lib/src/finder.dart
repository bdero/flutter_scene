import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// What to look for in the live widget tree. Every set field must match.
class UiQuery {
  /// Creates a query.
  const UiQuery({
    this.text,
    this.tooltip,
    this.label,
    this.identifier,
    this.key,
    this.type,
    this.contains = false,
    this.viewId,
  });

  /// Reads a query from tool arguments, or null when none of its fields are
  /// present.
  static UiQuery? fromJson(Map<String, Object?> json) {
    String? str(String name) {
      final value = json[name];
      if (value == null) return null;
      if (value is! String) throw ArgumentError('$name must be a string');
      return value;
    }

    final query = UiQuery(
      text: str('text'),
      tooltip: str('tooltip'),
      label: str('label'),
      identifier: str('identifier'),
      key: str('key'),
      type: str('type'),
      contains: json['contains'] == true,
      viewId: (json['viewId'] as num?)?.toInt(),
    );
    return query.isEmpty ? null : query;
  }

  /// Visible text of a [Text], [RichText], or [EditableText].
  final String? text;

  /// A tooltip message ([RawTooltip.semanticsTooltip]).
  final String? tooltip;

  /// A [Semantics] label.
  final String? label;

  /// A [Semantics] identifier, the stable handle for scripted UI.
  final String? identifier;

  /// The value of a `ValueKey<String>`.
  final String? key;

  /// The widget's runtime type name.
  final String? type;

  /// Whether string fields match by substring rather than exactly.
  final bool contains;

  /// Restricts the search to one view.
  final int? viewId;

  /// Whether no matching field is set.
  bool get isEmpty =>
      text == null &&
      tooltip == null &&
      label == null &&
      identifier == null &&
      key == null &&
      type == null;

  bool _str(String? want, String? have) {
    if (want == null) return true;
    if (have == null) return false;
    return contains ? have.contains(want) : have == want;
  }

  bool _matches(Widget widget) {
    if (type != null && widget.runtimeType.toString() != type) return false;
    if (text != null && !_str(text, widgetText(widget))) return false;
    if (tooltip != null &&
        !(widget is RawTooltip && _str(tooltip, widget.semanticsTooltip))) {
      return false;
    }
    if (label != null &&
        !(widget is Semantics && _str(label, widget.properties.label))) {
      return false;
    }
    if (identifier != null &&
        !(widget is Semantics &&
            _str(identifier, widget.properties.identifier))) {
      return false;
    }
    if (key != null) {
      final k = widget.key;
      if (!(k is ValueKey<String> && _str(key, k.value))) return false;
    }
    return true;
  }

  @override
  String toString() => [
    if (text != null) 'text "$text"',
    if (tooltip != null) 'tooltip "$tooltip"',
    if (label != null) 'label "$label"',
    if (identifier != null) 'identifier "$identifier"',
    if (key != null) 'key "$key"',
    if (type != null) 'type $type',
    if (viewId != null) 'in view $viewId',
  ].join(', ');
}

/// The text a widget shows, for text-bearing widgets.
String? widgetText(Widget widget) => switch (widget) {
  Text(:final data?) => data,
  Text(:final textSpan?) => textSpan.toPlainText(),
  RichText(:final text) => text.toPlainText(),
  EditableText(:final controller) => controller.text,
  _ => null,
};

/// One widget a [UiQuery] matched.
class UiMatch {
  /// Creates a match.
  const UiMatch({
    required this.element,
    required this.viewId,
    required this.rect,
    required this.hittable,
  });

  /// The matched element.
  final Element element;

  /// The view it renders in.
  final int viewId;

  /// Its bounds in the view, in logical pixels.
  final Rect rect;

  /// Whether a press at its center lands on it rather than something
  /// covering it.
  final bool hittable;

  /// The point at fractional position ([fx], [fy]) of [rect].
  Offset pointAt([double fx = 0.5, double fy = 0.5]) =>
      Offset(rect.left + rect.width * fx, rect.top + rect.height * fy);

  /// A JSON-shaped summary.
  Map<String, Object?> toJson() {
    final widget = element.widget;
    return {
      'type': widget.runtimeType.toString(),
      'text': ?widgetText(widget),
      if (widget is RawTooltip) 'tooltip': ?widget.semanticsTooltip,
      if (widget is Semantics) ...{
        'label': ?widget.properties.label,
        'identifier': ?widget.properties.identifier,
      },
      if (widget.key case ValueKey<String>(:final value)) 'key': value,
      'viewId': viewId,
      'rect': rectJson(rect),
      'hittable': hittable,
    };
  }
}

/// A rect as `{x, y, width, height}`, rounded to a tenth of a pixel.
Map<String, Object?> rectJson(Rect rect) {
  double r(double v) => (v * 10).roundToDouble() / 10;
  return {
    'x': r(rect.left),
    'y': r(rect.top),
    'width': r(rect.width),
    'height': r(rect.height),
  };
}

/// The view [object] renders into, or null when it is detached.
int? viewIdOf(RenderObject object) {
  RenderObject node = object;
  while (node.parent != null) {
    node = node.parent!;
  }
  return node is RenderView ? node.flutterView.viewId : null;
}

/// Finds every mounted, laid-out widget matching [query] across all views.
List<UiMatch> findAll(UiQuery query) {
  final root = WidgetsBinding.instance.rootElement;
  if (root == null) return const [];
  final matches = <UiMatch>[];
  // A Text builds a RichText over the same paragraph; report it once.
  final seen = <RenderObject>{};
  void visit(Element element) {
    if (query._matches(element.widget)) {
      final match = _matchFor(element);
      if (match != null &&
          (query.viewId == null || match.viewId == query.viewId) &&
          seen.add(match.element.findRenderObject()!)) {
        matches.add(match);
      }
    }
    element.visitChildren(visit);
  }

  root.visitChildren(visit);
  return matches;
}

UiMatch? _matchFor(Element element) {
  final object = element.findRenderObject();
  if (object is! RenderBox || !object.attached || !object.hasSize) {
    return null;
  }
  final viewId = viewIdOf(object);
  if (viewId == null) return null;
  final rect = MatrixUtils.transformRect(
    object.getTransformTo(null),
    Offset.zero & object.size,
  );
  if (rect.isEmpty) return null;
  return UiMatch(
    element: element,
    viewId: viewId,
    rect: rect,
    hittable: _hits(object, viewId, rect.center),
  );
}

bool _hits(RenderBox target, int viewId, Offset position) {
  final result = HitTestResult();
  WidgetsBinding.instance.hitTestInView(result, position, viewId);
  for (final entry in result.path) {
    if (identical(entry.target, target)) return true;
  }
  return false;
}
