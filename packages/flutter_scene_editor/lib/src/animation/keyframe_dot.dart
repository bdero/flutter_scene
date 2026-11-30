/// The keyframe dot shared by the component inspector, the transform rows,
/// and the material section.
library;

import 'package:material_ui/material_ui.dart';
import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart'
    show Quaternion, Vector2, Vector3, Vector4;

import 'package:flutter_scene_editor/src/controller/editor_controller.dart';
import 'package:flutter_scene_editor/src/panels/animation_panel.dart';

/// The color marking an unkeyed change to an animated property.
const Color pendingAnimationEditColor = Color(0xFFFFA040);

/// The keyframe dot beside an animatable property row: hollow (no track in
/// the active clip), filled (keyed at the playhead), a ring (tracked, but no
/// key at the playhead), or orange (changed, not keyed yet). Clicking keys
/// the property's current value at the playhead.
class KeyframeDot extends StatelessWidget {
  /// Creates a dot for [property] on [nodeId].
  const KeyframeDot({
    super.key,
    required this.controller,
    required this.editing,
    required this.nodeId,
    required this.property,
    this.beforeKey,
  });

  final EditorController controller;
  final AnimationEditingState editing;
  final LocalId nodeId;
  final String property;

  /// Runs before a key is written; returning false cancels. Material keys use
  /// this to make a shared material unique first.
  final Future<bool> Function()? beforeKey;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tracked =
        animationTrackIndexFor(controller, editing, nodeId, property) != null;
    final keyed =
        tracked &&
        animationKeyedAtPlayhead(controller, editing, nodeId, property);
    final pending = controller.hasPendingAnimationEdit(nodeId, property);
    final icon = keyed || pending
        ? Icons.circle
        : tracked
        ? Icons.radio_button_checked
        : Icons.radio_button_unchecked;
    final color = pending
        ? pendingAnimationEditColor
        : keyed
        ? scheme.primary
        : tracked
        ? scheme.primary.withValues(alpha: 0.7)
        : scheme.onSurfaceVariant.withValues(alpha: 0.5);
    final blocked = animationKeyBlockedReason(controller, editing, nodeId);
    return SizedBox(
      width: 20,
      height: 22,
      child: IconButton(
        padding: EdgeInsets.zero,
        iconSize: 10,
        tooltip:
            blocked ??
            (pending
                ? 'Changed, not keyed. Click to key it; moving the playhead '
                      'discards the change.'
                : keyed
                ? 'Keyed at the playhead'
                : tracked
                ? 'Key at playhead'
                : 'Create track and key at playhead'),
        icon: Icon(
          icon,
          color: blocked == null
              ? color
              : scheme.onSurfaceVariant.withValues(alpha: 0.35),
        ),
        onPressed: () async {
          // Never fail silently: the reasons keying is refused are all
          // invisible in the inspector.
          if (blocked != null) {
            reportAnimationBlock(context, blocked);
            return;
          }
          final before = beforeKey;
          if (before != null && !await before()) return;
          if (!context.mounted) return;
          final ok = await keyAnimationPropertyAtPlayhead(
            controller,
            editing,
            nodeId,
            property,
          );
          if (!ok && context.mounted) {
            reportAnimationBlock(
              context,
              'This property\'s value cannot be keyed yet.',
            );
          }
        },
      ),
    );
  }
}

/// An animatable property row: its [KeyframeDot] beside [field], with the
/// field tinted while it shows an unkeyed change.
class KeyframedRow extends StatelessWidget {
  /// Creates the row for [dot] and [field].
  const KeyframedRow({super.key, required this.dot, required this.field});

  final KeyframeDot dot;
  final Widget field;

  @override
  Widget build(BuildContext context) {
    final pending = dot.controller.hasPendingAnimationEdit(
      dot.nodeId,
      dot.property,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        dot,
        Expanded(
          child: pending
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    color: pendingAnimationEditColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: field,
                )
              : field,
        ),
      ],
    );
  }
}

/// Surfaces why an animation edit was refused. Errors here are structural
/// (binding, read-only clips), so a snack bar beats a silent no-op.
void reportAnimationBlock(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), duration: const Duration(seconds: 6)),
  );
}

/// The live (animated) value of [property] on [nodeId] as a [PropertyValue],
/// or null when there is no live node or the shape is not representable.
PropertyValue? livePropertyValue(
  EditorController controller,
  LocalId nodeId,
  String property,
) => switch (controller.liveAnimatableValue(nodeId, property)) {
  final bool v => BoolValue(v),
  final int v => IntValue(v),
  final double v => DoubleValue(v),
  final String v => StringValue(v),
  final Vector2 v => Vec2Value(v.clone()),
  final Vector3 v => Vec3Value(v.clone()),
  final Vector4 v => Vec4Value(v.clone()),
  final Quaternion v => QuaternionValue(v.clone()),
  _ => null,
};
