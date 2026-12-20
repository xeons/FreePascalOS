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

"""A header's declarations resolved for C: every constant's value and C
name, every type's C spelling, and C declarations of fields, parameters and
results. The header writer and the layout test both work from it."""

import os
import re

from . import TranslationError
from . import expressions
from . import names
from .declarations import (ArrayType, Conditional, Constant, NamedType, OpaqueHandle, PointerAlias, PointerType,
                           Record, Routine, TypeAlias, parse_declarations)
from .pascal_source import tokenize_file

# Free Pascal's fixed-size types and their C spelling. Integer and the
# like are left out: their size depends on the compiler mode.
BASIC_TYPES = {
    'byte': 'uint8_t',
    'shortint': 'int8_t',
    'word': 'uint16_t',
    'smallint': 'int16_t',
    'longword': 'uint32_t',
    'cardinal': 'uint32_t',
    'dword': 'uint32_t',
    'longint': 'int32_t',
    'qword': 'uint64_t',
    'uint64': 'uint64_t',
    'int64': 'int64_t',
    'char': 'char',
    'ansichar': 'char',
    'boolean': 'bool',
    'single': 'float',
    'double': 'double',
    'pointer': 'void *',
    'ptruint': 'uintptr_t',
    'ptrint': 'intptr_t',
    'sizeuint': 'size_t',
    'pchar': 'char *',
    'pansichar': 'char *',
    'ppchar': 'char **',
}

# The Pascal types a field may be given a C pointer type for (an address
# passed as a QWord): they are pointer-sized on every target.
POINTER_SIZED_TYPES = ('qword', 'uint64', 'int64', 'pointer', 'ptruint', 'ptrint', 'pchar', 'pansichar', 'ppchar')

# The Free Pascal symbols {$ifdef} may test, as C conditions.
CONDITION_SYMBOLS = {
    'CPUAARCH64': 'defined(__aarch64__)',
    'CPUX86_64': 'defined(__x86_64__)',
    'CPUAMD64': 'defined(__x86_64__)',
}


def c_condition(conditional):
    if conditional.symbol not in CONDITION_SYMBOLS:
        raise TranslationError(conditional.location, 'symbol %s has no C condition' % conditional.symbol)
    condition = CONDITION_SYMBOLS[conditional.symbol]
    return '!' + condition if conditional.negated else condition


def paths_exclusive(first, second):
    """Whether two condition paths can never hold at once (a symbol tested
    one way in one and the other way in the other)."""
    first_tests = dict(first)
    return any(symbol in first_tests and first_tests[symbol] != negated for symbol, negated in second)


def declarator(base, name):
    """A C declaration of name with base type spelling base."""
    if not name:
        return base
    return base + name if base.endswith('*') else base + ' ' + name


