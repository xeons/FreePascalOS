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

"""Writes libjavascript's Unicode property tables
(userland/lib/javascript/Js.UnicodePropertyData.pas) from the Unicode
Character Database, for the regular expressions' \\p escapes, case
folding and the identifiers' ID_Start and ID_Continue, and its text
tables (Js.UnicodeTextData.pas: normalization and full case mapping).

The UCD files are downloaded into DIRECTORY (default
~/Downloads/sources/unicode-<version>) when they are not there yet:

    unicode-properties.py [DIRECTORY]

Run it again only to move to another Unicode version (the version
test262 is generated from). The tables are code point ranges written
as compact text (Js.UnicodeProperties reads them): each number is a
little-endian run of 5-bit digits, a character from '0' (48) on, with
32 added to every digit but the last.
"""

import os
import sys
import urllib.request

UNICODE_VERSION = '17.0.0'
UCD_URL = 'https://www.unicode.org/Public/%s/ucd/' % UNICODE_VERSION
EMOJI_URL = 'https://www.unicode.org/Public/%s/emoji/' % UNICODE_VERSION
USER_AGENT = 'FreePascalOS-build/1.0 (unicode properties)'
UCD_FILES = ['UnicodeData.txt', 'PropList.txt', 'DerivedCoreProperties.txt', 'extracted/DerivedGeneralCategory.txt',
             'extracted/DerivedBinaryProperties.txt', 'DerivedNormalizationProps.txt', 'emoji/emoji-data.txt',
             'Scripts.txt', 'ScriptExtensions.txt', 'PropertyValueAliases.txt', 'PropertyAliases.txt',
             'CaseFolding.txt', 'SpecialCasing.txt']
EMOJI_FILES = ['emoji-sequences.txt', 'emoji-zwj-sequences.txt']
OUTPUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'userland', 'lib', 'javascript',
                      'Js.UnicodePropertyData.pas')
TEXT_OUTPUT = os.path.join(os.path.dirname(OUTPUT), 'Js.UnicodeTextData.pas')

# ECMA-262, table "Binary Unicode property aliases and their canonical
# property names": the binary properties a \p escape may name. Any,
# ASCII and Assigned are computed by Js.UnicodeProperties.
BINARY_PROPERTIES = [
    'ASCII_Hex_Digit', 'Alphabetic', 'Bidi_Control', 'Bidi_Mirrored', 'Case_Ignorable', 'Cased',
    'Changes_When_Casefolded', 'Changes_When_Casemapped', 'Changes_When_Lowercased', 'Changes_When_NFKC_Casefolded',
    'Changes_When_Titlecased', 'Changes_When_Uppercased', 'Dash', 'Default_Ignorable_Code_Point', 'Deprecated',
    'Diacritic', 'Emoji', 'Emoji_Component', 'Emoji_Modifier', 'Emoji_Modifier_Base', 'Emoji_Presentation',
    'Extended_Pictographic', 'Extender', 'Grapheme_Base', 'Grapheme_Extend', 'Hex_Digit', 'IDS_Binary_Operator',
    'IDS_Trinary_Operator', 'ID_Continue', 'ID_Start', 'Ideographic', 'Join_Control', 'Logical_Order_Exception',
    'Lowercase', 'Math', 'Noncharacter_Code_Point', 'Pattern_Syntax', 'Pattern_White_Space', 'Quotation_Mark',
    'Radical', 'Regional_Indicator', 'Sentence_Terminal', 'Soft_Dotted', 'Terminal_Punctuation',
    'Unified_Ideograph', 'Uppercase', 'Variation_Selector', 'White_Space', 'XID_Continue', 'XID_Start']
COMPUTED_BINARY_PROPERTIES = ['Any', 'ASCII', 'Assigned']
BINARY_SOURCES = ['PropList.txt', 'DerivedCoreProperties.txt', 'DerivedBinaryProperties.txt',
                  'DerivedNormalizationProps.txt', 'emoji-data.txt']

# ECMA-262, table "Binary Unicode properties of strings".
STRING_PROPERTIES = ['Basic_Emoji', 'Emoji_Keycap_Sequence', 'RGI_Emoji_Modifier_Sequence',
                     'RGI_Emoji_Flag_Sequence', 'RGI_Emoji_Tag_Sequence', 'RGI_Emoji_ZWJ_Sequence']

