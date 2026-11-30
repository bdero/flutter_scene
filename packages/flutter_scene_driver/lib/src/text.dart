import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'frames.dart';

/// Thrown when no text field has focus.
class NoFocusedTextField implements Exception {
  /// Creates the error.
  const NoFocusedTextField();

  @override
  String toString() => 'No text field has focus; click one first';
}

/// Types into the focused text field the way the platform's text input
/// plugin does, through the field's [TextInputClient] methods.
class TextInjector {
  /// Creates an injector.
  TextInjector({this.timing = const DriverTiming()});

  /// How the injector waits between characters.
  final DriverTiming timing;

  /// The focused field's state, or null when none has focus.
  static EditableTextState? focusedField() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return null;
    if (context is StatefulElement && context.state is EditableTextState) {
      return context.state as EditableTextState;
    }
    return context.findAncestorStateOfType<EditableTextState>();
  }

  /// Types [text] one character at a time at the field's selection,
  /// replacing its whole value first when [replace] is set, then sends the
  /// field's input action when [submit] is set. Returns the field's text.
  Future<String> type(
    String text, {
    bool replace = false,
    bool submit = false,
    Duration perCharacter = const Duration(milliseconds: 8),
  }) async {
    final field = focusedField();
    if (field == null) throw const NoFocusedTextField();
    var value = field.textEditingValue;
    if (replace) value = TextEditingValue.empty;
    if (replace) field.updateEditingValue(value);
    for (final rune in text.runes) {
      value = _insert(value, String.fromCharCode(rune));
      field.updateEditingValue(value);
      if (perCharacter > Duration.zero) await timing.delay(perCharacter);
    }
    await timing.frame();
    final result = field.textEditingValue.text;
    if (submit) {
      field.performAction(
        field.widget.textInputAction ?? _defaultAction(field),
      );
      await timing.frame();
    }
    return result;
  }

  static TextInputAction _defaultAction(EditableTextState field) =>
      field.widget.maxLines == 1
      ? TextInputAction.done
      : TextInputAction.newline;

  static TextEditingValue _insert(TextEditingValue value, String text) {
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final next = value.text.replaceRange(selection.start, selection.end, text);
    return TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }
}
