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

"""Checks <freepascalos/windowing.h> against Windowing.Protocol.pas: every
constant the hand-written C header defines for the display server's
protocol has the value of the Pascal constant it stands for, so a number
changed on one side only fails on the host instead of confusing a C
program and the server at run time.

A C name FPOS_REQUEST_SET_POINTER_LOCK stands for RequestSetPointerLock:
the words after FPOS_ in Pascal's capitalisation, with the exceptions of
NAME_EXCEPTIONS. Names that are not the protocol's (the record's size, how
many events the C side keeps) are in C_ONLY_NAMES."""

import re

C_DEFINE = re.compile(r'^[ \t]*#[ \t]*define[ \t]+(FPOS_[A-Z0-9_]+)[ \t]+((?:[^\n\\]|\\\n)+)', re.M)
PASCAL_CONSTANT = re.compile(r'^\s*([A-Za-z][A-Za-z0-9]*)\s*=\s*([^;:]+);', re.M)
PASCAL_COMMENT = re.compile(r'\{[^}]*\}|\(\*.*?\*\)|//[^\n]*', re.S)

# C names whose Pascal name is not their words run together.
NAME_EXCEPTIONS = {
    'FPOS_WINDOWING_PORT_NAME': None,
    'FPOS_WINDOWING_PROTOCOL_VERSION': 'ProtocolVersion',
    'FPOS_WINDOW_TITLE_CAPACITY': 'TitleCapacity',
    'FPOS_WINDOWING_DISPLAY_EXISTS': 'DisplayExists',
    'FPOS_WINDOWING_DISPLAY_MODE_CURRENT': 'DisplayModeCurrent',
    'FPOS_CHANGEABLE_WINDOW_FLAGS': 'ChangeableWindowFlags',
}
# Names of the C side only (not constants of the protocol unit).
C_ONLY_NAMES = {
    'FPOS_DISPLAY_KEPT_EVENTS',
    'FPOS_KEY_CODE_EXTENDED',  # Abi.SystemCalls.inc's, checked with abi.h
    'FPOS_KEY_ESCAPE',
}


def pascal_name(c_name):
    if c_name in NAME_EXCEPTIONS:
        return NAME_EXCEPTIONS[c_name]
    words = c_name[len('FPOS_'):].split('_')
    return ''.join(word[:1] + word[1:].lower() for word in words)


def evaluate_pascal(expression, constants):
    text = expression.strip()
    text = re.sub(r'\$([0-9A-Fa-f]+)', lambda match: str(int(match.group(1), 16)), text)
    text = re.sub(r'\bor\b', '|', text)
    text = re.sub(r'\band\b', '&', text)
    text = re.sub(r'\bshl\b', '<<', text)
    text = re.sub(r'\bdiv\b', '//', text)

    def replace_name(match):
        name = match.group(0)
        if name in constants:
            return '(%d)' % constants[name]
        raise ValueError(name)
    text = re.sub(r'\b[A-Za-z][A-Za-z0-9]*\b', replace_name, text)
    if not re.fullmatch(r'[0-9()|&<>*+\-/ \t\n]*', text):
        raise ValueError(expression)
    return eval('(' + text + ')', {'__builtins__': {}}, {})


def evaluate_c(expression, defines):
    text = expression.replace('\\\n', ' ').strip()
    text = re.sub(r'/\*.*?\*/', '', text)
    text = re.sub(r'\b0[xX]([0-9A-Fa-f]+)[uUlL]*\b', lambda match: str(int(match.group(1), 16)), text)
    text = re.sub(r'\b([0-9]+)[uUlL]+\b', r'\1', text)

    def replace_name(match):
        name = match.group(0)
        if name in defines:
            return '(%d)' % evaluate_c(defines[name], defines)
        raise ValueError(name)
    text = re.sub(r'\bFPOS_[A-Z0-9_]+\b', replace_name, text)
    if not re.fullmatch(r'[0-9()|&<>*+\-/ \t]*', text):
        raise ValueError(expression)
    return eval('(' + text.replace('/', '//') + ')', {'__builtins__': {}}, {})


def pascal_constants(source):
    constants = {}
    for name, expression in PASCAL_CONSTANT.findall(PASCAL_COMMENT.sub('', source)):
        try:
            constants[name] = evaluate_pascal(expression, constants)
        except (ValueError, SyntaxError):
            pass
    return constants


def check(header_text, protocol_text):
    """Problems found, as lines; none if the header agrees."""
    problems = []
    defines = dict(C_DEFINE.findall(header_text))
    constants = pascal_constants(protocol_text)
    checked = 0
    for c_name, expression in sorted(defines.items()):
        if c_name in C_ONLY_NAMES:
            continue
        name = pascal_name(c_name)
        if name is None:
            continue
        if name not in constants:
            problems.append('%s: no Pascal constant %s in Windowing.Protocol' % (c_name, name))
            continue
        try:
            value = evaluate_c(expression, defines)
        except (ValueError, SyntaxError):
            problems.append('%s: cannot read its value %r' % (c_name, expression.strip()))
            continue
        if value != constants[name]:
            problems.append('%s is %d, %s is %d' % (c_name, value, name, constants[name]))
        checked += 1
    return problems, checked


def main(header_path, protocol_path):
    with open(header_path, encoding='utf-8') as header, open(protocol_path, encoding='utf-8') as protocol:
        problems, checked = check(header.read(), protocol.read())
    for problem in problems:
        print('windowing.h: %s' % problem)
    if problems:
        return 1
    print('windowing.h: %d constants agree with Windowing.Protocol' % checked)
    return 0
