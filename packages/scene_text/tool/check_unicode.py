"""Compare a compiled Unicode dump against the UCD independently.

Run tool/gen_unicode_tables.py first, which fetches the UCD into tool/ucd/.

    python3 tool/check_unicode.py --write-candidates candidates.txt
    ./dump_unicode --candidates candidates.txt > dump.txt
    python3 tool/check_unicode.py dump.txt

Dump rows contain a property, inclusive hexadecimal bounds, and a value.
Composition rows contain compose, the two operands, and the composite.
Each composeCandidate row records an operand and its tested first-operand range.
"""

import argparse
from pathlib import Path
import re
import sys


LIMIT = 0x110000
UCD = Path(__file__).resolve().parent / "ucd"
PROPERTIES = (
    "generalCategory", "script", "scriptExtensions", "lineBreak",
    "graphemeBreak", "wordBreak", "sentenceBreak", "bidiClass",
    "eastAsianWidth", "indicConjunctBreak", "indicSyllabicCategory",
    "indicPositionalCategory", "isEmoji", "isEmojiPresentation",
    "isEmojiModifier", "isEmojiModifierBase", "isEmojiComponent",
    "isExtendedPictographic",
    "combiningClass", "decompose", "mirroringGlyph", "verticalOrientation",
    "joiningType", "joiningGroup", "isDefaultIgnorable",
)


def camel_case(value):
    words = [word.lower() if word.isupper() else re.sub(
        r"^[A-Z]+(?=[A-Z][a-z])", lambda match: match[0].lower(), word)
        for word in value.split("_")]
    return (words[0][0].lower() + words[0][1:]
            + "".join(word[0].upper() + word[1:] for word in words[1:]))


def fields(text):
    return [item.strip() for item in text.split("#", 1)[0].split(";")]


def bounds(text):
    ends = text.split("..")
    if len(ends) not in (1, 2) or any(
            re.fullmatch(r"[0-9A-Fa-f]+", end) is None for end in ends):
        raise ValueError(f"invalid code point range {text!r}")
    start, end = int(ends[0], 16), int(ends[-1], 16)
    if not 0 <= start <= end < LIMIT:
        raise ValueError(f"code point range outside Unicode {text!r}")
    return start, end


def source_rows(filename):
    for line in (UCD / filename).read_text(encoding="utf-8").splitlines():
        if "@missing:" in line:
            yield True, fields(line.split("@missing:", 1)[1])
        elif line.strip() and not line.lstrip().startswith("#"):
            yield False, fields(line)


def read_aliases():
    result = {}
    for missing, row in source_rows("PropertyValueAliases.txt"):
        if not missing:
            aliases = result.setdefault(row[0], {})
            for alias in row[1:]:
                aliases[alias] = camel_case(row[2])
    return result


def put(values, interval, value):
    start, end = bounds(interval)
    values[start:end + 1] = [value] * (end - start + 1)


def header_ranges(filename):
    # EastAsianWidth.txt documents additional defaults in prose.
    current = None
    for line in (UCD / filename).read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("#"):
            break
        default = re.search(r'default to "([A-Za-z_]+)"', line)
        if default:
            current = default[1]
        interval = re.search(r"U\+([0-9A-F]+)\.\.U\+([0-9A-F]+)", line)
        if interval and current is not None:
            yield f"{interval[1]}..{interval[2]}", current


def enumerated(aliases, family, filename, selector=None):
    rows = list(source_rows(filename))
    values = [None] * LIMIT
    for missing, row in rows:
        if not missing or (selector is not None and row[1] != selector):
            continue
        put(values, row[0], aliases[family][row[-1]])
    for interval, value in header_ranges(filename):
        put(values, interval, aliases[family][value])
    for missing, row in rows:
        if missing or (selector is not None and row[1] != selector):
            continue
        put(values, row[0], aliases[family][row[-1]])
    if None in values:
        raise ValueError(f"missing UCD default in {filename}")
    return values


