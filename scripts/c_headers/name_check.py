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

"""Checks that the FPOS_ and fpos_ names C and C++ sources use are declared:
by the generated header, by the hand-written headers beside it or by the
sources themselves. A Pascal declaration renamed or removed then fails the
check on the host instead of breaking the C library's build later."""

import re

from .declarations import Constant, OpaqueHandle, Record, Routine, TypeAlias

COMMENT_OR_STRING = re.compile(r'/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])*\'', re.S)
USED_NAME = re.compile(r'\b(FPOS_[A-Z0-9_]+|fpos_[a-z0-9_]+)\b')
# What declares a name: a macro, a struct, union or enum, or a type
# followed by the name (a typedef, a function, a variable, a parameter).
MACRO_DEFINITION = re.compile(r'#\s*define\s+(\w+)')
TAG_DEFINITION = re.compile(r'\b(?:struct|union|enum)\s+(\w+)\s*\{')
TYPED_DECLARATION = re.compile(r'\b([A-Za-z_]\w*)[\s*&]+(\w+)\s*[(\[=;,)]')
NOT_TYPES = frozenset(('return', 'case', 'goto', 'else', 'sizeof', 'new', 'delete', 'throw', 'typeof',
                       'decltype', 'alignof', 'co_return', 'co_yield', 'do'))


INCLUDE_LINE = re.compile(r'^[ \t]*#[ \t]*include[^\n]*', re.M)


def blanked(match):
    """A comment as the line breaks it spans (so line numbers stay right),
    a string or character literal as an empty string."""
    text = match.group(0)
    if text[0] == '/':
        return ' ' + '\n' * text.count('\n')
    return '""'


def without_comments(text):
    """The code without comments, literals or #include lines (a header's
    file name, such as fpos_drm.h, is not a name the source uses)."""
    return INCLUDE_LINE.sub('', COMMENT_OR_STRING.sub(blanked, text))


def defined_names(text):
    code = without_comments(text)
    names = set(MACRO_DEFINITION.findall(code)) | set(TAG_DEFINITION.findall(code))
    for type_word, name in TYPED_DECLARATION.findall(code):
        if type_word not in NOT_TYPES:
            names.add(name)
    return names


def generated_names(translation):
    names = set()
    for item in translation.items:
        if isinstance(item, Constant):
            names.add(item.c_name)
        elif isinstance(item, Record):
            names.add(translation.type_c_name(item.name))
        elif isinstance(item, (TypeAlias, OpaqueHandle)):
            names.add(translation.type_c_name(item.name))
        elif isinstance(item, Routine):
            names.add(translation.type_c_name(item.name) if item.is_procedural_type
                      else translation.routine_c_name(item.name))
    return names


def check_names(translation, header_paths, source_paths):
    """The problems found: one line for each name a source uses that nothing
    declares."""
    declared = generated_names(translation)
    for path in header_paths:
        with open(path, encoding='utf-8') as header_file:
            declared |= defined_names(header_file.read())
    problems = []
    for path in source_paths:
        with open(path, encoding='utf-8') as source_file:
            text = source_file.read()
        own_names = defined_names(text)
        code = without_comments(text)
        for match in USED_NAME.finditer(code):
            name = match.group(1)
            if name not in declared and name not in own_names:
                line = code.count('\n', 0, match.start()) + 1
                problems.append('%s:%d: %s is not declared (renamed or removed in %s?)'
                                % (path, line, name, translation.interface.source))
    return sorted(set(problems))
