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


"""Writes the kernel's name tables for HFS+ and APFS
(kernel/runtime/Runtime.AppleUnicodeData.pas):

    apple-unicode-tables.py SPECIFICATIONS [UNICODE]

SPECIFICATIONS is a folder holding Apple's Technical Note TN1150 "HFS
Plus Volume Format" companion files: tn1150table.html (the Unicode
decomposition table, from developer.apple.com) and FastUnicodeCompare.c
(the case-insensitive comparison's lower case table, from the note's
tn1150.1.hqx download). UNICODE is the Unicode Character Database
(default ~/Downloads/sources/unicode-17.0.0).

HFS+ names are stored decomposed by the note's table (Unicode 2.1 era,
with U+2000-U+2FFF and U+F900-U+FAFF left alone, Hangul by formula) and
compared case-insensitively through its lower case table; combining
marks are put in canonical order by the classes of Unicode 3.2 (the
version Mac OS X 10.3 and later decompose with).

APFS hashes and compares names in canonical decomposition (NFD),
case-folded on case-insensitive volumes, with the data of Unicode 9.0
(characters assigned later are left as they are): each character is
decomposed fully, each character of that folded (full case folding,
C and F), and combining marks put in canonical order.
"""

import html
import os
import re
import sys

OUTPUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'kernel', 'runtime',
                      'Runtime.AppleUnicodeData.pas')
HFS_CLASS_VERSION = (3, 2)
APFS_VERSION = (9, 0)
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


def assigned_by(directory, version):
    codes = set()
    for fields in data_lines(os.path.join(directory, 'DerivedAge.txt')):
        major, minor = (int(part) for part in fields[1].split('.'))
        if (major, minor) <= version:
            first, last = code_range(fields[0])
            codes.update(range(first, last + 1))
    return codes


def read_hfs_decompositions(folder):
    text = open(os.path.join(folder, 'tn1150table.html'), encoding='latin-1').read()
    start = text.find('<table BORDER =1')
    cells = re.findall(r'<TD[^>]*>(.*?)</TD>', text[start:], flags=re.S)
    cells = [html.unescape(re.sub(r'<[^>]+>', '', cell)).strip() for cell in cells]
    result = {}
    for index in range(0, len(cells) - 1, 2):
        if re.fullmatch(r'0x[0-9A-F]{4}', cells[index]):
            result[int(cells[index], 16)] = [int(part, 16) for part in cells[index + 1].split()]
    if len(result) < 900:
        sys.exit('tn1150table.html: only %d decompositions found' % len(result))
    return result


def read_lower_case_table(folder):
    text = open(os.path.join(folder, 'FastUnicodeCompare.c'), encoding='latin-1').read().replace('\r', '\n')
    body = text[text.index('gLowerCaseTable[] = {'):]
    body = body[body.index('{') + 1:body.index('};')]
    body = re.sub(r'/\*.*?\*/', '', body, flags=re.S)
    body = re.sub(r'//[^\n]*', '', body)
    values = [int(item, 16) for item in re.findall(r'0x[0-9A-Fa-f]+', body)]
    if len(values) < 256 + 256:
        sys.exit('FastUnicodeCompare.c: the lower case table is too short')
    return values


def read_unicode(directory, version):
    assigned = assigned_by(directory, version)
    decompositions = {}
    classes = {}
    for fields in data_lines(os.path.join(directory, 'UnicodeData.txt')):
        code = int(fields[0], 16)
        if code not in assigned:
            continue
        if fields[3] != '0':
            classes[code] = int(fields[3])
        if fields[5] and not fields[5].startswith('<'):
            decompositions[code] = [int(part, 16) for part in fields[5].split()]
    folds = {}
    for fields in data_lines(os.path.join(directory, 'CaseFolding.txt')):
        code = int(fields[0], 16)
        if fields[1] in ('C', 'F') and code in assigned:
            folds[code] = [int(part, 16) for part in fields[2].split()]
    return decompositions, classes, folds


def full_decomposition(decompositions, code):
    if code in decompositions:
        return [part for item in decompositions[code] for part in full_decomposition(decompositions, item)]
    return [code]


def ranges_of(values):
    result = []
    for code in sorted(values):
        if result and result[-1][1] == code - 1 and result[-1][2] == values[code]:
            result[-1][1] = code
        else:
            result.append([code, code, values[code]])
    return result


