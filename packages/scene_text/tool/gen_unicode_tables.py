"""Generate Unicode 18.0.0 tables from the Unicode Character Database.

Run from any directory with Python 3. The source files are fetched once from
https://www.unicode.org/Public/18.0.0/ucd/ into tool/ucd/ (not committed) and
checked against tool/ucd/SHA256SUMS, so regeneration is reproducible.
"""

import argparse
from array import array
import base64
import hashlib
import urllib.request
from pathlib import Path
import re
import struct


VERSION = "18.0.0"
LIMIT = 0x110000
HERE = Path(__file__).resolve().parent
UCD = HERE / "ucd"
OUTPUT = HERE.parent / "lib/src/unicode/unicode_tables.g.dart"

# Method, enum, alias key, source, default alias.
PROPERTIES = (
    ("generalCategory", "GeneralCategory", "gc", "UnicodeData.txt", "Cn"),
    ("script", "UnicodeScript", "sc", "Scripts.txt", "Zzzz"),
    ("lineBreak", "LineBreakClass", "lb", "extracted/DerivedLineBreak.txt", "XX"),
    ("graphemeBreak", "GraphemeBreak", "GCB", "auxiliary/GraphemeBreakProperty.txt", "XX"),
    ("wordBreak", "WordBreak", "WB", "auxiliary/WordBreakProperty.txt", "XX"),
    ("sentenceBreak", "SentenceBreak", "SB", "auxiliary/SentenceBreakProperty.txt", "XX"),
    ("bidiClass", "BidiClass", "bc", "extracted/DerivedBidiClass.txt", "L"),
    ("eastAsianWidth", "EastAsianWidth", "ea", "EastAsianWidth.txt", "N"),
    ("indicConjunctBreak", "IndicConjunctBreak", "InCB", "DerivedCoreProperties.txt", "None"),
    ("indicSyllabicCategory", "IndicSyllabicCategory", "InSC", "IndicSyllabicCategory.txt", "Other"),
    ("indicPositionalCategory", "IndicPositionalCategory", "InPC", "IndicPositionalCategory.txt", "NA"),
    ("verticalOrientation", "VerticalOrientation", "vo", "VerticalOrientation.txt", "R"),
    ("joiningType", "JoiningType", "jt", "ArabicShaping.txt", "U"),
    ("joiningGroup", "JoiningGroup", "jg", "ArabicShaping.txt", "No_Joining_Group"),
)
EMOJI = (
    ("isEmoji", "Emoji"),
    ("isEmojiPresentation", "Emoji_Presentation"),
    ("isEmojiModifier", "Emoji_Modifier"),
    ("isEmojiModifierBase", "Emoji_Modifier_Base"),
    ("isEmojiComponent", "Emoji_Component"),
    ("isExtendedPictographic", "Extended_Pictographic"),
)


def camel_case(value):
    words = [word.lower() if word.isupper() else word for word in value.split("_")]
    words[0] = re.sub(r"^[A-Z]+(?=[A-Z][a-z])", lambda match: match[0].lower(), words[0])
    return words[0][0].lower() + words[0][1:] + "".join(
        word[0].upper() + word[1:] for word in words[1:]
    )


def read(name):
    text = (UCD / name).read_text(encoding="utf-8")
    if name != "UnicodeData.txt" and VERSION not in text[:1000]:
        raise ValueError(f"{name} does not identify Unicode {VERSION}")
    return text


def records(text, missing=False):
    for line in text.splitlines():
        if missing:
            match = re.match(r"\s*#\s*@missing:\s*(.*)", line)
            if match is None:
                continue
            line = match[1]
        line = line.split("#", 1)[0].strip()
        if line:
            yield [field.strip() for field in line.split(";")]


def bounds(value):
    pieces = value.split("..")
    start, end = int(pieces[0], 16), int(pieces[-1], 16)
    if not 0 <= start <= end < LIMIT:
        raise ValueError(f"Invalid code point range {value}")
    return start, end


def fill(values, start, end, value):
    values[start:end + 1] = array(values.typecode, [value]) * (end - start + 1)


def aliases():
    maps, names = {}, {}
    for row in records(read("PropertyValueAliases.txt")):
        key, short, long = row[:3]
        if key not in {prop[2] for prop in PROPERTIES}:
            continue
        # General category groups are not values of individual code points.
        if key == "gc" and (len(short) != 2 or short == "LC"):
            continue
        values = names.setdefault(key, [])
        index = len(values)
        values.append(long)
        mapping = maps.setdefault(key, {})
        for alias in row[1:]:
            mapping[alias] = index
    for values in names.values():
        identifiers = [camel_case(value) for value in values]
        if len(identifiers) != len(set(identifiers)):
            raise ValueError("Property value names collide")
    return maps, names


