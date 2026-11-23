"""Writes tool/hb_tests/corpus/system_fonts.tests (not committed) from this
machine's system fonts.

Each line is shaped by the reference hb-shape, whose output becomes the
expected result, so the corpus extends the reference tests to real fonts and
ordinary text. Font paths carry their SHA-1, so another machine with
different font versions skips those lines instead of failing them.

    python3 tool/make_shape_corpus.py [--hb-shape PATH]
"""

import argparse
import hashlib
import os
import subprocess
from pathlib import Path

OUT = Path(__file__).resolve().parent / "hb_tests" / "corpus"
FONTS = "/System/Library/Fonts"
SUPP = FONTS + "/Supplemental"

LATIN = [
    "The quick brown fox jumps over the lazy dog.",
    "AVATAR WAVE Type Yo, To. Te Ta P. LT AV Wa Yo Te Kerning",
    "office afflict fjord ffl ffi ff fi fl Th st 1st 2nd",
    "(HELLO) [WORLD] {CASE} @HOME 12:30 3×4 A–B",
    "“Quoted” ‘single’ «guillemets» — … ¿Qué? ¡Sí!",
    "0123456789 1/2 3⁄4 ½ ⅞ 10,000.00 $5 €6 £7",
    "é ä ñ ố q̣̇ i̇́ Å",
    "Tiếng Việt có dấu",
    "Tiếng Việt có dấu",
    "a b c d e f g h i j k l m n o　p",
    "zw‍j zw‌nj soft­hyphen zero​width word⁠joiner b﻿om x️y",
    "İstanbul ıi fi İ",
    "IJsselmeer ij ȘșȚț ŞşŢţ",
]
GREEK = ["Ταχίστη αλώπηξ βαφής ψημένη γη, δρασκελίζει",
         "Ά ά ἀ ᾄ ΐ"]
CYRILLIC = ["Съешь же ещё этих мягких французских булок",
            "бгдпт й й ё ё"]
CJK = ["日本語のテキスト、縦書き。「かっこ」（括弧）ー",
       "葛\U000e0100葛辻\U000e0101 ABC 123"]

FEATURES = ["", "--features=-kern", "--features=-liga", "--features=smcp,c2sc",
            "--features=onum,tnum", "--features=frac", "--features=case",
            "--features=dlig,salt", "--features=ss01,ss02,zero", "--features=aalt=2",
            "--features=kern[3:9]=0,liga[0:5]=0", "--features=-calt"]
LANGS = ["--language=tr", "--language=nl", "--language=ro", "--language=sr",
         "--language=bg", "--language=pl"]
CLUSTERS = ["--cluster-level=1", "--cluster-level=2", "--cluster-level=3"]
IGNORABLES = ["--remove-default-ignorables", "--preserve-default-ignorables"]


def text_font(path, face=0, variations=()):
    return {"path": path, "face": face, "variations": list(variations)}


LATIN_FONTS = [
    text_font(FONTS + "/SFNS.ttf", variations=["", "wght=100", "wght=900"]),
    text_font(FONTS + "/SFNSItalic.ttf"),
    text_font(FONTS + "/NewYork.ttf", variations=["", "wght=800,opsz=36"]),
    text_font(SUPP + "/Times New Roman.ttf"),
    text_font(SUPP + "/Arial.ttf"),
    text_font(SUPP + "/Georgia.ttf"),
    text_font(SUPP + "/Verdana.ttf"),
    text_font(SUPP + "/Tahoma.ttf"),
    text_font(SUPP + "/Arial Unicode.ttf"),
    text_font(SUPP + "/STIXTwoText.ttf"),
    text_font(SUPP + "/Courier New.ttf"),
    text_font(SUPP + "/Microsoft Sans Serif.ttf"),
]


def cases():
    for font in LATIN_FONTS:
        for variation in font["variations"] or [""]:
            base = [f"--face-index={font['face']}"] if font["face"] else []
            if variation:
                base.append(f"--variations={variation}")
            texts = LATIN + GREEK + CYRILLIC
            for text in texts:
                yield font["path"], base, text
            for options in FEATURES:
                for text in LATIN[:6]:
                    yield font["path"], base + [options] if options else base, text
            for options in LANGS:
                for text in LATIN[11:] + CYRILLIC:
                    yield font["path"], base + [options], text
            for options in CLUSTERS:
                for text in LATIN[6:9] + GREEK[1:]:
                    yield font["path"], base + [options], text
            for options in IGNORABLES:
                yield font["path"], base + [options], LATIN[10]
            for size in ("--font-size=16", "--font-size=37"):
                yield font["path"], base + [size, "--show-extents"], LATIN[0]
            yield font["path"], base + ["--show-flags"], LATIN[2]
            yield font["path"], base + ["--direction=rtl"], LATIN[0]
    hiragino = next(p for p in sorted(os.listdir(FONTS)) if "W3" in p and p.endswith(".ttc"))
    path = f"{FONTS}/{hiragino}"
    for options in ([], ["--direction=ttb"], ["--features=palt"], ["--features=vert", "--direction=ttb"],
                    ["--features=hwid"], ["--show-extents"], ["--direction=ttb", "--show-extents"]):
        for text in CJK:
            yield path, options, text


def sha1(path, cache={}):
    if path not in cache:
        cache[path] = hashlib.sha1(Path(path).read_bytes()).hexdigest()
    return cache[path]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hb-shape", default="hb-shape")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    rows = list(cases())
    lines = []
    for path, options, text in rows:
        unicodes = ",".join(f"U+{ord(c):04X}" for c in text)
        lines.append(";".join([path, "--unicodes", unicodes, "--font-funcs=ot", *options,
                               "--unsafe-to-concat", "--safe-to-insert-tatweel"]))
    result = subprocess.run([args.hb_shape, "--batch"], input="\n".join(lines) + "\n",
                            capture_output=True, text=True, check=True)
    outputs = result.stdout.splitlines()
    if len(outputs) != len(rows):
        raise SystemExit(f"expected {len(rows)} outputs, got {len(outputs)}")
    version = subprocess.run([args.hb_shape, "--version"], capture_output=True,
                             text=True).stdout.splitlines()[0]
    out = [f"# Generated by tool/make_shape_corpus.py with {version}.", ""]
    for (path, options, text), expected in zip(rows, outputs):
        unicodes = ",".join(f"U+{ord(c):04X}" for c in text)
        out.append(f"{path}@{sha1(path)};{' '.join(['--font-funcs=ot', *options])};{unicodes};{expected}")
    (OUT / "system_fonts.tests").write_text("\n".join(out) + "\n")
    print(f"wrote {len(rows)} cases")


if __name__ == "__main__":
    main()
