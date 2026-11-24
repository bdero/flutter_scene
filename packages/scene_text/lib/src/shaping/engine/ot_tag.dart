import 'ot_language.dart';
export 'ot_language.dart' show otTagsFromLanguage;

/// The legacy OpenType script tag.
String oldTagFromScript(String? script) =>
    script == null ? 'DFLT' : oldScriptTags[script] ?? script.toLowerCase();

/// The version-two OpenType script tag, or the default tag.
String newTagFromScript(String? script) => newScriptTags[script] ?? 'DFLT';

/// Prioritized OpenType script tags for an ISO 15924 script code.
List<String> allTagsFromScript(String? script) {
  final old = oldTagFromScript(script), newer = newTagFromScript(script);
  return [
    if (newer != 'DFLT' && newer != 'mym2') '${newer.substring(0, 3)}3',
    if (newer != 'DFLT') newer,
    if (old != 'DFLT') old,
  ];
}

/// Prioritized OpenType script tags for an ISO 15924 script code.
List<String> otTagsFromScript(String? script) => allTagsFromScript(script);

String? _privateTag(String language, String prefix, bool upper) {
  final marker = language.indexOf(prefix);
  if (marker < 0) return null;
  var start = marker + prefix.length;
  String tag;
  if (start < language.length && language[start] == '-') {
    start++;
    if (start + 8 > language.length) return null;
    final bytes = <int>[];
    for (var i = 0; i < 8; i += 2) {
      final value = int.tryParse(
        language.substring(start + i, start + i + 2),
        radix: 16,
      );
      if (value == null) return null;
      bytes.add(value);
    }
    tag = String.fromCharCodes(bytes);
  } else {
    var end = start;
    while (end < language.length &&
        end - start < 4 &&
        RegExp(r'[a-z0-9]').hasMatch(language[end])) {
      end++;
    }
    if (start == end) return null;
    tag = language.substring(start, end).padRight(4);
    tag = upper ? tag.toUpperCase() : tag.toLowerCase();
  }
  if (tag.toUpperCase() == 'DFLT') {
    tag = String.fromCharCodes(tag.codeUnits.map((c) => c ^ 0x20));
  }
  return tag;
}

/// Selects script and language tags, honoring private-use overrides.
(List<String>, List<String>) otTagsFromScriptAndLanguage(
  String? script,
  String? language,
) {
  String? privateScript, privateLanguage;
  var prefix = language;
  if (language != null) {
    var extension = language.indexOf('-x-');
    if (language.startsWith('x-')) extension = 0;
    if (extension >= 0) {
      final privateUse = extension == 0
          ? '-$language'
          : language.substring(extension);
      privateScript = _privateTag(privateUse, '-hbsc', false);
      privateLanguage = _privateTag(privateUse, '-hbot', true);
      if (extension != 0) prefix = language.substring(0, extension);
    }
    if (prefix != null) {
      final extensionMarker = RegExp(r'-[a-z0-9]-').firstMatch(prefix);
      if (extensionMarker != null) {
        prefix = prefix.substring(0, extensionMarker.start);
      }
    }
  }
  return (
    privateScript == null ? allTagsFromScript(script) : [privateScript],
    privateLanguage == null ? otTagsFromLanguage(prefix) : [privateLanguage],
  );
}

/// Selects script and language tags, honoring private-use overrides.
(List<String>, List<String>) newOTTagsFromScriptAndLanguage(
  String? script,
  String? language,
) => otTagsFromScriptAndLanguage(script, language);