def general_categories(aliases):
    values = [None] * LIMIT
    for missing, row in source_rows("PropertyValueAliases.txt"):
        if missing and row[1] == "General_Category":
            put(values, row[0], aliases["gc"][row[2]])
    pending = None
    previous = -1
    for missing, row in source_rows("UnicodeData.txt"):
        if missing or len(row) != 15:
            raise ValueError("invalid UnicodeData.txt row")
        cp, end = bounds(row[0])
        if cp != end or cp <= previous:
            raise ValueError("UnicodeData.txt is not strictly ordered")
        previous = cp
        value = aliases["gc"][row[2]]
        if row[1].endswith(", First>"):
            if pending is not None:
                raise ValueError("nested UnicodeData.txt First record")
            pending = cp, row[1][:-8], value
        elif row[1].endswith(", Last>"):
            if (pending is None or pending[1] != row[1][:-7]
                    or pending[2] != value):
                raise ValueError("unmatched UnicodeData.txt Last record")
            put(values, f"{pending[0]:X}..{cp:X}", value)
            pending = None
        else:
            if pending is not None:
                raise ValueError("missing UnicodeData.txt Last record")
            values[cp] = value
    if pending is not None or None in values:
        raise ValueError("incomplete UnicodeData.txt categories")
    return values


def script_extensions(aliases):
    scripts = enumerated(aliases, "sc", "Scripts.txt")
    values = [None] * LIMIT
    rows = list(source_rows("ScriptExtensions.txt"))
    for missing, row in rows:
        if missing:
            if row[1] != "<script>":
                raise ValueError("unexpected Script_Extensions default")
            start, end = bounds(row[0])
            values[start:end + 1] = scripts[start:end + 1]
    for missing, row in rows:
        if not missing:
            value = ",".join(sorted(aliases["sc"][item]
                                    for item in row[1].split()))
            put(values, row[0], value)
    if None in values:
        raise ValueError("missing Script_Extensions default")
    return values


def emoji_values(property_name):
    filename = "emoji/emoji-data.txt"
    text = (UCD / filename).read_text(encoding="utf-8")
    default = re.search(
        rf"All omitted code points have {property_name}=(No|Yes)\b", text)
    if default is None:
        raise ValueError(f"missing {property_name} default")
    values = ["true" if default[1] == "Yes" else "false"] * LIMIT
    for missing, row in source_rows(filename):
        if row[1] != property_name:
            continue
        value = "false" if missing and row[-1] in ("No", "N") else "true"
        put(values, row[0], value)
    return values


def binary_values(filename, property_name):
    # Unlisted code points have No for binary UCD properties.
    values = ["false"] * LIMIT
    rows = list(source_rows(filename))
    for missing in (True, False):
        for is_missing, row in rows:
            if is_missing != missing or row[1] != property_name:
                continue
            value = "false" if missing and row[-1] in ("No", "N") else "true"
            put(values, row[0], value)
    return values


def normalization_data():
    combining = ["0"] * LIMIT
    decompositions = {}
    pending = None
    for missing, row in source_rows("UnicodeData.txt"):
        if missing or len(row) != 15:
            raise ValueError("invalid UnicodeData.txt row")
        cp, end = bounds(row[0])
        if cp != end or not 0 <= int(row[3]) <= 255:
            raise ValueError("invalid canonical combining class")
        if row[1].endswith(", First>"):
            if pending is not None:
                raise ValueError("nested UnicodeData.txt First record")
            pending = cp, row[1][:-8], row[3:6]
        elif row[1].endswith(", Last>"):
            if (pending is None or pending[1] != row[1][:-7]
                    or pending[2] != row[3:6] or row[5]):
                raise ValueError("unmatched UnicodeData.txt Last record")
            put(combining, f"{pending[0]:X}..{cp:X}", row[3])
            pending = None
        else:
            if pending is not None:
                raise ValueError("missing UnicodeData.txt Last record")
            combining[cp] = row[3]
            if row[5] and not row[5].startswith("<"):
                mapping = [bounds(item)[0] for item in row[5].split()]
                if len(mapping) not in (1, 2):
                    raise ValueError("canonical decomposition exceeds a pair")
                decompositions[cp] = tuple(mapping + [0] * (2 - len(mapping)))
    if pending is not None:
        raise ValueError("incomplete UnicodeData.txt range")
    candidates = {b for _, b in decompositions.values() if b}
    candidates.update(range(0x1161, 0x1176))
    candidates.update(range(0x11A8, 0x11C3))
    # Unicode 18.0 section 3.12, enumerate each modern Hangul syllable.
    for lead in range(19):
        for vowel in range(21):
            lv = 0xAC00 + (lead * 21 + vowel) * 28
            decompositions[lv] = (0x1100 + lead, 0x1161 + vowel)
            for trail in range(1, 28):
                decompositions[lv + trail] = (lv, 0x11A7 + trail)
    exclusions = binary_values(
        "DerivedNormalizationProps.txt", "Full_Composition_Exclusion")
    compositions = {}
    for cp, pair in decompositions.items():
        if pair[1] and exclusions[cp] == "false":
            if pair in compositions:
                raise ValueError("duplicate primary composite")
            compositions[pair] = cp
    return combining, decompositions, exclusions, compositions, candidates


