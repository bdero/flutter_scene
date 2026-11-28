import 'package:material_ui/material_ui.dart';
import 'package:vector_math/vector_math.dart';

/// Maps the demos' top-down view to the scene.
///
/// The listener sits at the center of the view, facing up the screen. The
/// scene is right-handed with -Z forward, so up the screen is -Z, right is
/// +X and down is +Z. Everything stays on the ground (y = 0).
final class FieldGeometry {
  /// Creates the mapping for a view of [size].
  const FieldGeometry(this.size);

  /// The size of the view, in logical pixels.
  final Size size;

  /// Logical pixels per meter. One scene unit is one meter.
  static const double pixelsPerMeter = 20;

  /// The listener's position on screen.
  Offset get center => size.center(Offset.zero);

  /// The scene position under [point].
  Vector3 toScene(Offset point) => Vector3(
    (point.dx - center.dx) / pixelsPerMeter,
    0,
    (point.dy - center.dy) / pixelsPerMeter,
  );

  /// The screen point of the scene [position].
  Offset toScreen(Vector3 position) =>
      center + Offset(position.x * pixelsPerMeter, position.z * pixelsPerMeter);
}

/// The top-down view the spatial demos draw on: rings every 5 m around the
/// listener, the listener itself in the center, and [children] on top.
class AudioField extends StatelessWidget {
  /// Creates a field whose [builder] returns the widgets placed on it.
  const AudioField({required this.builder, super.key});

  /// Builds the widgets on the field, positioned with the [FieldGeometry].
  final List<Widget> Function(FieldGeometry geometry) builder;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final geometry = FieldGeometry(constraints.biggest);
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _RingsPainter(geometry, colors.outlineVariant),
              ),
            ),
            FieldIcon(
              geometry: geometry,
              position: Vector3.zero(),
              icon: Icons.navigation,
              label: 'Listener',
            ),
            ...builder(geometry),
          ],
        );
      },
    );
  }
}

class _RingsPainter extends CustomPainter {
  const _RingsPainter(this.geometry, this.color);

  final FieldGeometry geometry;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke;
    final farthest = size.longestSide / FieldGeometry.pixelsPerMeter;
    for (var meters = 5.0; meters < farthest; meters += 5) {
      canvas.drawCircle(
        geometry.center,
        meters * FieldGeometry.pixelsPerMeter,
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_RingsPainter oldDelegate) =>
      oldDelegate.geometry.size != geometry.size || oldDelegate.color != color;
}

/// An icon centered on a scene [position], with an optional [label] below.
class FieldIcon extends StatelessWidget {
  /// Creates an icon at [position].
  const FieldIcon({
    required this.geometry,
    required this.position,
    required this.icon,
    this.label,
    this.color,
    this.size = 32,
    super.key,
  });

  /// The view the icon is placed in.
  final FieldGeometry geometry;

  /// Where the icon is, in the scene.
  final Vector3 position;

  /// The icon to show.
  final IconData icon;

  /// Text under the icon, or null.
  final String? label;

  /// The icon color, or null for the theme's.
  final Color? color;

  /// The icon size, in logical pixels.
  final double size;

  @override
  Widget build(BuildContext context) {
    final point = geometry.toScreen(position);
    return Positioned(
      left: point.dx - 50,
      top: point.dy - size / 2,
      width: 100,
      child: IgnorePointer(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: size, color: color),
            if (label case final label?)
              Text(label, style: Theme.of(context).textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}

/// A circle of [radius] meters around [position], for attenuation ranges.
class FieldCircle extends StatelessWidget {
  /// Creates the circle.
  const FieldCircle({
    required this.geometry,
    required this.position,
    required this.radius,
    required this.color,
    super.key,
  });

  /// The view the circle is drawn in.
  final FieldGeometry geometry;

  /// The center, in the scene.
  final Vector3 position;

  /// The radius, in meters.
  final double radius;

  /// The stroke color.
  final Color color;

  @override
  Widget build(BuildContext context) {
    final point = geometry.toScreen(position);
    final pixels = radius * FieldGeometry.pixelsPerMeter;
    return Positioned(
      left: point.dx - pixels,
      top: point.dy - pixels,
      width: pixels * 2,
      height: pixels * 2,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color),
          ),
        ),
      ),
    );
  }
}

/// The layout every demo uses: its main area, a [hint] at the bottom left
/// and a collapsible [SettingsPanel] at the bottom right.
class DemoLayout extends StatelessWidget {
  /// Creates the layout.
  const DemoLayout({
    required this.body,
    required this.hint,
    required this.settings,
    super.key,
  });

  /// The demo's main area, filling the screen.
  final Widget body;

  /// What to do, in a few words.
  final String hint;

  /// The controls of the demo's parameters.
  final List<Widget> settings;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: body),
        Positioned(
          left: 16,
          bottom: 16,
          child: Text(hint, style: Theme.of(context).textTheme.bodyMedium),
        ),
        Positioned(
          right: 16,
          bottom: 16,
          child: SettingsPanel(children: settings),
        ),
      ],
    );
  }
}

/// A panel of settings that collapses into a button.
class SettingsPanel extends StatefulWidget {
  /// Creates a panel showing [children] when expanded.
  const SettingsPanel({required this.children, super.key});

  /// The settings controls.
  final List<Widget> children;

  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    if (!_expanded) {
      return Card(
        child: IconButton(
          icon: const Icon(Icons.tune),
          tooltip: 'Settings',
          onPressed: () => setState(() => _expanded = true),
        ),
      );
    }
    final maxHeight = MediaQuery.sizeOf(context).height - 120;
    return Card(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 320, maxHeight: maxHeight),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              title: const Text('Settings'),
              trailing: IconButton(
                icon: const Icon(Icons.close),
                tooltip: 'Hide settings',
                onPressed: () => setState(() => _expanded = false),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: widget.children,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A slider with its label and current value above it.
class LabeledSlider extends StatelessWidget {
  /// Creates the slider.
  const LabeledSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.unit = '',
    this.fractionDigits = 1,
    super.key,
  });

  /// What the slider sets.
  final String label;

  /// The current value.
  final double value;

  /// The smallest value.
  final double min;

  /// The largest value.
  final double max;

  /// Called with the new value.
  final ValueChanged<double> onChanged;

  /// Shown after the value, such as `m`.
  final String unit;

  /// Decimals shown in the value.
  final int fractionDigits;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('$label: ${value.toStringAsFixed(fractionDigits)} $unit'),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