class Translation:
    def __init__(self, interface, root):
        self.interface = interface
        self.root = root
        self.included_files = []
        self.used = [Translation(used, root) for used in interface.uses]
        tokens = tokenize_file(os.path.join(root, interface.source), self.included_files)
        self.items = parse_declarations(tokens, interface.skipped)
        self.constants = {}
        self.constant_kinds = {}
        self.values = {}
        self.types = {}
        self.c_names = {}
        for used in self.used:
            self.know_declarations_of(used)
        self.resolve()

    def know_declarations_of(self, used):
        """The constants and records of a used interface, referred to by
        their C names there (its header is included)."""
        self.constants.update(used.constants)
        self.constant_kinds.update(used.constant_kinds)
        self.values.update(used.values)
        for name, (kind, declaration) in used.types.items():
            if kind == 'foreign':
                self.types[name] = (kind, declaration)
            elif kind == 'record':
                self.types[name] = ('foreign', 'struct ' + used.type_c_name(name))
            else:
                self.types[name] = ('foreign', used.c_spelling(NamedType(name, None)))

    # --- Names ----------------------------------------------------------------

    def constant_c_name(self, pascal_name):
        if pascal_name in self.interface.renamed:
            return self.interface.renamed[pascal_name]
        return names.constant_name(pascal_name, self.interface.constant_prefix, self.interface.stripped_prefixes)

    def type_c_name(self, pascal_name):
        if pascal_name in self.interface.renamed:
            return self.interface.renamed[pascal_name]
        return names.type_name(pascal_name, self.interface.type_prefix, self.interface.stripped_prefixes)

    def routine_c_name(self, pascal_name):
        if pascal_name in self.interface.renamed:
            return self.interface.renamed[pascal_name]
        return names.routine_name(pascal_name, self.interface.routine_prefix, self.interface.stripped_prefixes)

    def member_c_name(self, owner, pascal_name, location):
        key = '%s.%s' % (owner, pascal_name)
        override = self.interface.members.get(key)
        c_name = override[0] if override and override[0] else names.member_name(pascal_name)
        if c_name in names.RESERVED_WORDS:
            raise TranslationError(location, '%s becomes %s, which C reserves: rename it in interfaces.py'
                                   % (key, c_name))
        return c_name

    def claim_c_name(self, c_name, declaration):
        """Records that declaration takes c_name; two declarations may share
        one only in branches that exclude each other."""
        for other in self.c_names.get(c_name, []):
            if not paths_exclusive(other.conditions, declaration.conditions):
                raise TranslationError(declaration.location, '%s and %s (%s) both become %s in C'
                                       % (declaration.name, other.name, other.location, c_name))
        self.c_names.setdefault(c_name, []).append(declaration)

    # --- Resolution -----------------------------------------------------------

    def resolve(self):
        for item in self.items:
            if isinstance(item, Constant):
                self.resolve_constant(item)
            elif isinstance(item, Record):
                self.types[item.name] = ('record', item)
                self.claim_c_name('struct ' + self.type_c_name(item.name), item)
                for field in item.fields():
                    for field_name in field.names:
                        self.field_declaration(item.name, field_name, field)
            elif isinstance(item, PointerAlias):
                self.types[item.name] = ('pointer', item)
            elif isinstance(item, TypeAlias):
                # An alias may name an array (typedef uint8_t x[6];), which
                # the header writer declares with c_declaration as well.
                self.c_declaration(item.aliased, self.type_c_name(item.name))
                self.types[item.name] = ('alias', item)
                self.claim_c_name(self.type_c_name(item.name), item)
            elif isinstance(item, OpaqueHandle):
                self.types[item.name] = ('opaque', item)
                self.claim_c_name(self.type_c_name(item.name), item)
            elif isinstance(item, Routine):
                if item.is_procedural_type:
                    self.types[item.name] = ('procedural', item)
                    self.claim_c_name(self.type_c_name(item.name), item)
                else:
                    self.claim_c_name(self.routine_c_name(item.name), item)
                self.routine_declaration(item)
        for item in self.items:
            if isinstance(item, PointerAlias):
                self.c_spelling(item.target)
            for conditional in self.conditionals_in(item):
                c_condition(conditional)
        self.check_tables()

    @staticmethod
    def conditionals_in(item):
        if isinstance(item, Conditional) and item.kind != 'endif':
            return [item]
        if isinstance(item, Record):
            return [inner for inner in item.items if isinstance(inner, Conditional) and inner.kind != 'endif']
        return []

    def check_tables(self):
        """Every entry of the interface's tables must name something
        declared, so that a renamed or removed declaration is noticed."""
        declared = {item.name for item in self.items if hasattr(item, 'name')}
        for pascal_name in self.interface.renamed:
            if pascal_name not in declared:
                raise TranslationError(self.interface.source, 'renamed %s is not declared' % pascal_name)
        fields = {'%s.%s' % (item.name, field_name)
                  for item in self.items if isinstance(item, Record)
                  for field in item.fields() for field_name in field.names}
        routines = {'%s.%s' % (item.name, parameter.name)
                    for item in self.items if isinstance(item, Routine) for parameter in item.parameters}
        for key in self.interface.members:
            if key not in fields and key not in routines:
                raise TranslationError(self.interface.source, 'member %s is not declared' % key)

    def resolve_constant(self, constant):
        c_name = self.constant_c_name(constant.name)
        self.claim_c_name(c_name, constant)
        try:
            value = expressions.evaluate(constant.expression, self.constant_value)
            rendering = expressions.render_c(constant.expression, self.constant_value, self.constant_reference,
                                             self.constant_kind)
        except ValueError as error:
            raise TranslationError(constant.location, '%s: %s' % (constant.name, error))
        self.constants[constant.name] = constant
        self.values[constant.name] = value
        self.constant_kinds[constant.name] = rendering.kind
        constant.c_name = c_name
        constant.value = value
        constant.c_text = rendering.text if rendering.is_atom and not rendering.text.startswith('-') \
            else '(%s)' % rendering.text

    def constant_value(self, reference):
        if reference.name not in self.values:
            raise TranslationError(reference.location, 'unknown constant %s' % reference.name)
        return self.values[reference.name]

    def constant_reference(self, reference):
        self.constant_value(reference)
        return self.constants[reference.name].c_name

    def constant_kind(self, reference):
        self.constant_value(reference)
        return self.constant_kinds[reference.name]

    # --- Types ----------------------------------------------------------------

    def c_spelling(self, type_reference):
        """The C spelling of a type that is not an array (uint32_t,
        struct fpos_x, char *)."""
        if isinstance(type_reference, PointerType):
            target = type_reference.target
            if isinstance(target, ArrayType):
                raise TranslationError(type_reference.location, 'a pointer to an array cannot be translated')
            return declarator(self.c_spelling(target), '*')
        if isinstance(type_reference, ArrayType):
            raise TranslationError(type_reference.location, 'an array cannot be used here')
        name = type_reference.name
        lowered = name.lower()
        if lowered in BASIC_TYPES:
            return BASIC_TYPES[lowered]
        if name not in self.types:
            if lowered in ('integer', 'longbool', 'wordbool', 'bytebool', 'sizeint', 'nativeint', 'nativeuint',
                           'widechar', 'unicodechar', 'string', 'ansistring', 'unicodestring', 'shortstring'):
                raise TranslationError(type_reference.location, 'type %s has no fixed C equivalent' % name)
            raise TranslationError(type_reference.location, 'unknown type %s' % name)
        kind, declaration = self.types[name]
        if kind == 'foreign':
            return declaration
        if kind == 'record':
            return 'struct ' + self.type_c_name(name)
        if kind == 'pointer':
            return declarator(self.c_spelling(declaration.target), '*')
        return self.type_c_name(name)

    def c_declaration(self, type_reference, c_name, is_const=False):
        """The C declaration of c_name of the given type (arrays included)."""
        suffix = ''
        while isinstance(type_reference, ArrayType):
            suffix += '[%s]' % expressions.array_length_c(
                type_reference.low, type_reference.high, self.constant_value, self.constant_reference,
                self.constant_kind, type_reference.location)
            type_reference = type_reference.element
        spelling = self.c_spelling(type_reference)
        if is_const:
            spelling = 'const ' + spelling
        return declarator(spelling, c_name + suffix)

    def is_pointer_sized(self, type_reference):
        if isinstance(type_reference, PointerType):
            return True
        if isinstance(type_reference, NamedType):
            if type_reference.name.lower() in POINTER_SIZED_TYPES:
                return True
            kind_and_declaration = self.types.get(type_reference.name)
            return kind_and_declaration is not None and kind_and_declaration[0] in ('pointer', 'opaque')
        return False

    def field_declaration(self, record_name, field_name, field):
        key = '%s.%s' % (record_name, field_name)
        c_name = self.member_c_name(record_name, field_name, field.location)
        override = self.interface.members.get(key)
        if override and override[1]:
            if not self.is_pointer_sized(field.field_type) or not override[1].endswith('*'):
                raise TranslationError(field.location, '%s may be given a C pointer type only if it is '
                                       'pointer-sized' % key)
            return declarator(override[1], c_name)
        return self.c_declaration(field.field_type, c_name)

    # --- Routines -------------------------------------------------------------

    def parameter_declaration(self, routine, parameter):
        key = '%s.%s' % (routine.name, parameter.name)
        c_name = self.member_c_name(routine.name, parameter.name, parameter.location)
        override = self.interface.members.get(key)
        if override and override[1]:
            return declarator(override[1], c_name)
        parameter_type = parameter.parameter_type
        if parameter_type is None:
            return declarator('void *' if parameter.mode in ('var', 'out') else 'const void *', c_name)
        if isinstance(parameter_type, ArrayType):
            raise TranslationError(parameter.location, 'array parameter %s: pass a pointer' % key)
        if parameter.mode in ('var', 'out'):
            return declarator(declarator(self.c_spelling(parameter_type), '*'), c_name)
        if parameter.mode == 'constref':
            return declarator(declarator('const ' + self.c_spelling(parameter_type), '*'), c_name)
        if parameter.mode == 'const' and self.is_record(parameter_type):
            raise TranslationError(parameter.location, 'const record parameter %s: Free Pascal may pass it '
                                   'by reference; use constref or a pointer' % key)
        if self.is_record(parameter_type):
            raise TranslationError(parameter.location, 'record parameter %s passed by value: use a pointer' % key)
        return self.c_declaration(parameter_type, c_name)

    def is_record(self, type_reference):
        return (isinstance(type_reference, NamedType) and type_reference.name in self.types
                and self.types[type_reference.name][0] == 'record')

    def routine_declaration(self, routine):
        """The C prototype (or typedef, for a procedural type) of routine,
        without the semicolon."""
        parameters = [self.parameter_declaration(routine, parameter) for parameter in routine.parameters]
        if routine.varargs:
            parameters.append('...')
        parameter_text = ', '.join(parameters) if parameters else 'void'
        if routine.result_type is None:
            result = 'void'
        elif self.is_record(routine.result_type):
            raise TranslationError(routine.location, '%s returns a record: return it through a pointer'
                                   % routine.name)
        else:
            result = self.c_spelling(routine.result_type)
        if routine.is_procedural_type:
            return 'typedef %s' % declarator(result, '(*%s)(%s)' % (self.type_c_name(routine.name),
                                                                    parameter_text))
        return declarator(result, '%s(%s)' % (self.routine_c_name(routine.name), parameter_text))

    def uses_type(self, c_type):
        """Whether a declaration spells c_type (for the #includes)."""
        spelled = re.compile(r'\b%s\b' % re.escape(c_type)).search
        for item in self.items:
            if isinstance(item, Record):
                for field in item.fields():
                    for field_name in field.names:
                        if spelled(self.field_declaration(item.name, field_name, field)):
                            return True
            elif isinstance(item, Routine):
                if spelled(self.routine_declaration(item)):
                    return True
            elif isinstance(item, TypeAlias) and spelled(self.c_declaration(item.aliased, '')):
                return True
        return False
