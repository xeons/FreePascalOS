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

"""Writes userland/lib/system/Sys.KeyboardCompositionData.pas, the tables
the keyboard layouts' dead keys and Caps Lock use, from the Unicode
Character Database of this Python (its unicodedata module):

    keyboard-compositions.py [OUTPUT]

- compositions: every letter whose canonical decomposition is another
  letter and one of the combining accents a dead key types (grave,
  acute, circumflex, tilde, macron, breve, dot above, diaeresis, ring,
  double acute, caron, cedilla, ogonek), as (spacing accent, base,
  composed);
- case pairs: the letters of the Latin, Greek, Cyrillic and Armenian
  blocks and Latin Extended Additional and Greek Extended with a simple
  uppercase mapping of one code point, as (lower, upper).
"""

import os
import sys
import unicodedata

# The combining accent of each dead key, and the spacing accent the
# layouts' dead keys are written with (what the key gives with Space).
DEAD_ACCENTS = {
    0x0300: 0x0060,  # grave
    0x0301: 0x00B4,  # acute (and Greek tonos)
    0x0302: 0x005E,  # circumflex
    0x0303: 0x007E,  # tilde
    0x0304: 0x00AF,  # macron
    0x0306: 0x02D8,  # breve
    0x0307: 0x02D9,  # dot above
    0x0308: 0x00A8,  # diaeresis (and Greek dialytika)
    0x030A: 0x02DA,  # ring above
    0x030B: 0x02DD,  # double acute
    0x030C: 0x02C7,  # caron
    0x0327: 0x00B8,  # cedilla
    0x0328: 0x02DB,  # ogonek
}

CASE_RANGES = [(0x0041, 0x058F), (0x1E00, 0x1FFF)]

HEADER = """{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Written by scripts/keyboard-compositions.py from the Unicode Character
  Database (Unicode %s); do not edit.

  What a dead key's accent makes of a letter (KeyboardCompositions:
  spacing accent, base letter, composed letter), and the letters' simple
  case pairs (KeyboardCasePairs: lower, upper) for Caps Lock.
}
unit Sys.KeyboardCompositionData;

{$mode objfpc}

interface

type
  TKeyboardCompositionEntry = array[0..2] of LongWord;
  TKeyboardCasePair = array[0..1] of LongWord;

const
"""


def compositions():
    entries = []
    for code_point in range(0x00A0, 0x2000):
        decomposition = unicodedata.decomposition(chr(code_point))
        if not decomposition or decomposition.startswith('<'):
            continue
        parts = [int(part, 16) for part in decomposition.split()]
        if len(parts) != 2 or parts[1] not in DEAD_ACCENTS:
            continue
        if not unicodedata.category(chr(parts[0])).startswith('L'):
            continue
        entries.append((DEAD_ACCENTS[parts[1]], parts[0], code_point))
    entries.sort()
    return entries


def case_pairs():
    pairs = []
    for first, last in CASE_RANGES:
        for code_point in range(first, last + 1):
            character = chr(code_point)
            if unicodedata.category(character) != 'Ll':
                continue
            upper = character.upper()
            if len(upper) != 1 or upper == character or unicodedata.category(upper) != 'Lu':
                continue
            pairs.append((code_point, ord(upper)))
    return pairs


def table(name, type_name, rows, per_line):
    lines = [f"  {name}Count = {len(rows)};",
             f"  {name}: array[0..{len(rows) - 1}] of {type_name} = ("]
    cells = ['(' + ', '.join(f"${value:04X}" for value in row) + ')' for row in rows]
    for start in range(0, len(cells), per_line):
        chunk = ', '.join(cells[start:start + per_line])
        last = start + per_line >= len(cells)
        lines.append('    ' + chunk + (');' if last else ','))
    return '\n'.join(lines)


def main():
    output = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'userland', 'lib', 'system',
        'Sys.KeyboardCompositionData.pas')
    text = HEADER % unicodedata.unidata_version
    text += table('KeyboardCompositions', 'TKeyboardCompositionEntry', compositions(), 4) + '\n'
    text += table('KeyboardCasePairs', 'TKeyboardCasePair', case_pairs(), 6) + '\n'
    text += '\nimplementation\n\nend.\n'
    with open(output, 'w', encoding='utf-8') as stream:
        stream.write(text)
    print(f"{output}: written")


if __name__ == '__main__':
    main()
