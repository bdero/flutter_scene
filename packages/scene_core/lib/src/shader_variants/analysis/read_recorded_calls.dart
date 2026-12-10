/// Reads the calls an app makes to a package's annotated functions out of the
/// usage report a link hook receives.
library;

import 'package:record_use/record_use.dart';

import 'recorded_calls.dart';

/// The calls in a usage report, or none when a build made no report (an app
/// with no annotated call at all, on the web).
List<RecordedCall> readRecordedCalls(Recordings? recordings) {
  if (recordings == null) return const [];
  final calls = <RecordedCall>[];
  recordings.calls.forEach((definition, references) {
    final parent = definition.parent;
    for (final reference in references) {
      if (reference is! CallWithArguments) {
        // A tear-off can be called with anything.
        calls.add(
          RecordedCall(
            library: definition.library.uri,
            scope: parent is Definition ? (parent as Definition).name : null,
            name: definition.name,
            positional: const [notConstant],
            named: const {'': notConstant},
          ),
        );
        continue;
      }
      calls.add(
        RecordedCall(
          library: definition.library.uri,
          scope: parent is Definition ? (parent as Definition).name : null,
          name: definition.name,
          positional: [
            for (final argument in reference.positionalArguments)
              _value(argument),
          ],
          named: {
            for (final MapEntry(:key, :value)
                in reference.namedArguments.entries)
              key: _value(value),
          },
        ),
      );
    }
  });
  return calls;
}

Object? _value(MaybeConstant constant) => switch (constant) {
  StringConstant(:final value) => value,
  IntConstant(:final value) => value,
  DoubleConstant(:final value) => value,
  BoolConstant(:final value) => value,
  NullConstant() => null,
  ListConstant(:final value) => [for (final element in value) _value(element)],
  SetConstant(:final value) => [for (final element in value) _value(element)],
  _ => notConstant,
};