GENERAL_CATEGORIES = ['Lu', 'Ll', 'Lt', 'Lm', 'Lo', 'Mn', 'Mc', 'Me', 'Nd', 'Nl', 'No', 'Pc', 'Pd', 'Ps', 'Pe',
                      'Pi', 'Pf', 'Po', 'Sm', 'Sc', 'Sk', 'So', 'Zs', 'Zl', 'Zp', 'Cc', 'Cf', 'Cs', 'Co', 'Cn']

DIGITS = 32


def fetch(directory):
    os.makedirs(directory, exist_ok=True)
    wanted = [(UCD_URL + name, os.path.basename(name)) for name in UCD_FILES]
    wanted += [(EMOJI_URL + name, name) for name in EMOJI_FILES]
    for url, name in wanted:
        path = os.path.join(directory, name)
        if os.path.exists(path):
            continue
        request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
        with urllib.request.urlopen(request) as response, open(path, 'wb') as output:
            output.write(response.read())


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


def merge(ranges):
    merged = []
    for first, last in sorted(ranges):
        if merged and first <= merged[-1][1] + 1:
            merged[-1][1] = max(merged[-1][1], last)
        else:
            merged.append([first, last])
    return merged


def encode_number(value, out):
    while True:
        digit = value % DIGITS
        value //= DIGITS
        if value:
            out.append(chr(48 + DIGITS + digit))
        else:
            out.append(chr(48 + digit))
            return


def encode_ranges(ranges):
    """Pairs: the gap after the previous range's end, the length minus one."""
    out = []
    following = 0
    for first, last in merge(ranges):
        encode_number(first - following, out)
        encode_number(last - first, out)
        following = last + 1
    return ''.join(out)


def encode_mapping(pairs):
    """Pairs of code point (as the step from the previous one) and the
    signed difference to its mapping (zigzag)."""
    out = []
    previous = -1
    for code, mapped in sorted(pairs):
        encode_number(code - previous - 1, out)
        difference = mapped - code
        encode_number(difference * 2 if difference >= 0 else -difference * 2 - 1, out)
        previous = code
    return ''.join(out)


def encode_sequences(sequences):
    """Sorted sequences: how many code points are shared with the one
    before, how many follow, then those."""
    out = []
    previous = []
    for sequence in sorted(sequences):
        shared = 0
        while shared < min(len(previous), len(sequence)) and previous[shared] == sequence[shared]:
            shared += 1
        encode_number(shared, out)
        encode_number(len(sequence) - shared, out)
        for code in sequence[shared:]:
            encode_number(code, out)
        previous = sequence
    return ''.join(out)


