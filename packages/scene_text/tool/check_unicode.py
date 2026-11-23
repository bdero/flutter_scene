"""Compare a compiled Unicode dump against the UCD independently.

Run tool/gen_unicode_tables.py first, which fetches the UCD into tool/ucd/.

    python3 tool/check_unicode.py dump.txt
    ./dump_unicode | python3 tool/check_unicode.py -

Dump rows contain a property, inclusive hexadecimal bounds, and a value.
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
    # LineBreak.txt and EastAsianWidth.txt document additional defaults.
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


def expected_properties():
    aliases = read_aliases()
    yield "generalCategory", general_categories(aliases)
    yield "script", enumerated(aliases, "sc", "Scripts.txt")
    yield "scriptExtensions", script_extensions(aliases)
    for name, family, filename, selector in (
        ("lineBreak", "lb", "LineBreak.txt", None),
        ("graphemeBreak", "GCB", "auxiliary/GraphemeBreakProperty.txt", None),
        ("wordBreak", "WB", "auxiliary/WordBreakProperty.txt", None),
        ("sentenceBreak", "SB", "auxiliary/SentenceBreakProperty.txt", None),
        ("bidiClass", "bc", "extracted/DerivedBidiClass.txt", None),
        ("eastAsianWidth", "ea", "EastAsianWidth.txt", None),
        ("indicConjunctBreak", "InCB", "DerivedCoreProperties.txt", "InCB"),
        ("indicSyllabicCategory", "InSC", "IndicSyllabicCategory.txt", None),
        ("indicPositionalCategory", "InPC", "IndicPositionalCategory.txt", None),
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


def read_dump(stream):
    ranges = {name: [] for name in PROPERTIES}
    for number, line in enumerate(stream, 1):
        row = line.split()
        if len(row) != 4 or row[0] not in ranges:
            raise ValueError(f"invalid dump row {number}")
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
    return ranges


def compare(ranges):
    total = 0
    properties = 0
    for name, expected in expected_properties():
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
    return 1 if total else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dump", help="dump pathname, or - for standard input")
    args = parser.parse_args()
    try:
        if args.dump == "-":
            ranges = read_dump(sys.stdin)
        else:
            with open(args.dump, encoding="utf-8") as stream:
                ranges = read_dump(stream)
        return compare(ranges)
    except (OSError, ValueError, KeyError) as error:
        print(f"check_unicode failed, {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