def mapping_table(lines, comment, name, sequence_name, mappings, element):
    entries = []
    sequence = []
    for code, mapped in sorted(mappings.items()):
        entries.append((code, len(sequence), len(mapped)))
        sequence.extend(mapped)
    assert len(sequence) < 65536 and max(len(mapped) for mapped in mappings.values()) < 256
    lines.append('  { %s }' % comment)
    lines.append('  %s: array[0..%d] of TNameMapping = (' % (name, len(entries) - 1))
    lines.append(',\n'.join('    (CodePoint: $%X; First: %d; Count: %d)' % entry for entry in entries) + ');')
    lines.append('')
    lines.append('  %s: array[0..%d] of %s = (' % (sequence_name, len(sequence) - 1, element))
    for start in range(0, len(sequence), 10):
        chunk = ', '.join('$%X' % code for code in sequence[start:start + 10])
        lines.append('    ' + chunk + (',' if start + 10 < len(sequence) else ');'))
    lines.append('')


def class_table(lines, comment, name, classes):
    class_ranges = ranges_of(classes)
    lines.append('  { %s }' % comment)
    lines.append('  %s: array[0..%d] of TClassRange = (' % (name, len(class_ranges) - 1))
    lines.append(',\n'.join('    (First: $%X; Last: $%X; Value: %d)' % tuple(item) for item in class_ranges) + ');')
    lines.append('')


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    folder = sys.argv[1]
    directory = sys.argv[2] if len(sys.argv) > 2 else os.path.expanduser('~/Downloads/sources/unicode-17.0.0')
    hfs_decompositions = read_hfs_decompositions(folder)
    lower_case = read_lower_case_table(folder)
    _, hfs_classes, _ = read_unicode(directory, HFS_CLASS_VERSION)
    hfs_classes = {code: value for code, value in hfs_classes.items() if code <= 0xFFFF}
    apfs_decompositions, apfs_classes, apfs_folds = read_unicode(directory, APFS_VERSION)
    apfs_nfd = {}
    for code in apfs_decompositions:
        if HANGUL_FIRST <= code <= HANGUL_LAST:
            continue
        apfs_nfd[code] = full_decomposition(apfs_decompositions, code)

    header = open(__file__, encoding='utf-8').read().split('"""', 1)[0].replace('#', '').replace('\n ', '\n')
    header = header.strip().replace('!/usr/bin/env python3\n', '')
    lines = ['{', '  ' + header.replace('\n', '\n  ').replace('\n  \n', '\n\n'), '}', '', '{',
             '  Name tables for HFS+ and APFS, written by scripts/apple-unicode-tables.py',
             '  from Apple\'s TN1150 (its decomposition table and FastUnicodeCompare',
             '  lower case table) and the Unicode Character Database (do not edit;',
             '  Runtime.AppleUnicode uses them).', '}',
             'unit Runtime.AppleUnicodeData;', '', '{$mode objfpc}', '', 'interface', '', 'type',
             '  TNameMapping = record', '    CodePoint: LongWord;', '    First: Word;', '    Count: Byte;', '  end;',
             '  TClassRange = record', '    First: LongWord;', '    Last: LongWord;', '    Value: Byte;', '  end;',
             '', 'const']
    mapping_table(lines, 'HFS+: what each character not allowed in a name is replaced with (TN1150).',
                  'HfsDecompositions', 'HfsDecompositionSequence', hfs_decompositions, 'Word')
    class_table(lines, 'HFS+: canonical combining classes other than 0 (Unicode 3.2).',
                'HfsCombiningClasses', hfs_classes)
    lines.append('  { HFS+: FastUnicodeCompare\'s lower case table (TN1150): 256 entries by')
    lines.append('    high byte, each 0 or the index of a 256-entry table by low byte;')
    lines.append('    ignorable characters fold to 0. }')
    lines.append('  HfsLowerCaseTable: array[0..%d] of Word = (' % (len(lower_case) - 1))
    for start in range(0, len(lower_case), 12):
        chunk = ', '.join('$%X' % value for value in lower_case[start:start + 12])
        lines.append('    ' + chunk + (',' if start + 12 < len(lower_case) else ');'))
    lines.append('')
    mapping_table(lines, 'APFS: full canonical decompositions (Unicode 9.0; Hangul by formula).',
                  'ApfsDecompositions', 'ApfsDecompositionSequence', apfs_nfd, 'LongWord')
    mapping_table(lines, 'APFS: full case foldings (Unicode 9.0, C and F).',
                  'ApfsCaseFolds', 'ApfsCaseFoldSequence', apfs_folds, 'LongWord')
    class_table(lines, 'APFS: canonical combining classes other than 0 (Unicode 9.0).',
                'ApfsCombiningClasses', apfs_classes)
    lines.extend(['implementation', '', 'end.', ''])
    with open(OUTPUT, 'w', encoding='utf-8') as output:
        output.write('\n'.join(lines))
    print('HFS+: %d decompositions, %d class ranges, %d lower case entries; '
          'APFS: %d decompositions, %d case folds, %d class ranges' %
          (len(hfs_decompositions), len(ranges_of(hfs_classes)), len(lower_case), len(apfs_nfd),
           len(apfs_folds), len(ranges_of(apfs_classes))))


if __name__ == '__main__':
    main()
