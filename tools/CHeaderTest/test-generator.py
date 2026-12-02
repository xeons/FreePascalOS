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

"""The header generator's refusals and rules (make c-header-example-test):
what it cannot translate stops it, a skipped declaration is left out, a
stale table entry is an error, two declarations may not share a C name
outside the two branches of an {$ifdef}, and constants keep Free Pascal's
64-bit values in C.

    test-generator.py SCRATCH-DIRECTORY
"""

import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(ROOT, 'scripts'))

from c_headers import TranslationError  # noqa: E402
from c_headers.header_writer import HeaderWriter  # noqa: E402
from c_headers.interfaces import Interface  # noqa: E402
from c_headers.translation import Translation  # noqa: E402

SCRATCH_DIRECTORY = None


def translate(source, **interface_settings):
    path = os.path.join(SCRATCH_DIRECTORY, 'Example.inc')
    with open(path, 'w', encoding='utf-8') as source_file:
        source_file.write(source)
    settings = dict(name='test', source=path, header='test.h', summary='A test.', constant_prefix='T_',
                    type_prefix='t_', routine_prefix='t_')
    settings.update(interface_settings)
    return Translation(Interface(**settings), SCRATCH_DIRECTORY)


def header_of(source, **interface_settings):
    return HeaderWriter(translate(source, **interface_settings)).write()


class Refusals(unittest.TestCase):
    def assert_refused(self, source, message, **interface_settings):
        with self.assertRaises(TranslationError) as raised:
            translate(source, **interface_settings)
        self.assertIn(message, str(raised.exception))
        self.assertIn('Example.inc:', str(raised.exception))

    def test_enumeration(self):
        self.assert_refused('type TColour = (Red, Green);', 'enumeration TColour')

    def test_set(self):
        self.assert_refused('type TColours = set of Byte;', 'set TColours')

    def test_typed_constant(self):
        self.assert_refused('const Limit: LongWord = 3;', 'typed constant Limit')

    def test_variable(self):
        self.assert_refused('var Count: LongWord;', "'var' is not supported")

    def test_type_of_mode_dependent_size(self):
        self.assert_refused('type TThing = record Count: Integer; end;', 'no fixed C equivalent')

    def test_variant_record(self):
        self.assert_refused('type TThing = record case Byte of 0: (A: Byte); end;', 'variant record')

    def test_unknown_type(self):
        self.assert_refused('type TThing = record Other: TMissing; end;', 'unknown type TMissing')

    def test_function_call_in_constant(self):
        self.assert_refused('const Size = SizeOf(LongWord);', 'SizeOf(...) is not supported')

    def test_routine_not_cdecl(self):
        self.assert_refused('function Twice(Value: LongInt): LongInt; stdcall;', 'not cdecl')

    def test_const_record_parameter(self):
        self.assert_refused('type TPoint = record X: LongInt; end;\n'
                            'procedure Show(const Point: TPoint); cdecl;', 'const record parameter')

    def test_unknown_directive(self):
        self.assert_refused('{$define Something}\nconst A = 1;', 'is not understood')

    def test_unknown_condition_symbol(self):
        self.assert_refused('const\n{$ifdef WINDOWS}\n  A = 1;\n{$endif}', 'has no C condition')

    def test_reserved_word(self):
        self.assert_refused('type TThing = record Default: LongWord; end;', 'which C reserves')

    def test_two_names_for_one_c_name(self):
        self.assert_refused('const FooBar = 1; FOOBar = 2;', 'both become T_FOO_BAR')

    def test_stale_skip(self):
        self.assert_refused('const A = 1;', 'skipped names not declared: Gone', skipped={'Gone': 'test'})

    def test_stale_rename(self):
        self.assert_refused('const A = 1;', 'renamed Gone is not declared', renamed={'Gone': 'T_GONE'})

    def test_stale_member(self):
        self.assert_refused('type TThing = record A: LongWord; end;', 'member TThing.B is not declared',
                            members={'TThing.B': ('b', None)})

    def test_pointer_type_for_a_small_field(self):
        self.assert_refused('type TThing = record A: LongWord; end;', 'only if it is pointer-sized',
                            members={'TThing.A': (None, 'void *')})


class Rules(unittest.TestCase):
    def test_skipped_declarations_are_left_out(self):
        header = header_of('type TColour = (Red, Green);\nconst Kept = 1;\n'
                           'function Hidden(A: LongInt): LongInt; register;',
                           skipped={'TColour': 'an enumeration', 'Hidden': 'not for C'})
        self.assertIn('#define T_KEPT 1', header)
        self.assertNotIn('colour', header.lower())
        self.assertNotIn('hidden', header.lower())

    def test_branches_may_share_a_name(self):
        header = header_of('const\n{$ifdef CPUAARCH64}\n  Size = 16;\n{$else}\n  Size = 64;\n{$endif}')
        self.assertIn('#if defined(__aarch64__)\n#define T_SIZE 16\n#else\n#define T_SIZE 64\n#endif', header)

    def test_wide_values(self):
        translation = translate('const Big = 1 shl 40; Top = LongWord(1) shl 31; Lowest = Low(Int64);\n'
                                '  Mask = not $FF; Most = QWord($FFFFFFFFFFFFFFFF);')
        values = {name: constant.value for name, constant in translation.constants.items()}
        self.assertEqual(values, {'Big': 1 << 40, 'Top': 1 << 31, 'Lowest': -(1 << 63), 'Mask': -256,
                                  'Most': (1 << 64) - 1})
        texts = {name: constant.c_text for name, constant in translation.constants.items()}
        self.assertEqual(texts['Big'], '(((int64_t)1) << 40)')
        self.assertEqual(texts['Top'], '(((uint32_t)1) << 31)')
        self.assertEqual(texts['Lowest'], 'INT64_MIN')

    def test_names_in_comments(self):
        header = header_of('const\n  { Twice FirstValue, once Lone. }\n  FirstValue = 1;\n  Lone = 2;')
        self.assertIn('/* Twice T_FIRST_VALUE, once Lone. */', header)

    def test_records_and_routines(self):
        header = header_of('type\n  THandle = type Pointer;\n  TPair = packed record\n    A, B: Byte;\n'
                           '    Rest: array[0..2, 0..3] of Word;\n  end;\n  PPair = ^TPair;\n'
                           'function MakePair(Count: SizeUInt; var Pair: TPair; Next: PPair): THandle; cdecl;\n'
                           'procedure Log(Text: PChar); cdecl; varargs;')
        self.assertIn('typedef struct t_handle_object *t_handle;', header)
        self.assertIn('struct __attribute__((packed)) t_pair {\n\tuint8_t a;\n\tuint8_t b;\n'
                      '\tuint16_t rest[3][4];\n};', header)
        self.assertIn('t_handle t_make_pair(size_t count, struct t_pair *pair, struct t_pair *next);', header)
        self.assertIn('void t_log(char *text, ...);', header)
        self.assertIn('extern "C" {', header)


def main():
    global SCRATCH_DIRECTORY
    if len(sys.argv) != 2:
        sys.stderr.write(__doc__)
        return 2
    SCRATCH_DIRECTORY = os.path.abspath(sys.argv[1])
    os.makedirs(SCRATCH_DIRECTORY, exist_ok=True)
    result = unittest.main(argv=[sys.argv[0]], exit=False, verbosity=1).result
    return 0 if result.wasSuccessful() else 1


if __name__ == '__main__':
    sys.exit(main())
