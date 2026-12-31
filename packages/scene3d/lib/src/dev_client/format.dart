/// The short text commands print without `--json`.
library;

import 'dart:convert';

/// [value] as indented text, one key per line, for results with no
/// dedicated layout.
String formatValue(Object? value, {int indent = 0}) {
  final buffer = StringBuffer();
  _write(buffer, value, indent);
  return buffer.toString().trimRight();
}

bool _isScalar(Object? value) =>
    value == null || value is num || value is bool || value is String;

// Lists of scalars, such as vectors, read best on one line.
bool _isInline(Object? value) =>
    _isScalar(value) ||
    (value is List && value.length <= 8 && value.every(_isScalar)) ||
    (value is Map && value.isEmpty);

String _inline(Object? value) => switch (value) {
  final String text => text,
  final double number => _number(number),
  final List<Object?> list => '[${list.map(_inline).join(', ')}]',
  final Map<Object?, Object?> _ => '{}',
  _ => '$value',
};

String _number(double value) {
  if (value == value.roundToDouble() && value.abs() < 1e15) {
    return value.toStringAsFixed(1);
  }
  final text = value.toStringAsPrecision(6);
  if (!text.contains('.') || text.contains('e')) return text;
  return text.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
}

const String _noRate = 'not enough frames yet';

// What a null under these keys means to a reader.
const Map<String, String> _absent = {
  'framesPerSecond': _noRate,
  'medianPeriodMicros': _noRate,
  'p95PeriodMicros': _noRate,
  'renderSize': 'not drawn yet',
  'maxPixelRatio': 'none',
  'frameRateCap': 'none',
};

void _write(StringBuffer buffer, Object? value, int indent) {
  final pad = '  ' * indent;
  if (value is Map) {
    for (final entry in value.entries) {
      final child = entry.value ?? _absent[entry.key];
      if (_isInline(child)) {
        buffer.writeln('$pad${entry.key}: ${_inline(child)}');
        continue;
      }
      buffer.writeln('$pad${entry.key}:');
      _write(buffer, child, indent + 1);
    }
    return;
  }
  if (value is List) {
    for (final item in value) {
      if (_isInline(item)) {
        buffer.writeln('$pad- ${_inline(item)}');
        continue;
      }
      final nested = StringBuffer();
      _write(nested, item, indent + 1);
      final text = nested.toString();
      // The first key of an object shares the line of its dash.
      buffer.write('$pad- ${text.substring(pad.length + 2)}');
    }
    return;
  }
  buffer.writeln('$pad${_inline(value)}');
}

/// The `info` text, the versions and one line per method.
String formatHello(Map<String, Object?> hello) {
  final buffer = StringBuffer()
    ..writeln('protocol: ${hello['protocol']}')
    ..writeln('engine: ${hello['engine'] ?? hello['version']}')
    ..writeln('host: ${hello['host']}');
  final methods = hello['methods'];
  if (methods is! List) return buffer.toString().trimRight();
  buffer.writeln('methods:');
  buffer.write(formatDescriptors(methods));
  return buffer.toString().trimRight();
}

/// One block per method or command descriptor, its name, summary and
/// arguments.
String formatDescriptors(List<Object?> descriptors) {
  final buffer = StringBuffer();
  for (final descriptor in descriptors) {
    if (descriptor is! Map) continue;
    final summary = '${descriptor['summary'] ?? ''}';
    buffer.writeln(
      summary.isEmpty
          ? '  ${descriptor['name']}'
          : '  ${descriptor['name']}  $summary',
    );
    final args = descriptor['args'];
    if (args is! List) continue;
    for (final arg in args) {
      if (arg is! Map) continue;
      final required = arg['required'] == true ? ', required' : '';
      final argSummary = '${arg['summary'] ?? ''}';
      buffer.writeln(
        '    ${arg['name']} (${arg['type']}$required)'
        '${argSummary.isEmpty ? '' : '  $argSummary'}',
      );
    }
  }
  return buffer.toString();
}

/// The `status` text, one block per instance.
String formatStatus(Map<String, Object?> status) {
  final instances = (status['instances'] as List?) ?? const [];
  final uri = status['uri'];
  final buffer = StringBuffer();
  if (uri != null) {
    buffer.writeln('$uri');
    buffer.writeln('  ${_serviceLine(status['service'])}');
    return buffer.toString().trimRight();
  }
  if (instances.isEmpty) return 'No running instances.';
  for (final entry in instances) {
    if (entry is! Map) continue;
    buffer.writeln(
      '${entry['name']}  ${entry['state']}  device ${entry['device'] ?? '?'}'
      '  id ${entry['id']}',
    );
    if (entry['wsUri'] != null) buffer.writeln('  ${entry['wsUri']}');
    buffer.writeln('  ${_serviceLine(entry['service'])}');
  }
  return buffer.toString().trimRight();
}

String _serviceLine(Object? service) {
  if (service is! Map) return 'service: unknown';
  if (service['available'] != true) {
    return 'service: not answering (${service['message'] ?? service['code']})';
  }
  return 'service: protocol ${service['protocol']}, engine '
      '${service['engine']}, ${service['methods']} methods, '
      '${service['host'] == true ? 'view mounted' : 'no view mounted'}'
      '${service['compatible'] == false ? ', a protocol this tool does not speak' : ''}';
}

/// The `snapshot` text, where the image went and whether it settled.
String formatSnapshot(Map<String, Object?> info) {
  final buffer = StringBuffer();
  final path = info['path'];
  if (path != null) buffer.writeln('$path');
  buffer.write('${info['width']}x${info['height']}');
  final ratio = info['pixelRatio'];
  if (ratio != null) buffer.write(' at ${_inline(ratio)}x');
  if (info['settled'] == false) {
    final pending = info['pending'];
    buffer.write(
      ', not settled'
      '${pending is List && pending.isNotEmpty ? ' (pending ${pending.join(', ')})' : ''}',
    );
  } else {
    buffer.write(', settled');
  }
  buffer.writeln();
  final annotations = info['annotations'];
  if (annotations is List && annotations.isNotEmpty) {
    for (final annotation in annotations) {
      if (annotation is! Map) continue;
      final name = '${annotation['name'] ?? ''}';
      buffer.writeln(
        '  #${annotation['id']}${name.isEmpty ? '' : ' $name'} '
        '${_inline(annotation['box'])}',
      );
    }
  }
  return buffer.toString().trimRight();
}

/// The `diff` text.
String formatDiff(Map<String, Object?> diff) {
  final percent = ((diff['changed'] as num) * 100).toStringAsFixed(3);
  final buffer = StringBuffer();
  if (diff['changedPixels'] == 0) {
    buffer.writeln('The images match.');
  } else {
    buffer.writeln(
      '$percent% of pixels changed (${diff['changedPixels']} of '
      '${diff['totalPixels']}), inside ${_inline(diff['box'])}.',
    );
  }
  if (diff['out'] != null) buffer.writeln('${diff['out']}');
  if (diff['pass'] == false) {
    buffer.writeln('Over the threshold of ${_inline(diff['threshold'])}.');
  }
  return buffer.toString().trimRight();
}

/// A result as text. A `text` field wins, since the app wrote it to be read.
String formatResult(Map<String, Object?> result) {
  final text = result['text'];
  if (text is String) return text;
  if (result.isEmpty) return 'ok';
  return formatValue(result);
}

/// A result as the one JSON document `--json` prints.
String encodeJson(Object? value) => jsonEncode(value);