def read_tables(directory):
    sets = {}
    path = lambda name: os.path.join(directory, name)

    categories = {category: [] for category in GENERAL_CATEGORIES}
    for fields in data_lines(path('DerivedGeneralCategory.txt')):
        categories[fields[1]].append(code_range(fields[0]))
    for category in GENERAL_CATEGORIES:
        if category != 'Cn':
            sets['gc:' + category] = categories[category]

    binary = {name: [] for name in BINARY_PROPERTIES}
    for source in BINARY_SOURCES:
        for fields in data_lines(path(source)):
            if len(fields) == 2 and fields[1] in binary:
                binary[fields[1]].append(code_range(fields[0]))
    for name in BINARY_PROPERTIES:
        if not binary[name]:
            sys.exit('no code points for ' + name)
        sets['bin:' + name] = binary[name]

    general_category_values = []
    script_values = []
    script_short_names = {}
    for fields in data_lines(path('PropertyValueAliases.txt')):
        if fields[0] == 'gc':
            general_category_values.append(fields[1:])
        elif fields[0] == 'sc':
            script_values.append(fields[1:])
            script_short_names[fields[2]] = fields[1]
    with open(path('PropertyValueAliases.txt'), encoding='utf-8') as source:
        groups = {}
        for line in source:
            if line.startswith('gc ;') and '#' in line:
                short = line.split(';')[1].strip()
                groups[short] = line.split('#', 1)[1].replace('|', ' ').split()

    scripts = {}
    for fields in data_lines(path('Scripts.txt')):
        scripts.setdefault(script_short_names[fields[1]], []).append(code_range(fields[0]))
    extended = []
    extensions = {}
    for fields in data_lines(path('ScriptExtensions.txt')):
        extended.append(code_range(fields[0]))
        for short in fields[1].split():
            extensions.setdefault(short, []).append(code_range(fields[0]))
    for short, ranges in scripts.items():
        sets['sc:' + short] = ranges
    for short, ranges in extensions.items():
        sets['scx:' + short] = ranges
    sets['scx-listed'] = extended

    string_singles = {name: [] for name in STRING_PROPERTIES}
    string_sequences = {name: [] for name in STRING_PROPERTIES}
    for name in EMOJI_FILES:
        for fields in data_lines(path(name)):
            kind = fields[1]
            if kind not in string_singles:
                continue
            if ' ' in fields[0]:
                string_sequences[kind].append(tuple(int(code, 16) for code in fields[0].split()))
            else:
                string_singles[kind].append(code_range(fields[0]))
    for name in STRING_PROPERTIES:
        sets['str:' + name] = string_singles[name]

    folding = []
    for fields in data_lines(path('CaseFolding.txt')):
        if fields[1] in ('C', 'S'):
            folding.append((int(fields[0], 16), int(fields[2], 16)))

    multiple_uppercase = set()
    for fields in data_lines(path('SpecialCasing.txt')):
        if len(fields) >= 5 and fields[4]:
            continue  # conditional mappings
        if len(fields[3].split()) > 1:
            multiple_uppercase.add(int(fields[0], 16))
    uppercase = []
    for fields in data_lines(path('UnicodeData.txt')):
        code = int(fields[0], 16)
        if fields[12] and code not in multiple_uppercase:
            upper = int(fields[12], 16)
            if upper != code and not (code >= 128 and upper < 128):
                uppercase.append((code, upper))

    return {
        'sets': sets,
        'general_category_values': general_category_values,
        'general_category_groups': groups,
        'script_values': script_values,
        'string_sequences': string_sequences,
        'folding': folding,
        'uppercase': uppercase,
    }


def pascal_text(text, indent='    '):
    """A long text as concatenated Pascal literals."""
    pieces = [text[index:index + 100] for index in range(0, len(text), 100)] or ['']
    return (' +\n' + indent).join("'" + piece + "'" for piece in pieces)


def pascal_numbers(items, indent='    '):
    return pascal_strings(items, indent, quote='')


def pascal_strings(items, indent='    ', quote="'"):
    lines = []
    line = ''
    for item in items:
        piece = quote + str(item) + quote + ', '
        if len(line) + len(piece) > 110:
            lines.append(line.rstrip())
            line = ''
        line += piece
    lines.append(line.rstrip().rstrip(','))
    return ('\n' + indent).join(lines)


HEADER = '''{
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

(*
  Unicode %(version)s property tables for the regular expressions, written
  by scripts/unicode-properties.py from the Unicode Character Database
  (do not edit). Js.UnicodeProperties reads them; the encoding is
  described there.
*)
unit Js.UnicodePropertyData;

{$mode objfpc}{$H+}

interface

const
  UnicodeDataVersion = '%(version)s';
'''


