#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.


"""Writes the kernel's case folding tables for ext4 case-insensitive
folders (kernel/runtime/Runtime.CaseFoldData.pas) from the Unicode
Character Database that unicode-properties.py downloads:

    unicode-casefold.py [DIRECTORY]

(default ~/Downloads/sources/unicode-17.0.0).

ext4 folds names as Linux and e2fsprogs do, with Unicode 12.1, the one
version its on-disk encoding (utf8-12.1) names: full case folding and
canonical decomposition (NFD), repeated until nothing changes, default
ignorable code points dropped (assigned or not), and combining marks put
in canonical order. Characters assigned after 12.1 are left as they are,
so only the data of characters 12.1 already had is used (case folding,
decompositions and combining classes of those never change, by the
Unicode stability policies).
"""

import os
import sys

FOLD_VERSION = (12, 1)
OUTPUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'kernel', 'runtime',
                      'Runtime.CaseFoldData.pas')
HANGUL_FIRST, HANGUL_LAST = 0xAC00, 0xD7A3


def data_lines(path):
    with open(path, encoding='utf-8') as source:
        for line in source:
            line = line.split('#', 1)[0].strip()
            if line:
                yield [field.strip() for field in line.split(';')]


def code_range(text):
    if '..' in text:
        first, last = text.split('..')
        return int(first, 16), int(last, 16)
    return int(text, 16), int(text, 16)


def read_ages(directory):
    """The code points assigned by FOLD_VERSION (a set of ranges)."""
    old = []
    for fields in data_lines(os.path.join(directory, 'DerivedAge.txt')):
        major, minor = (int(part) for part in fields[1].split('.'))
        if (major, minor) <= FOLD_VERSION:
            old.append(code_range(fields[0]))
    return old


def read_assigned(directory):
    assigned = []
    for fields in data_lines(os.path.join(directory, 'DerivedAge.txt')):
        assigned.append(code_range(fields[0]))
    return assigned


def in_ranges(ranges, code):
    return any(first <= code <= last for first, last in ranges)


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser('~/Downloads/sources/unicode-17.0.0')
    for needed in ('UnicodeData.txt', 'CaseFolding.txt', 'DerivedAge.txt', 'DerivedCoreProperties.txt'):
        if not os.path.exists(os.path.join(directory, needed)):
            sys.exit('%s is missing (scripts/unicode-properties.py downloads it)' % needed)
    old_ranges = read_ages(directory)
    old = set()
    for first, last in old_ranges:
        old.update(range(first, last + 1))
    assigned = set()
    for first, last in read_assigned(directory):
        assigned.update(range(first, last + 1))

    decompositions = {}
    classes = {}
    for fields in data_lines(os.path.join(directory, 'UnicodeData.txt')):
        code = int(fields[0], 16)
        if code not in old:
            continue
        if fields[3] != '0':
            classes[code] = int(fields[3])
        if fields[5] and not fields[5].startswith('<'):
            decompositions[code] = [int(part, 16) for part in fields[5].split()]

    folds = {}
    for fields in data_lines(os.path.join(directory, 'CaseFolding.txt')):
        code = int(fields[0], 16)
        if fields[1] in ('C', 'F') and code in old:
            folds[code] = [int(part, 16) for part in fields[2].split()]

    ignorable = set()
    for fields in data_lines(os.path.join(directory, 'DerivedCoreProperties.txt')):
        if fields[1] == 'Default_Ignorable_Code_Point':
            first, last = code_range(fields[0])
            for code in range(first, last + 1):
                if code in old or code not in assigned:
                    ignorable.add(code)

    def expand(code):
        if code in ignorable:
            return []
        if code in folds:
            return [part for item in folds[code] for part in expand(item)]
        if code in decompositions:
            return [part for item in decompositions[code] for part in expand(item)]
        return [code]

    mappings = {}
    for code in sorted(set(folds) | set(decompositions)):
        if HANGUL_FIRST <= code <= HANGUL_LAST:
            continue
        mapped = expand(code)
        if mapped != [code]:
            mappings[code] = mapped

    def ranges_of(codes, value_of=lambda code: 0):
        result = []
        for code in sorted(codes):
            if result and result[-1][1] == code - 1 and result[-1][2] == value_of(code):
                result[-1][1] = code
            else:
                result.append([code, code, value_of(code)])
        return result

    ignorable_ranges = ranges_of(ignorable)
    class_ranges = ranges_of(classes, lambda code: classes[code])
    sequence = []
    entries = []
    for code, mapped in sorted(mappings.items()):
        entries.append((code, len(sequence), len(mapped)))
        sequence.extend(mapped)
    assert max(len(mapped) for mapped in mappings.values()) < 256 and len(sequence) < 65536

    out = []
    out.append(open(__file__, encoding='utf-8').read().split('"""', 1)[0].replace('#', '').replace('\n ', '\n')
               .strip().replace('!/usr/bin/env python3\n', ''))
    lines = ['{', '  ' + out[0].replace('\n', '\n  ').replace('\n  \n', '\n\n'), '}', '', '{',
             '  Case folding tables for ext4 case-insensitive folders (Unicode %d.%d),' % FOLD_VERSION,
             '  written by scripts/unicode-casefold.py from the Unicode Character',
             '  Database (do not edit; Runtime.CaseFold uses them).', '}',
             'unit Runtime.CaseFoldData;', '', '{$mode objfpc}', '', 'interface', '', 'type',
             '  TFoldMapping = record', '    CodePoint: LongWord;', '    First: Word;', '    Count: Byte;', '  end;',
             '  TCodeRange = record', '    First: LongWord;', '    Last: LongWord;', '    Value: Byte;', '  end;',
             '', 'const']
    lines.append('  { Code points that fold or decompose (Hangul syllables are computed):')
    lines.append('    what they become, at First in FoldSequence. }')
    lines.append('  FoldMappings: array[0..%d] of TFoldMapping = (' % (len(entries) - 1))
    lines.append(',\n'.join('    (CodePoint: $%X; First: %d; Count: %d)' % entry for entry in entries) + ');')
    lines.append('')
    lines.append('  FoldSequence: array[0..%d] of LongWord = (' % (len(sequence) - 1))
    for start in range(0, len(sequence), 10):
        chunk = ', '.join('$%X' % code for code in sequence[start:start + 10])
        lines.append('    ' + chunk + (',' if start + 10 < len(sequence) else ');'))
    lines.append('')
    lines.append('  { Default ignorable code points: dropped. }')
    lines.append('  IgnorableRanges: array[0..%d] of TCodeRange = (' % (len(ignorable_ranges) - 1))
    lines.append(',\n'.join('    (First: $%X; Last: $%X; Value: 0)' % (first, last) for first, last, _ in ignorable_ranges)
                 + ');')
    lines.append('')
    lines.append('  { Canonical combining classes other than 0. }')
    lines.append('  CombiningClassRanges: array[0..%d] of TCodeRange = (' % (len(class_ranges) - 1))
    lines.append(',\n'.join('    (First: $%X; Last: $%X; Value: %d)' % tuple(item) for item in class_ranges) + ');')
    lines.extend(['', 'implementation', '', 'end.', ''])
    with open(OUTPUT, 'w', encoding='utf-8') as output:
        output.write('\n'.join(lines))
    print('%d mappings (%d code points), %d ignorable ranges, %d class ranges' %
          (len(entries), len(sequence), len(ignorable_ranges), len(class_ranges)))


if __name__ == '__main__':
    main()