def decomposition_values(decompositions):
    values = ["-"] * LIMIT
    for cp, (a, b) in decompositions.items():
        values[cp] = f"{a:X},{b:X}"
    return values


def mirroring_values():
    values = [f"{cp:X}" for cp in range(LIMIT)]
    for missing, row in source_rows("BidiMirroring.txt"):
        if missing:
            if row[-1] != "<none>":
                raise ValueError("unexpected Bidi_Mirroring_Glyph default")
            continue
        cp, end = bounds(row[0])
        mirrored, mirrored_end = bounds(row[1])
        if cp != end or mirrored != mirrored_end:
            raise ValueError("range in BidiMirroring.txt")
        values[cp] = f"{mirrored:X}"
    return values


def expected_properties(normalization):
    aliases = read_aliases()
    yield "generalCategory", general_categories(aliases)
    yield "script", enumerated(aliases, "sc", "Scripts.txt")
    yield "scriptExtensions", script_extensions(aliases)
    for name, family, filename, selector in (
        ("lineBreak", "lb", "extracted/DerivedLineBreak.txt", None),
        ("graphemeBreak", "GCB", "auxiliary/GraphemeBreakProperty.txt", None),
        ("wordBreak", "WB", "auxiliary/WordBreakProperty.txt", None),
        ("sentenceBreak", "SB", "auxiliary/SentenceBreakProperty.txt", None),
        ("bidiClass", "bc", "extracted/DerivedBidiClass.txt", None),
        ("eastAsianWidth", "ea", "EastAsianWidth.txt", None),
        ("indicConjunctBreak", "InCB", "DerivedCoreProperties.txt", "InCB"),
        ("indicSyllabicCategory", "InSC", "IndicSyllabicCategory.txt", None),
        ("indicPositionalCategory", "InPC", "IndicPositionalCategory.txt", None),
        ("verticalOrientation", "vo", "VerticalOrientation.txt", None),
        ("joiningType", "jt", "extracted/DerivedJoiningType.txt", None),
        ("joiningGroup", "jg", "extracted/DerivedJoiningGroup.txt", None),
    ):
        yield name, enumerated(aliases, family, filename, selector)
    for name, property_name in (
        ("isEmoji", "Emoji"),
        ("isEmojiPresentation", "Emoji_Presentation"),
        ("isEmojiModifier", "Emoji_Modifier"),
        ("isEmojiModifierBase", "Emoji_Modifier_Base"),
        ("isEmojiComponent", "Emoji_Component"),
        ("isExtendedPictographic", "Extended_Pictographic"),
    ):
        yield name, emoji_values(property_name)
    yield "combiningClass", normalization[0]
    yield "decompose", decomposition_values(normalization[1])
    yield "mirroringGlyph", mirroring_values()
    yield "isDefaultIgnorable", binary_values(
        "DerivedCoreProperties.txt", "Default_Ignorable_Code_Point")