def header_defaults(values, text, mapping):
    # EastAsianWidth documents additional defaults in prose. Line_Break reads
    # them as @missing lines from DerivedLineBreak.txt, since LineBreak.txt's
    # prose lags the data.
    default = None
    for line in text.splitlines():
        if not line.startswith("#"):
            continue
        match = re.search(r'default to "([A-Za-z0-9_]+)"', line)
        if match:
            default = mapping[match[1]]
        if default is not None:
            for start, end in re.findall(r"U\+([0-9A-F]+)\.\.U\+([0-9A-F]+)", line):
                lo, hi = bounds(f"{start}..{end}")
                fill(values, lo, hi, default)


def property_values(prop, mapping):
    method, _, key, filename, default = prop
    values = array("H", [mapping[default]]) * LIMIT
    text = read(filename)
    if key == "gc":
        for row in records(read("PropertyValueAliases.txt"), missing=True):
            if len(row) == 3 and row[1] == "General_Category":
                fill(values, *bounds(row[0]), mapping[row[2]])
        first = None
        for row in records(text):
            cp = int(row[0], 16)
            category = mapping[row[2]]
            if row[1].endswith(", First>"):
                if first is not None:
                    raise ValueError("Nested UnicodeData range")
                first = (cp, category, row[1].removesuffix(", First>"))
            elif row[1].endswith(", Last>"):
                if first is None or first[1:] != (category, row[1].removesuffix(", Last>")):
                    raise ValueError("Mismatched UnicodeData range")
                fill(values, first[0], cp, category)
                first = None
            else:
                if first is not None:
                    raise ValueError("Unclosed UnicodeData range")
                values[cp] = category
        if first is not None:
            raise ValueError("Unclosed UnicodeData range")
        return values
    for row in records(text, missing=True):
        if key == "InCB" and row[1] != key:
            continue
        fill(values, *bounds(row[0]), mapping[row[-1]])
    if method == "eastAsianWidth":
        header_defaults(values, text, mapping)
    for row in records(text):
        if key == "InCB" and row[1] != key:
            continue
        fill(values, *bounds(row[0]), mapping[row[-1]])
    return values


def script_extensions(scripts, mapping, names):
    sets = [(index,) for index in range(len(names))]
    indices = {value: index for index, value in enumerate(sets)}
    values = array("H", scripts)
    text = read("ScriptExtensions.txt")
    for missing in (True, False):
        for row in records(text, missing=missing):
            start, end = bounds(row[0])
            if row[1] == "<script>":
                values[start:end + 1] = scripts[start:end + 1]
                continue
            value = tuple(sorted(
                {mapping[alias] for alias in row[1].split()},
                key=lambda index: camel_case(names[index]),
            ))
            if value not in indices:
                indices[value] = len(sets)
                sets.append(value)
            fill(values, start, end, indices[value])
    return values, sets


def joining_values(prop, mapping, categories, category_aliases):
    _, _, key, filename, default = prop
    values = array("H", [mapping[default]]) * LIMIT
    text = read(filename)
    property_name = "Joining_Type" if key == "jt" else "Joining_Group"
    # ArabicShaping uses uppercase words separated by spaces for groups.
    normalized = {alias.replace("_", " ").upper(): value
                  for alias, value in mapping.items()}
    for row in records(text, missing=True):
        if len(row) != 3 or row[1] not in (key, property_name):
            raise ValueError(f"Unexpected ArabicShaping default {row}")
        fill(values, *bounds(row[0]), normalized[row[2].replace("_", " ").upper()])
    if key == "jt":
        transparent = {category_aliases[name] for name in ("Mn", "Me", "Cf")}
        for cp, category in enumerate(categories):
            if category in transparent:
                values[cp] = mapping["T"]
    for row in records(text):
        alias = row[2 if key == "jt" else 3].replace("_", " ").upper()
        fill(values, *bounds(row[0]), normalized[alias])
    return values