def write_unit(tables):
    sets = tables['sets']
    names = sorted(sets)
    offsets = []
    data = []
    position = 0
    for name in names:
        encoded = encode_ranges(sets[name])
        offsets.append(position)
        data.append(encoded)
        position += len(encoded)
    offsets.append(position)

    general_values = []
    for fields in tables['general_category_values']:
        short = fields[0]
        members = tables['general_category_groups'].get(short, [short])
        general_values.append(' '.join(fields) + ':' + ' '.join(members))
    script_values = [' '.join(fields) for fields in tables['script_values']]

    sequence_names = STRING_PROPERTIES
    sequence_data = []
    sequence_offsets = []
    position = 0
    for name in sequence_names:
        encoded = encode_sequences(tables['string_sequences'][name])
        sequence_offsets.append(position)
        sequence_data.append(encoded)
        position += len(encoded)
    sequence_offsets.append(position)

    out = [HEADER % {'version': UNICODE_VERSION}]
    out.append('''  { The sets of code points by name (sorted): gc:<category> (Cn is
    computed), bin:<binary property>, sc:<script>, scx:<script> (the
    code points ScriptExtensions.txt gives that script), scx-listed
    (every code point ScriptExtensions.txt lists), str:<property of
    strings> (its single code points). The set of entry N is
    PropertySetData from PropertySetOffsets[N] to [N + 1]. }
''')
    out.append('  PropertySetCount = %d;\n' % len(names))
    out.append('  PropertySetNames: array[0..%d] of string = (\n    %s);\n' % (len(names) - 1, pascal_strings(names)))
    out.append('  PropertySetOffsets: array[0..%d] of LongInt = (\n    %s);\n' % (
        len(offsets) - 1, pascal_numbers(offsets)))
    out.append('  PropertySetData: PChar =\n    %s;\n\n' % pascal_text(''.join(data)))

    out.append('''  { General_Category values (PropertyValueAliases.txt): the short
    name and the other names, then the categories it stands for. }
''')
    out.append('  GeneralCategoryValues: array[0..%d] of string = (\n    %s);\n\n' % (
        len(general_values) - 1, pascal_strings(general_values)))
    out.append('''  { Script values: the short name (the set's), then the other names. }
''')
    out.append('  ScriptValues: array[0..%d] of string = (\n    %s);\n\n' % (
        len(script_values) - 1, pascal_strings(script_values)))
    out.append('''  { The binary properties a \\p escape may name: the canonical name,
    then its aliases (PropertyAliases.txt). }
''')
    aliases = {}
    for fields in data_lines(os.path.join(DIRECTORY, 'PropertyAliases.txt')):
        if len(fields) >= 2:
            aliases[fields[1]] = [fields[0]] + fields[2:]
    binary_names = []
    for name in sorted(BINARY_PROPERTIES + COMPUTED_BINARY_PROPERTIES):
        others = [alias for alias in aliases.get(name, []) if alias != name]
        binary_names.append(' '.join([name] + others))
    out.append('  BinaryPropertyNames: array[0..%d] of string = (\n    %s);\n\n' % (
        len(binary_names) - 1, pascal_strings(binary_names)))

    out.append('''  { The properties of strings (the v flag): their sequences of more
    than one code point, in StringPropertySequences from the offset on.
    Each sequence: how many code points it shares with the one before,
    how many follow, then those code points. }
''')
    out.append('  StringPropertyNames: array[0..%d] of string = (\n    %s);\n' % (
        len(sequence_names) - 1, pascal_strings(sequence_names)))
    out.append('  StringPropertySequenceOffsets: array[0..%d] of LongInt = (\n    %s);\n' % (
        len(sequence_offsets) - 1, pascal_numbers(sequence_offsets)))
    out.append('  StringPropertySequences: PChar =\n    %s;\n\n' % pascal_text(''.join(sequence_data)))

    out.append('''  { Simple case folding (CaseFolding.txt, statuses C and S): each
    code point as the step from the one before (less one), then the
    difference to its folding, zigzag (even: +n * 2, odd: -n * 2 - 1). }
''')
    out.append('  SimpleCaseFolding: PChar =\n    %s;\n\n' % pascal_text(encode_mapping(tables['folding'])))
    out.append('''  { The case canonicalization without the u flag: the code points
    whose uppercase is one other code point, not ASCII for one outside
    ASCII (encoded as SimpleCaseFolding). }
''')
    out.append('  SingleUppercase: PChar =\n    %s;\n\n' % pascal_text(encode_mapping(tables['uppercase'])))
    out.append('implementation\n\nend.\n')
    with open(OUTPUT, 'w', encoding='utf-8') as output:
        output.write(''.join(out))


def read_text_tables(directory):
    path = lambda name: os.path.join(directory, name)
    classes = []
    decompositions = []
    lower = {}
    upper = {}
    for fields in data_lines(path('UnicodeData.txt')):
        code = int(fields[0], 16)
        if fields[3] != '0':
            classes.append((code, int(fields[3])))
        if fields[5]:
            parts = fields[5].split()
            compatible = parts[0].startswith('<')
            if compatible:
                parts = parts[1:]
            decompositions.append((code, compatible, [int(part, 16) for part in parts]))
        if fields[13]:
            lower[code] = [int(fields[13], 16)]
        if fields[12]:
            upper[code] = [int(fields[12], 16)]
    for fields in data_lines(path('SpecialCasing.txt')):
        if len(fields) >= 5 and fields[4]:
            continue  # conditional mappings: Final_Sigma and the languages'
        code = int(fields[0], 16)
        lower[code] = [int(part, 16) for part in fields[1].split()]
        upper[code] = [int(part, 16) for part in fields[3].split()]
    exclusions = []
    for fields in data_lines(path('DerivedNormalizationProps.txt')):
        if len(fields) == 2 and fields[1] == 'Full_Composition_Exclusion':
            exclusions.append(code_range(fields[0]))
    return {
        'classes': classes,
        'decompositions': decompositions,
        'exclusions': exclusions,
        'lower': sorted((code, parts) for code, parts in lower.items() if parts != [code]),
        'upper': sorted((code, parts) for code, parts in upper.items() if parts != [code]),
    }


