import 'package:jaspr/dom.dart' show Position, Styles, div;
import 'package:jaspr/jaspr.dart';

/// The markup of a `SceneView`, which the server and the browser must write
/// the same way for hydration to match.
class SceneViewElement extends StatelessComponent {
  const SceneViewElement({
    this.canvasKey,
    this.label,
    this.id,
    this.classes,
    this.styles,
    this.attributes,
    this.takesInput = false,
    this.overlay,
    this.children = const [],
    super.key,
  });

  final Key? canvasKey;
  final String? label;
  final String? id;
  final String? classes;
  final Styles? styles;
  final Map<String, String>? attributes;

  /// Whether a camera controller takes the canvas's input. The canvas then
  /// keeps touches from scrolling the page, and can hold focus for keys.
  final bool takesInput;

  /// What is centered over the canvas, the loading or error state.
  final Component? overlay;

  /// What else shares the box with the canvas. Scene components write no
  /// markup, and an anchor writes one positioned element.
  final List<Component> children;

  @override
  Component build(BuildContext context) {
    return div(
      id: id,
      classes: classes,
      styles: Styles.combine([
        // Anchors and the overlay are placed against this box.
        const Styles(position: Position.relative()),
        ?styles,
      ]),
      attributes: attributes,
      [
        Component.element(
          key: canvasKey,
          tag: 'canvas',
          styles: Styles(
            raw: {
              'display': 'block',
              'width': '100%',
              'height': '100%',
              if (takesInput) 'touch-action': 'none',
            },
          ),
          attributes: {
            if (label case final label?) ...{
              'role': 'img',
              'aria-label': label,
            },
            if (takesInput) 'tabindex': '0',
          },
        ),
        ...children,
        if (overlay case final overlay?)
          div(
            styles: const Styles(
              raw: {
                'position': 'absolute',
                'inset': '0',
                'display': 'flex',
                'align-items': 'center',
                'justify-content': 'center',
              },
            ),
            [overlay],
          ),
      ],
    );
  }
}
