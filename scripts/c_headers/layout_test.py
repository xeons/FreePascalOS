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

"""Two programs that print the same lines when a generated header agrees
with the Pascal declarations it was made from: one in C over the header,
one in Pascal over the declarations themselves, both built for the same
machine. They print

    constant NAME VALUE                         every constant
    record NAME size N                          every record
    field RECORD.FIELD offset N size N          every field

under the Pascal names, in the Pascal order, each inside the conditional
blocks it is declared in."""

import os

from .declarations import Conditional, Constant, Record
from .translation import c_condition

class LayoutTestWriter:
    def __init__(self, translation):
        self.translation = translation
        self.c_lines = []
        self.pascal_lines = []
        self.pascal_pointer_types = []

    def write(self, items):
        for item in items:
            if isinstance(item, Conditional):
                self.conditional(item)
            elif isinstance(item, Constant):
                self.constant(item)
            elif isinstance(item, Record):
                self.record(item)

    def conditional(self, conditional):
        if conditional.kind == 'if':
            self.c_lines.append('#if ' + c_condition(conditional))
            self.pascal_lines.append('{$%s %s}' % ('ifndef' if conditional.negated else 'ifdef', conditional.symbol))
        elif conditional.kind == 'else':
            self.c_lines.append('#else')
            self.pascal_lines.append('{$else}')
        else:
            self.c_lines.append('#endif')
            self.pascal_lines.append('{$endif}')

    def constant(self, constant):
        if isinstance(constant.value, str):
            self.c_lines.append('\tprint_string("%s", %s);' % (constant.name, constant.c_name))
            self.pascal_lines.append("  PrintString('%s', %s);" % (constant.name, constant.name))
        else:
            self.c_lines.append('\tPRINT_INTEGER("%s", %s);' % (constant.name, constant.c_name))
            self.pascal_lines.append("  WriteLn('constant %s ', %s);" % (constant.name, constant.name))

    def record(self, record):
        c_type = 'struct ' + self.translation.type_c_name(record.name)
        pointer_type = 'PLayout%d' % (len(self.pascal_pointer_types) + 1)
        self.pascal_pointer_types.append((pointer_type, record.name, self.current_pascal_conditions()))
        self.c_lines.append('\tPRINT_RECORD("%s", %s);' % (record.name, c_type))
        self.pascal_lines.append("  WriteLn('record %s size ', SizeOf(%s));" % (record.name, record.name))
        for item in record.items:
            if isinstance(item, Conditional):
                self.conditional(item)
                continue
            if not hasattr(item, 'field_type'):
                continue
            for field_name in item.names:
                c_name = self.translation.member_c_name(record.name, field_name, item.location)
                label = '%s.%s' % (record.name, field_name)
                self.c_lines.append('\tPRINT_FIELD("%s", %s, %s);' % (label, c_type, c_name))
                self.pascal_lines.append("  WriteLn('field %s offset ', PtrUInt(@%s(nil)^.%s), ' size ', "
                                         "SizeOf(%s(nil)^.%s));" % (label, pointer_type, field_name,
                                                                     pointer_type, field_name))

    def used_translations(self):
        """The used interfaces, each once, those they use first."""
        order = []

        def visit(translation):
            for used in translation.used:
                visit(used)
                if all(known.interface.name != used.interface.name for known in order):
                    order.append(used)
        visit(self.translation)
        return order

    def current_pascal_conditions(self):
        """The conditional directives open at this point, to declare the
        record's pointer type under them too."""
        opening = []
        for line in self.pascal_lines:
            if line.startswith('{$ifdef') or line.startswith('{$ifndef'):
                opening.append(line)
            elif line == '{$else}':
                directive, symbol = opening[-1][2:-1].split()
                opening[-1] = '{$%s %s}' % ('ifdef' if directive == 'ifndef' else 'ifndef', symbol)
            elif line == '{$endif}':
                opening.pop()
        return list(opening)

    def c_program(self):
        header = self.translation.interface.header
        return '\n'.join([
            '/* Written by scripts/make-c-headers.py layout-test: do not edit. */',
            '#include <stddef.h>',
            '#include <stdio.h>',
            '#include <%s>' % header,
            '',
            'static void print_integer(const char *name, int negative, long long value, unsigned long long bits) {',
            '\tif (negative)',
            '\t\tprintf("constant %s %lld\\n", name, value);',
            '\telse',
            '\t\tprintf("constant %s %llu\\n", name, bits);',
            '}',
            '',
            'static void print_string(const char *name, const char *value) {',
            '\tprintf("constant %s string ", name);',
            '\tfor (; *value; value++)',
            '\t\tprintf("%02x", (unsigned char)*value);',
            '\tprintf("\\n");',
            '}',
            '',
            '#define PRINT_INTEGER(name, value) \\',
            '\tprint_integer(name, (value) < 0, (long long)(value), (unsigned long long)(value))',
            '#define PRINT_RECORD(name, type) printf("record %s size %zu\\n", name, sizeof(type))',
            '#define PRINT_FIELD(name, type, member) \\',
            '\tprintf("field %s offset %zu size %zu\\n", name, offsetof(type, member), sizeof(((type *)0)->member))',
            '',
            'int main(void) {',
        ] + self.c_lines + ['\treturn 0;', '}', ''])

    def pascal_program(self):
        source = os.path.join(self.translation.root, self.translation.interface.source)
        if source.endswith('.inc'):
            declarations = ['{$include %s}' % os.path.join(self.translation.root, used.interface.source)
                            for used in self.used_translations()] + ['{$include %s}' % source]
        else:
            declarations = ['uses', '  %s;' % os.path.splitext(os.path.basename(source))[0]]
        types = ['type']
        for pointer_type, record_name, conditions in self.pascal_pointer_types:
            types += conditions + ['  %s = ^%s;' % (pointer_type, record_name)] + ['{$endif}'] * len(conditions)
        return '\n'.join([
            '{ Written by scripts/make-c-headers.py layout-test: do not edit. }',
            'program AbiLayout;',
            '',
            '{$mode objfpc}',
            '',
        ] + declarations + [''] + (types if self.pascal_pointer_types else []) + [
            '',
            'procedure PrintString(const Name: AnsiString; const Value: AnsiString);',
            'var',
            '  Index: Integer;',
            'begin',
            "  Write('constant ', Name, ' string ');",
            '  for Index := 1 to Length(Value) do',
            '    Write(LowerCase(HexStr(Ord(Value[Index]), 2)));',
            '  WriteLn;',
            'end;',
            '',
        ] + self.pascal_parts() + ['end.', ''])

    def pascal_parts(self):
        """The checks in procedures of at most PASCAL_PART_LINES lines
        each (FPC refuses one main block with thousands of WriteLn
        calls: "Procedure too complex"), split only outside conditional
        directives, then a main block calling them in order."""
        parts = [[]]
        depth = 0
        for line in self.pascal_lines:
            if depth == 0 and len(parts[-1]) >= PASCAL_PART_LINES:
                parts.append([])
            parts[-1].append(line)
            if line.startswith('{$ifdef') or line.startswith('{$ifndef'):
                depth += 1
            elif line.startswith('{$endif'):
                depth -= 1
        lines = []
        for number, part in enumerate(parts, 1):
            lines += ['procedure PrintPart%d;' % number, 'begin'] + part + ['end;', '']
        return lines + ['begin'] + ['  PrintPart%d;' % number for number in range(1, len(parts) + 1)]


# Lines of checks in one generated Pascal procedure.
PASCAL_PART_LINES = 1000


def write_layout_test(translation, c_path, pascal_path):
    writer = LayoutTestWriter(translation)
    writer.write(translation.items)
    for path, text in ((c_path, writer.c_program()), (pascal_path, writer.pascal_program())):
        directory = os.path.dirname(path)
        if directory:
            os.makedirs(directory, exist_ok=True)
        with open(path, 'w', encoding='utf-8') as program_file:
            program_file.write(text)