def encode_classes(classes):
    """Runs of consecutive code points of one class: the gap after the
    previous run, the length minus one, the class."""
    runs = []
    for code, value in classes:
        if runs and runs[-1][1] == code - 1 and runs[-1][2] == value:
            runs[-1][1] = code
        else:
            runs.append([code, code, value])
    out = []
    following = 0
    for first, last, value in runs:
        encode_number(first - following, out)
        encode_number(last - first, out)
        encode_number(value, out)
        following = last + 1
    return ''.join(out)


def encode_decompositions(decompositions):
    """The step from the previous code point (less one), the count of
    parts times two plus one for a compatibility mapping, the parts."""
    out = []
    previous = -1
    for code, compatible, parts in decompositions:
        encode_number(code - previous - 1, out)
        encode_number(len(parts) * 2 + (1 if compatible else 0), out)
        for part in parts:
            encode_number(part, out)
        previous = code
    return ''.join(out)


def encode_full_mappings(mappings):
    """The step from the previous code point (less one), the count of
    code points mapped to, each as its difference to the code point
    (zigzag)."""
    out = []
    previous = -1
    for code, parts in mappings:
        encode_number(code - previous - 1, out)
        encode_number(len(parts), out)
        for part in parts:
            difference = part - code
            encode_number(difference * 2 if difference >= 0 else -difference * 2 - 1, out)
        previous = code
    return ''.join(out)


TEXT_HEADER = HEADER.split('(*')[0] + '''(*
  Unicode %(version)s text tables: normalization (canonical combining
  classes, decompositions, composition exclusions) and the full case
  mappings, written by scripts/unicode-properties.py from the Unicode
  Character Database (do not edit). Js.Normalization and Js.CaseMapping
  read them; numbers are encoded as in Js.UnicodePropertyData.
*)
unit Js.UnicodeTextData;

{$mode objfpc}{$H+}

interface

const
'''


def write_text_unit(tables):
    out = [TEXT_HEADER % {'version': UNICODE_VERSION}]
    out.append('''  { Canonical combining classes other than 0: runs of code points of
    one class, each the gap after the run before, its length less one
    and the class. }
''')
    out.append('  CombiningClassData: PChar =\n    %s;\n\n' % pascal_text(encode_classes(tables['classes'])))
    out.append('''  { Decomposition mappings (Hangul syllables are computed): each code
    point as the step from the one before (less one), the count of parts
    times two plus one for a compatibility mapping, then the parts. }
''')
    out.append('  DecompositionData: PChar =\n    %s;\n\n' % pascal_text(
        encode_decompositions(tables['decompositions'])))
    out.append('''  { Full_Composition_Exclusion, as code point ranges. }
''')
    out.append('  CompositionExclusionData: PChar =\n    %s;\n\n' % pascal_text(
        encode_ranges(tables['exclusions'])))
    out.append('''  { The full lowercase and uppercase mappings without conditions
    (UnicodeData.txt and SpecialCasing.txt): each code point as the step
    from the one before (less one), the count of code points it maps
    to, then each as its difference to the code point (zigzag). }
''')
    out.append('  LowercaseData: PChar =\n    %s;\n\n' % pascal_text(encode_full_mappings(tables['lower'])))
    out.append('  UppercaseData: PChar =\n    %s;\n\n' % pascal_text(encode_full_mappings(tables['upper'])))
    out.append('implementation\n\nend.\n')
    with open(TEXT_OUTPUT, 'w', encoding='utf-8') as output:
        output.write(''.join(out))


if __name__ == '__main__':
    DIRECTORY = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
        '~/Downloads/sources/unicode-' + UNICODE_VERSION)
    fetch(DIRECTORY)
    write_unit(read_tables(DIRECTORY))
    write_text_unit(read_text_tables(DIRECTORY))