def read_dump(stream):
    ranges = {name: [] for name in PROPERTIES}
    compositions = {}
    candidates = set()
    for number, line in enumerate(stream, 1):
        row = line.split()
        if len(row) != 4:
            raise ValueError(f"invalid dump row {number}")
        if row[0] == "compose":
            operands = []
            for value in row[1:]:
                cp, end = bounds(value)
                if cp != end:
                    raise ValueError(f"range in composition row {number}")
                operands.append(cp)
            a, b, composite = operands
            if (a, b) in compositions:
                raise ValueError(f"duplicate composition on dump row {number}")
            compositions[a, b] = composite
            continue
        if row[0] == "composeCandidate":
            cp, end = bounds(row[1])
            if (cp != end or cp in candidates
                    or bounds(f"{row[2]}..{row[3]}") != (0, LIMIT - 1)):
                raise ValueError(f"invalid candidate coverage on row {number}")
            candidates.add(cp)
            continue
        if row[0] not in ranges:
            raise ValueError(f"unknown property on dump row {number}")
        name, first, last, value = row
        start, end = bounds(f"{first}..{last}")
        previous = ranges[name][-1] if ranges[name] else None
        if start != (previous[1] + 1 if previous is not None else 0):
            raise ValueError(f"gap, overlap, or disorder on dump row {number}")
        if previous is not None and previous[2] == value:
            raise ValueError(f"nonmaximal range on dump row {number}")
        ranges[name].append((start, end, value))
    for name, items in ranges.items():
        if not items or items[-1][1] != LIMIT - 1:
            raise ValueError(f"incomplete dump property {name}")
    return ranges, compositions, candidates


def compare_compositions(ranges, actual, candidates, normalization):
    _, _, exclusions, expected, expected_candidates = normalization
    if candidates != expected_candidates:
        raise ValueError("composition candidate coverage differs from the UCD")
    differences = 0
    for pair in sorted(actual.keys() | expected.keys()):
        if actual.get(pair) != expected.get(pair):
            if differences < 8:
                a, b = pair
                print(f"compose U+{a:04X} U+{b:04X} "
                      f"expected={expected.get(pair)} actual={actual.get(pair)}",
                      file=sys.stderr)
            differences += 1
    print(f"compose candidates={len(candidates)} "
          f"comparisons={LIMIT * len(candidates)} "
          f"expected={len(expected)} actual={len(actual)} differences={differences}")
    round_trips = 0
    round_trip_differences = 0
    for start, end, value in ranges["decompose"]:
        if value == "-":
            continue
        pair = value.split(",")
        if len(pair) != 2:
            raise ValueError("invalid decomposition pair in dump")
        a, b = (bounds(part)[0] for part in pair)
        if b == 0:
            continue
        for cp in range(start, end + 1):
            if exclusions[cp] == "true":
                continue
            round_trips += 1
            if actual.get((a, b)) != cp:
                if round_trip_differences < 8:
                    print(f"compose round trip U+{cp:04X} via "
                          f"U+{a:04X} U+{b:04X} actual={actual.get((a, b))}",
                          file=sys.stderr)
                round_trip_differences += 1
    print(f"composeRoundTrip compared={round_trips} "
          f"differences={round_trip_differences}")
    return differences + round_trip_differences


def compare(ranges, compositions, candidates):
    total = 0
    properties = 0
    normalization = normalization_data()
    for name, expected in expected_properties(normalization):
        differences = 0
        for start, end, actual in ranges[name]:
            for cp in range(start, end + 1):
                if actual != expected[cp]:
                    if differences < 8:
                        print(f"{name} U+{cp:04X} expected={expected[cp]} "
                              f"actual={actual}", file=sys.stderr)
                    differences += 1
        print(f"{name} compared={LIMIT} ranges={len(ranges[name])} "
              f"differences={differences}")
        total += differences
        properties += 1
    print(f"total properties={properties} comparisons={LIMIT * properties} "
          f"differences={total}")
    total += compare_compositions(ranges, compositions, candidates, normalization)
    return 1 if total else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dump", nargs="?", help="dump pathname, or - for standard input")
    parser.add_argument("--write-candidates", metavar="FILE",
                        help="write composition second operands as hexadecimal code points")
    args = parser.parse_args()
    try:
        if args.write_candidates is not None:
            if args.dump is not None:
                parser.error("--write-candidates does not take a dump")
            candidates = normalization_data()[4]
            Path(args.write_candidates).write_text(
                "".join(f"{cp:X}\n" for cp in sorted(candidates)), encoding="utf-8")
            print(f"composition candidates={len(candidates)} "
                  f"comparisons={LIMIT * len(candidates)}")
            return 0
        if args.dump is None:
            parser.error("a dump or --write-candidates is required")
        if args.dump == "-":
            dump = read_dump(sys.stdin)
        else:
            with open(args.dump, encoding="utf-8") as stream:
                dump = read_dump(stream)
        return compare(*dump)
    except (OSError, ValueError, KeyError) as error:
        print(f"check_unicode failed, {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
