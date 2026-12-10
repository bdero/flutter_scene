/// The calls an app makes to a package's annotated functions, as plain data.
///
/// Kept apart from the reader that fills it from a link hook's usage report,
/// so what plans from it runs anywhere.
library;

/// Stands for an argument whose value the compiler could not reduce to a
/// constant, in [RecordedCall.positional] and [RecordedCall.named].
const Object notConstant = _NotConstant();

final class _NotConstant {
  const _NotConstant();

  @override
  String toString() => 'notConstant';
}

/// One reachable call to an annotated static method or top-level function.
final class RecordedCall {
  RecordedCall({
    required this.library,
    required this.scope,
    required this.name,
    required this.positional,
    required this.named,
  });

  /// The URI of the library that declares the function.
  final String library;

  /// The class or extension that declares the function, or null for a
  /// top-level one.
  final String? scope;

  final String name;

  /// Each argument as a [String], [num], [bool], null, a [List] of those (a
  /// constant list or set), or [notConstant].
  final List<Object?> positional;
  final Map<String, Object?> named;

  /// The positional argument at [index] when it is a constant string.
  String? stringAt(int index) => index < positional.length
      ? switch (positional[index]) {
          final String value => value,
          _ => null,
        }
      : null;

  /// The named argument [key] as strings when it is a constant list or set
  /// of them, or its [fallback] when the call left it out. Null when it is
  /// not constant or holds anything else.
  List<String>? stringsNamed(String key, {List<String>? fallback}) {
    if (!named.containsKey(key)) return fallback;
    final value = named[key];
    if (value is! List) return null;
    final strings = <String>[];
    for (final element in value) {
      if (element is! String) return null;
      strings.add(element);
    }
    return strings;
  }

  @override
  String toString() =>
      '${scope == null ? '' : '$scope.'}$name(${[...positional, for (final e in named.entries) '${e.key}: ${e.value}'].join(', ')})';
}
