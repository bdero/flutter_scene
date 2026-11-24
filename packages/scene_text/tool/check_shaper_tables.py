"""Compare Dart shaping tables against HarfBuzz 14.6.0's generators.

Requires packtab for the reference generators and a C++ compiler.
Run with --reference pointing at HarfBuzz's src directory. Generated C++,
binaries and dumps live only in --scratch, which defaults to .delegate.
"""
import argparse
import ast
import collections
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from gen_shaper_table_common import HERE, OUTPUT, UCD, LIMIT, ensure_sources
from gen_unicode_tables import records


def run(command, **kwargs):
    subprocess.run([str(x) for x in command], check=True, **kwargs)


def reference_output(src, scratch, kind, arguments):
    path = scratch / f'reference-{kind}.cc'
    with path.open('wb') as output:
        run([sys.executable, src / f'gen-{kind}.py', *arguments], stdout=output)
    return path


def flatten(node, prefix=()):
    if isinstance(node._c, list):
        yield prefix + tuple(node._c)
    else:
        for first, child in sorted(node._c.items()):
            yield from flatten(child, prefix + (first,))


def check_constraints(src, scratch, dart):
    args = [HERE / 'ms_use/IndicShapingInvalidCluster.txt', UCD / 'Scripts.txt']
    reference_output(src, scratch, 'vowel-constraints', args)
    text = (src / 'gen-vowel-constraints.py').read_text()
    setup = text.split("print ('/* == Start of generated functions == */')", 1)[0]
    namespace = {}
    previous = sys.argv
    try:
        sys.argv = [str(src / 'gen-vowel-constraints.py'), *map(str, args)]
        exec(compile(setup, str(src / 'gen-vowel-constraints.py'), 'exec'), namespace)
    finally:
        sys.argv = previous
    aliases = {row[2]: row[1] for row in
               records((UCD / 'PropertyValueAliases.txt').read_text()) if row[0] == 'sc'}
    expected = collections.defaultdict(list)
    for script, tree in namespace['constraints'].items():
        for sequence in flatten(tree):
            expected[sequence[0]].append((aliases[script], sequence[1:]))
    source = (OUTPUT / 'ot_shape_vowels_constraints.dart').read_text()
    literal = source.split('const _constraints = ', 1)[1]
    literal = '{' + literal.split('{', 1)[1]
    actual = ast.literal_eval(literal.rstrip().removesuffix(';'))
    observed = collections.defaultdict(list)
    for script, starts in actual.items():
        for first, suffixes in starts.items():
            for suffix in suffixes:
                observed[first].append((script, tuple(suffix)))
    differences = []
    for cp in range(LIMIT):
        a, b = sorted(expected.get(cp, [])), sorted(observed.get(cp, []))
        if a != b:
            differences.append(f'U+{cp:04X} reference {a} Dart {b}')
    print(f'Vowel constraint indices {LIMIT}, differences {len(differences)}, '
          f'effective sequences {sum(map(len, expected.values()))}')
    for line in differences:
        print(line)
    payload = []
    for first, suffixes in sorted(expected.items()):
        for script, suffix in suffixes:
            payload.append([script, [first, *suffix]])
    cases = scratch / 'constraint-cases.json'
    cases.write_text(json.dumps(payload))
    probe = scratch / 'constraints.dart'
    probe.write_text(f'''import 'dart:convert';
import 'dart:io';
import '{(OUTPUT / 'buffer.dart').as_uri()}';
import '{(OUTPUT / 'ot_shape_vowels_constraints.dart').as_uri()}';
void main(List<String> args) {{
  final cases = jsonDecode(File(args[0]).readAsStringSync()) as List;
  var checks = 0;
  for (final entry in cases) {{
    final codepoints = (entry[1] as List).cast<int>();
    for (final disabled in [false, true]) {{
      final b = ShapingBuffer()..script = entry[0] as String;
      if (disabled) b.flags = ShapingBuffer.flagDoNotInsertDottedCircle;
      for (var i = 0; i < codepoints.length; i++) {{
        b.addRune(codepoints[i], i);
      }}
      preprocessTextVowelConstraints(b);
      final want = [...codepoints];
      if (!disabled) want.insert(want.length - 1, 0x25cc);
      final got = b.info.map((g) => g.codepoint).toList();
      if (jsonEncode(got) != jsonEncode(want)) {{
        throw StateError('${{entry[0]}} $codepoints got $got want $want');
      }}
      checks++;
    }}
  }}
  print('Vowel runtime checks $checks, differences 0');
}}
''')
    run([dart, 'run', probe, cases])
    return len(differences)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--reference', type=Path, required=True)
    parser.add_argument('--scratch', type=Path,
                        default=HERE.parents[2] / '.delegate/table-check')
    args = parser.parse_args()
    ensure_sources()
    src, scratch = args.reference.resolve(), args.scratch.resolve()
    scratch.mkdir(parents=True, exist_ok=True)
    dart = os.environ.get('DART', 'dart')
    indic = reference_output(src, scratch, 'indic-table', [UCD / name for name in
        ['IndicSyllabicCategory.txt', 'IndicPositionalCategory.txt', 'Blocks.txt']])
    use = reference_output(src, scratch, 'use-table', [UCD / name for name in
        ['IndicSyllabicCategory.txt', 'IndicPositionalCategory.txt', 'ArabicShaping.txt',
         'DerivedCoreProperties.txt', 'UnicodeData.txt', 'Blocks.txt', 'Scripts.txt']]
        + [HERE / 'ms_use' / name for name in
           ['IndicSyllabicCategory-Additional.txt', 'IndicPositionalCategory-Additional.txt']])
    preamble = ['#include <cstdint>', '#include <cstdio>',
                'using hb_codepoint_t = uint32_t;']
    for kind in ['indic', 'khmer', 'myanmar', 'use']:
        machine = (src / f'hb-ot-shaper-{kind}-machine.hh').read_text()
        preamble += re.findall(r'^#define \w+_syllable_machine_ex_\w+ \d+u$',
                               machine, re.M)
        macro = 'USE' if kind == 'use' else f'{kind[0].upper()}_Cat'
        preamble.append(f'#define {macro}(Cat) {kind}_syllable_machine_ex_##Cat')
    positions = (src / 'hb-ot-shaper-indic.hh').read_text()
    for name, value in re.findall(r'\b(POS_\w+)\s*=\s*(\d+)', positions):
        preamble.append(f'#define {name} {value}')
    source = '\n'.join(preamble) + '\n'
    for path in [indic, use]:
        source += re.sub(r'^#include .*$', '', path.read_text(), flags=re.M)
    source += '''
int main() {
  for (unsigned cp = 0; cp < 0x110000; ++cp) {
    const uint16_t indic = hb_indic_get_categories(cp);
    const unsigned char bytes[] = {static_cast<unsigned char>(indic),
      static_cast<unsigned char>(indic >> 8), hb_use_get_category(cp)};
    if (fwrite(bytes, 1, 3, stdout) != 3) return 1;
  }
}
'''
    reference_cpp = scratch / 'dump-reference.cc'
    reference_cpp.write_text(source)
    reference_exe = scratch / 'dump-reference'
    run([os.environ.get('CXX', 'c++'), '-std=c++11', '-O2', reference_cpp,
         '-o', reference_exe])
    expected_path = scratch / 'reference.bin'
    with expected_path.open('wb') as output:
        run([reference_exe], stdout=output)
    probe = scratch / 'dump-dart.dart'
    probe.write_text(f'''import 'dart:io';
import 'dart:typed_data';
import '{(OUTPUT / 'ot_shape_indic_table.dart').as_uri()}';
import '{(OUTPUT / 'ot_shape_use_table.dart').as_uri()}';
void main(List<String> args) {{
  final bytes = Uint8List(0x110000 * 3);
  for (var cp = 0; cp < 0x110000; cp++) {{
    final indic = indicGetCategories(cp);
    bytes[cp * 3] = indic & 255;
    bytes[cp * 3 + 1] = indic >> 8;
    bytes[cp * 3 + 2] = useGetCategory(cp);
  }}
  File(args[0]).writeAsBytesSync(bytes);
}}
''')
    actual_path = scratch / 'dart.bin'
    run([dart, 'run', probe, actual_path])
    expected, actual = expected_path.read_bytes(), actual_path.read_bytes()
    assert len(expected) == len(actual) == LIMIT * 3
    differences = [0, 0, 0]
    for cp in range(LIMIT):
        for index, name in enumerate(['Indic category', 'Indic position', 'USE category']):
            a, b = expected[cp * 3 + index], actual[cp * 3 + index]
            if a != b:
                print(f'U+{cp:04X} {name} reference {a} Dart {b}')
                differences[index] += 1
    for index, name in enumerate(['Indic category', 'Indic position', 'USE category']):
        print(f'{name} code points {LIMIT}, differences {differences[index]}')
    count = check_constraints(src, scratch, dart)
    reference_exe.unlink()
    expected_path.unlink()
    actual_path.unlink()
    if any(differences) or count:
        raise SystemExit(1)


if __name__ == '__main__':
    main()
