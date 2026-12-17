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

"""Writes platform/98-operation-lengths.js: the lengths WebIDL gives the
functions of the interfaces the platform scripts write (an operation's
length is the shortest overload's count of arguments before the first
optional or variadic one; an interface object's is its constructor's,
or 0 without one), from the specifications' IDL (web-platform-tests'
interfaces/*.idl):

    python3 -I userland/lib/web/make-operation-lengths.py WPT/interfaces

A plain JavaScript function's length counts every parameter, optional
or not, so platform/99-operation-shapes.js sets these. Only interfaces
the platform scripts name are listed, and of their operations only the
ones with an optional or variadic argument (the others' parameter
lists already count right)."""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
PLATFORM = os.path.join(HERE, 'platform')
OUTPUT = os.path.join(PLATFORM, '98-operation-lengths.js')
# The window's operations live on the window itself (it is [Global]).
GLOBAL_NAMES = ('Window', 'WindowOrWorkerGlobalScope', 'GlobalEventHandlers', 'WindowEventHandlers',
                'AnimationFrameProvider', 'WindowSessionStorage', 'WindowLocalStorage')


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', ' ', text, flags=re.S)
    return re.sub(r'//[^\n]*', ' ', text)


def strip_extended_attributes(text):
    """Text without [...] blocks (nested brackets allowed)."""
    out = []
    depth = 0
    for character in text:
        if character == '[':
            depth += 1
        elif character == ']':
            depth -= 1
        elif depth == 0:
            out.append(character)
    return ''.join(out)


def split_top_level(text, separator):
    parts, depth, current = [], 0, ''
    for character in text:
        if character in '(<{':
            depth += 1
        elif character in ')>}':
            depth -= 1
        if character == separator and depth == 0:
            parts.append(current)
            current = ''
        else:
            current += character
    if current.strip():
        parts.append(current)
    return parts


def split_arguments(member):
    """A member's text before its argument list, and the list's inside
    (the last top-level parenthesized group: a union return type has
    parentheses of its own)."""
    end = member.rfind(')')
    if end < 0:
        return None, None
    depth = 0
    for index in range(end, -1, -1):
        if member[index] == ')':
            depth += 1
        elif member[index] == '(':
            depth -= 1
            if depth == 0:
                return member[:index], member[index + 1:end]
    return None, None


def required_count(arguments):
    count = 0
    for argument in split_top_level(arguments, ','):
        argument = argument.strip()
        if not argument or argument.startswith('optional') or '...' in argument:
            break
        count += 1
    return count


def has_optional(arguments):
    return any(argument.strip().startswith('optional') or '...' in argument
               for argument in split_top_level(arguments, ','))


class Interface:
    def __init__(self):
        self.constructors = []
        self.operations = {}  # name -> [(required, optional?), ...] per overload
        self.statics = {}


def parse(directory):
    interfaces, mixins, includes = {}, {}, []
    for file_name in sorted(os.listdir(directory)):
        if not file_name.endswith('.idl'):
            continue
        with open(os.path.join(directory, file_name), encoding='utf-8') as source:
            text = strip_extended_attributes(strip_comments(source.read()))
        for match in re.finditer(r'(\w+)\s+includes\s+(\w+)\s*;', text):
            includes.append((match.group(1), match.group(2)))
        for match in re.finditer(r'(partial\s+)?(interface\s+mixin|interface|namespace)\s+(\w+)\s*(?::\s*\w+\s*)?'
                                 r'\{(.*?)\}\s*;', text, flags=re.S):
            table = mixins if match.group(2) == 'interface mixin' else interfaces
            interface = table.setdefault(match.group(3), Interface())
            for member in match.group(4).split(';'):
                member = ' '.join(member.split())
                if not member or '(' not in member:
                    continue
                head, arguments = split_arguments(member)
                if head is None:
                    continue
                words = head.split()
                if not words:
                    continue
                if words[-1] == 'constructor':
                    interface.constructors.append(required_count(arguments))
                    continue
                if words[0] in ('getter', 'setter', 'deleter', 'stringifier', 'attribute', 'readonly',
                                'const', 'iterable', 'maplike', 'setlike', 'async'):
                    if words[0] not in ('getter', 'setter', 'deleter') or len(words) < 3:
                        continue
                name = words[-1]
                if name.startswith('_'):
                    name = name[1:]  # WebIDL's escaped identifiers
                if not re.match(r'^[A-Za-z_]\w*$', name):
                    continue
                target = interface.statics if words[0] == 'static' else interface.operations
                target.setdefault(name, []).append((required_count(arguments), has_optional(arguments)))
    for owner, mixin in includes:
        if owner in interfaces and mixin in mixins:
            for name, overloads in mixins[mixin].operations.items():
                interfaces[owner].operations.setdefault(name, []).extend(overloads)
    return interfaces


def platform_names():
    names = set()
    for file_name in os.listdir(PLATFORM):
        if file_name.endswith('.js') and file_name != os.path.basename(OUTPUT):
            with open(os.path.join(PLATFORM, file_name), encoding='utf-8') as source:
                names.update(re.findall(r'\b[A-Z][A-Za-z0-9]+\b', source.read()))
    return names


def entries(members):
    out = []
    for name in sorted(members):
        overloads = members[name]
        if any(optional for _, optional in overloads) or len(overloads) > 1:
            out.append('%s: %d' % (name, min(required for required, _ in overloads)))
    return out


def main():
    if len(sys.argv) != 2:
        sys.exit('usage: make-operation-lengths.py <web-platform-tests interfaces directory>')
    interfaces = parse(sys.argv[1])
    named = platform_names()
    lines = ['// Generated by make-operation-lengths.py from the specifications\' IDL',
             '// (web-platform-tests interfaces/*.idl): the WebIDL lengths of the',
             '// functions of the interfaces the platform scripts write, for',
             '// 99-operation-shapes.js. "" is the interface object (its constructor),',
             '// "static" its static operations; only operations with an optional or',
             '// variadic argument, or overloads, are listed.',
             '(function (natives, global, internal) {',
             '  "use strict";',
             '  internal.operationLengths = {']
    window_operations = {}
    for name in GLOBAL_NAMES:
        if name in interfaces:
            for member, overloads in interfaces[name].operations.items():
                window_operations.setdefault(member, []).extend(overloads)
    items = []
    for name in sorted(interfaces):
        if name not in named:
            continue
        interface = interfaces[name]
        fields = ['"": %d' % (min(interface.constructors) if interface.constructors else 0)]
        fields.extend(entries(interface.operations))
        statics = entries(interface.statics)
        if statics:
            fields.append('static: { %s }' % ', '.join(statics))
        items.append('    %s: { %s }' % (name, ', '.join(fields)))
    items.append('    window: { %s }' % ', '.join(entries(window_operations)))
    lines.append(',\n'.join(items))
    lines.append('  };')
    lines.append('})')
    with open(OUTPUT, 'w', encoding='ascii') as output:
        output.write('\n'.join(lines) + '\n')


if __name__ == '__main__':
    main()
