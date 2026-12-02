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

"""The tokens of a Pascal source file, with its {$include} files expanded in
place. Comments, compiler directives and blank lines are tokens too: the
parser carries comments over to C and turns the conditional directives into
#if blocks."""

import os
import re

from . import TranslationError

IDENTIFIER = 'identifier'
NUMBER = 'number'
STRING = 'string'
SYMBOL = 'symbol'
COMMENT = 'comment'
DIRECTIVE = 'directive'
BLANK_LINE = 'blank line'
END = 'end'

SYMBOLS = ('..', ':=', '<=', '>=', '<>', '(', ')', '[', ']', ';', ':', ',', '=', '+', '-', '*', '/',
           '^', '<', '>', '.', '@')

NUMBER_PATTERN = re.compile(r'\$[0-9A-Fa-f]+|%[01]+|&[0-7]+|[0-9]+(?:\.[0-9]+(?![.0-9]))?(?:[eE][-+]?[0-9]+)?')
IDENTIFIER_PATTERN = re.compile(r'[A-Za-z_][A-Za-z0-9_]*')
INCLUDE_PATTERN = re.compile(r'^(?:i|include)\s+(\S+)\s*$', re.IGNORECASE)


class Location:
    def __init__(self, path, line):
        self.path = path
        self.line = line

    def __str__(self):
        return '%s:%d' % (self.path, self.line)


class Token:
    """kind is one of the constants above. text is the token as written,
    except for comments (their text without the braces), directives (the
    text after the $) and strings (their value). trailing marks a comment
    on the same line as the token before it."""

    def __init__(self, kind, text, location, trailing=False):
        self.kind = kind
        self.text = text
        self.location = location
        self.trailing = trailing

    def is_word(self, *words):
        return self.kind == IDENTIFIER and self.text.lower() in words

    def is_symbol(self, *symbols):
        return self.kind == SYMBOL and self.text in symbols

    def __repr__(self):
        return 'Token(%s, %r, %s)' % (self.kind, self.text, self.location)


def display_path(path):
    """path relative to the repository's root when it lies in it."""
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    absolute = os.path.abspath(path)
    if absolute.startswith(root + os.sep):
        return os.path.relpath(absolute, root)
    return path


def tokenize_file(path, included_files=None):
    """The tokens of path, with {$include} and {$i} files expanded (looked
    up beside the including file), ending with one END token. Every file
    read is added to included_files when it is given."""
    if included_files is not None:
        included_files.append(path)
    with open(path, encoding='utf-8') as source_file:
        text = source_file.read()
    tokens = []
    for token in without_prologue(tokenize_text(text, display_path(path))):
        match = INCLUDE_PATTERN.match(token.text) if token.kind == DIRECTIVE else None
        if match:
            name = match.group(1).strip("'")
            included = os.path.join(os.path.dirname(path), name)
            if not os.path.exists(included):
                raise TranslationError(token.location, 'included file %s not found' % name)
            tokens.extend(tokenize_file(included, included_files)[:-1])
        else:
            tokens.append(token)
    return tokens


def without_prologue(tokens):
    """tokens without the comments and blank lines a file starts with (its
    license notice and what it says about itself as a Pascal file)."""
    start = 0
    while tokens[start].kind in (COMMENT, BLANK_LINE):
        start += 1
    return tokens[start:]


def tokenize_text(text, path):
    tokens = []
    position = 0
    line = 1
    last_token_line = 0
    length = len(text)

    def add(kind, value, start_line, trailing=False):
        nonlocal last_token_line
        tokens.append(Token(kind, value, Location(path, start_line), trailing))
        last_token_line = line

    while position < length:
        character = text[position]
        if character == '\n':
            # A line with nothing on it: a blank line, kept once.
            line_start = text.rfind('\n', 0, position) + 1
            if text[line_start:position].strip() == '' and tokens and tokens[-1].kind != BLANK_LINE:
                add(BLANK_LINE, '', line)
            line += 1
            position += 1
        elif character in ' \t\r\f':
            position += 1
        elif character == '{' or text.startswith('(*', position):
            closing = '}' if character == '{' else '*)'
            opening_length = 1 if character == '{' else 2
            end = text.find(closing, position + opening_length)
            if end < 0:
                raise TranslationError(Location(path, line), 'comment not closed')
            body = text[position + opening_length:end]
            start_line = line
            trailing = last_token_line == line and bool(tokens) and tokens[-1].kind != BLANK_LINE
            if body.startswith('$'):
                add(DIRECTIVE, body[1:].strip(), start_line)
            else:
                add(COMMENT, body, start_line, trailing)
            line += body.count('\n')
            position = end + len(closing)
        elif text.startswith('//', position):
            end = text.find('\n', position)
            end = length if end < 0 else end
            trailing = last_token_line == line and bool(tokens) and tokens[-1].kind != BLANK_LINE
            add(COMMENT, text[position + 2:end], line, trailing)
            position = end
        elif character == "'" or character == '#':
            value, position = read_string(text, position, Location(path, line))
            add(STRING, value, line)
        elif character == '$' or character == '%' or character == '&' or character.isdigit():
            match = NUMBER_PATTERN.match(text, position)
            if not match:
                raise TranslationError(Location(path, line), 'malformed number')
            add(NUMBER, match.group(0), line)
            position = match.end()
        elif character.isalpha() or character == '_':
            match = IDENTIFIER_PATTERN.match(text, position)
            add(IDENTIFIER, match.group(0), line)
            position = match.end()
        else:
            for symbol in SYMBOLS:
                if text.startswith(symbol, position):
                    add(SYMBOL, symbol, line)
                    position += len(symbol)
                    break
            else:
                raise TranslationError(Location(path, line), 'unexpected character %r' % character)
    tokens.append(Token(END, '', Location(path, line)))
    return tokens


def read_string(text, position, location):
    """A string literal made of quoted parts and #N characters, and the
    position after it."""
    value = []
    while position < len(text):
        if text[position] == "'":
            end = position + 1
            while True:
                end = text.find("'", end)
                if end < 0:
                    raise TranslationError(location, 'string not closed')
                if text.startswith("''", end):
                    end += 2
                    continue
                break
            value.append(text[position + 1:end].replace("''", "'"))
            position = end + 1
        elif text[position] == '#':
            match = re.compile(r'#(\$[0-9A-Fa-f]+|[0-9]+)').match(text, position)
            if not match:
                raise TranslationError(location, 'malformed character code')
            code = match.group(1)
            value.append(chr(int(code[1:], 16) if code.startswith('$') else int(code)))
            position = match.end()
        else:
            break
    return ''.join(value), position