def normalization_values():
    classes = array("H", [0]) * LIMIT
    decompositions = {}
    first = None
    for row in records(read("UnicodeData.txt")):
        cp, combining = int(row[0], 16), int(row[3])
        if row[1].endswith(", First>"):
            if first is not None:
                raise ValueError("Nested UnicodeData combining class range")
            first = (cp, combining, row[1].removesuffix(", First>"))
        elif row[1].endswith(", Last>"):
            if first is None or first[1:] != (combining, row[1].removesuffix(", Last>")):
                raise ValueError("Mismatched UnicodeData combining class range")
            fill(classes, first[0], cp, combining)
            first = None
        else:
            if first is not None:
                raise ValueError("Unclosed UnicodeData combining class range")
            classes[cp] = combining
        if row[5] and not row[5].startswith("<"):
            parts = tuple(int(value, 16) for value in row[5].split())
            if len(parts) not in (1, 2) or any(not 0 < value < LIMIT for value in parts):
                raise ValueError(f"Invalid canonical decomposition for U+{cp:04X}")
            decompositions[cp] = parts
    if first is not None:
        raise ValueError("Unclosed UnicodeData combining class range")

    excluded = set()
    for row in records(read("CompositionExclusions.txt")):
        start, end = bounds(row[0])
        excluded.update(range(start, end + 1))
    # Unicode 18.0, section 3.11, Full Composition Exclusion.
    excluded.update(cp for cp, parts in decompositions.items()
                    if len(parts) == 1 or classes[cp] != 0 or classes[parts[0]] != 0)
    compositions = {}
    indices = array("H", [0]) * LIMIT
    pairs = [(0, 0)]
    pair_indices = {pairs[0]: 0}
    for cp, parts in decompositions.items():
        pair = parts if len(parts) == 2 else (parts[0], 0)
        if pair not in pair_indices:
            pair_indices[pair] = len(pairs)
            pairs.append(pair)
        indices[cp] = pair_indices[pair]
        if cp not in excluded:
            if pair in compositions:
                raise ValueError(f"Duplicate primary composition {pair}")
            compositions[pair] = cp
    data = [value for pair in pairs for value in pair]
    triples = [value for pair, cp in sorted(compositions.items()) for value in (*pair, cp)]
    return classes, indices, data, triples


def mirroring_values():
    values = array("I", [0]) * LIMIT
    text = read("BidiMirroring.txt")
    for row in records(text, missing=True):
        value = 0 if row[1] == "<none>" else int(row[1], 16)
        fill(values, *bounds(row[0]), value)
    for row in records(text):
        fill(values, *bounds(row[0]), int(row[1], 16))
    return values


def default_ignorable_values():
    values = array("H", [0]) * LIMIT
    text = read("DerivedCoreProperties.txt")
    for missing in (True, False):
        for row in records(text, missing=missing):
            if row[1] == "Default_Ignorable_Code_Point":
                value = int(not missing or row[2] in ("Yes", "Y"))
                fill(values, *bounds(row[0]), value)
    return values


def packed(values, width):
    if width == 1:
        return bytes(values)
    code = {2: "H", 4: "I"}[width]
    return struct.pack(f"<{len(values)}{code}", *values)


def compress(values):
    maximum = max(values)
    value_width = 1 if maximum < 256 else 2 if maximum < 65536 else 4
    candidates = []
    for shift in range(4, 11):
        block_size = 1 << shift
        blocks, unique, first = {}, [], []
        for start in range(0, LIMIT, block_size):
            block = tuple(values[start:start + block_size])
            index = blocks.get(block)
            if index is None:
                index = len(blocks)
                blocks[block] = index
                unique.extend(block)
            first.append(index)
        index_width = 1 if len(blocks) <= 256 else 2
        size = len(first) * index_width + len(unique) * value_width
        candidates.append((size, shift, index_width, first, unique))
    size, shift, index_width, first, second = min(candidates, key=lambda c: (c[0], c[1]))
    return shift, packed(first, index_width), packed(second, value_width), index_width, value_width


def literal(data, width, indent="  "):
    encoded = base64.b64encode(data).decode("ascii")
    decode = {1: "base64Decode", 2: "_decodeUint16", 4: "_decodeUint32"}[width]
    lines = [f"{indent}{decode}("]
    chunks = [encoded[i:i + 72] for i in range(0, len(encoded), 72)]
    lines.extend(f"{indent}  '{chunk}'" + ("," if i == len(chunks) - 1 else "")
                 for i, chunk in enumerate(chunks))
    lines.append(f"{indent}),")
    return lines


