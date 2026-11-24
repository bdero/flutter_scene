part 'ot_language_table.g.dart';

/// Whether [subtag] ends at a language-subtag boundary.
bool subtagMatches(String language, String subtag) {
  var offset = 0;
  while (true) {
    final index = language.indexOf(subtag, offset);
    if (index < 0) return false;
    final end = index + subtag.length;
    if (end == language.length || !_isAlnum(language.codeUnitAt(end))) {
      return true;
    }
    offset = end;
  }
}

/// Whether a language begins with [spec] at a subtag boundary.
bool langMatches(String language, String spec) =>
    language.startsWith(spec) &&
    (language.length == spec.length || language[spec.length] == '-');

bool _isAlnum(int c) =>
    (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57);

/// The prioritized OpenType language tags for a BCP 47 language.
List<String> otTagsFromLanguage(String? language) {
  if (language == null || language.isEmpty) return const [];
  final complex = tagsFromComplexLanguage(language);
  if (complex.isNotEmpty) return complex;
  final parts = language.split('-');
  var primary = parts[0];
  if (parts.length > 1 &&
      parts[1].length == 3 &&
      parts[1].codeUnits.every((c) => c >= 97 && c <= 122)) {
    primary = parts[1];
  }
  final known = otLanguages[primary];
  if (known != null) return known;
  return primary.length == 3 ? ['${primary.toUpperCase()} '] : const [];
}