def generate():
    read("ReadMe.txt")
    maps, names = aliases()
    lines = [
        "// Generated by tool/gen_unicode_tables.py from Unicode 18.0.0.",
        "// Sources in tool/ucd. Do not edit.",
        "// ignore_for_file: constant_identifier_names, lines_longer_than_80_chars",
        "",
        "part of 'unicode_properties.dart';",
        "",
        "/// The Unicode version used by these property tables.",
        f"const String unicodeVersion = '{VERSION}';",
    ]
    for _, enum, key, _, _ in PROPERTIES:
        lines.extend(["", f"/// Unicode {enum} property values.", f"enum {enum} {{"])
        script_codes = {
            row[2]: row[1]
            for row in records(read("PropertyValueAliases.txt"))
            if row[0] == "sc"
        } if key == "sc" else {}
        for index, name in enumerate(names[key]):
            if index:
                lines.append("")
            value = f"{camel_case(name)}('{script_codes[name]}')" if key == "sc" else camel_case(name)
            suffix = ";" if key == "sc" and index == len(names[key]) - 1 else ","
            lines.extend([f"  /// {name.replace('_', ' ')}.", f"  {value}{suffix}"])
        if key == "sc":
            lines.extend([
                "", "  const UnicodeScript(this.iso15924);", "",
                "  /// The four-letter ISO 15924 script code.",
                "  final String iso15924;", "",
                "  /// The script with [code], or unknown for an unrecognized code.",
                "  static UnicodeScript fromIso15924(String code) =>",
                "      _unicodeScriptsByCode[code] ?? UnicodeScript.unknown;",
            ])
        lines.append("}")
        if key == "sc":
            lines.extend([
                "", "final Map<String, UnicodeScript> _unicodeScriptsByCode = {",
                "  for (final script in UnicodeScript.values) script.iso15924: script,",
                "};",
            ])
    tables = []
    for prop in PROPERTIES:
        method, _, key, _, default = prop
        if key in ("jt", "jg"):
            values = joining_values(prop, maps[key], categories, maps["gc"])
        else:
            values = property_values(prop, maps[key])
        tables.append((method, values, maps[key][default]))
        if key == "gc":
            categories = values
        if key == "sc":
            extensions, sets = script_extensions(values, maps[key], names[key])
            tables.append(("scriptExtensions", extensions, maps[key][default]))
    lines.extend(["", "const List<List<UnicodeScript>> _scriptExtensionSets = ["])
    for group in sets:
        members = [f"UnicodeScript.{camel_case(names['sc'][value])}" for value in group]
        compact = f"  [{', '.join(members)}],"
        if len(compact) <= 80:
            lines.append(compact)
        else:
            lines.append("  [")
            lines.extend(f"    {member}," for member in members)
            lines.append("  ],")
    lines.append("];")
    emoji = read("emoji/emoji-data.txt")
    for method, prop in EMOJI:
        if f"All omitted code points have {prop}=No" not in emoji:
            raise ValueError(f"Missing default for {prop}")
        values = array("H", [0]) * LIMIT
        for row in records(emoji, missing=True):
            if row[1] == prop:
                fill(values, *bounds(row[0]), int(row[2] in ("Yes", "Y")))
        for row in records(emoji):
            if row[1] == prop:
                fill(values, *bounds(row[0]), 1)
        tables.append((method, values, 0))
    classes, decompositions, pairs, compositions = normalization_values()
    tables.extend([
        ("combiningClass", classes, 0),
        ("decompose", decompositions, 0),
        ("mirroringGlyph", mirroring_values(), 0),
        ("isDefaultIgnorable", default_ignorable_values(), 0),
    ])
    total = 0
    for method, values, default in tables:
        shift, first, second, first_width, second_width = compress(values)
        size = len(first) + len(second)
        total += size
        print(f"{method} {size} bytes, stage1 {len(first)}, stage2 {len(second)}, block {1 << shift}")
        lines.extend([
            "",
            f"// {size} bytes, {1 << shift}-entry blocks.",
            f"final _{method}Table = _UnicodeTable(",
            f"  {shift},",
            *literal(first, first_width),
            *literal(second, second_width),
            f"  {default},",
            ");",
        ])
    for name, values in (("decompositionData", pairs), ("compositionData", compositions)):
        data = packed(values, 4)
        total += len(data)
        print(f"{name} {len(data)} bytes, entries {len(values)}")
        expression = literal(data, 4, indent="")
        expression[0] = f"final _{name} = {expression[0]}"
        expression[-1] = ");"
        lines.extend(["", f"// {len(data)} bytes.", *expression])
    print(f"All table payloads {total} bytes")
    return "\n".join(lines) + "\n"


def ensure_sources():
    """Fetches any missing source file and verifies every one's digest."""
    for line in (UCD / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        digest, name = line.split(None, 1)
        path = UCD / name
        if not path.exists():
            path.parent.mkdir(parents=True, exist_ok=True)
            url = f"https://www.unicode.org/Public/{VERSION}/ucd/{name}"
            with urllib.request.urlopen(url) as response:
                path.write_bytes(response.read())
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if actual != digest:
            raise SystemExit(f"{name} does not match SHA256SUMS")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Fail if output differs")
    args = parser.parse_args()
    ensure_sources()
    result = generate()
    if args.check:
        if not OUTPUT.exists() or OUTPUT.read_text(encoding="utf-8") != result:
            raise SystemExit("Generated output differs")
    else:
        OUTPUT.parent.mkdir(parents=True, exist_ok=True)
        OUTPUT.write_text(result, encoding="utf-8")
    print(f"unicode_tables.g.dart {len(result.encode('utf-8'))} bytes")


if __name__ == "__main__":
    main()
