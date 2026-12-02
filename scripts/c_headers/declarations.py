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

"""The declarations of a Pascal include file or of a unit's interface, in
source order: constants, records, type aliases, opaque handle types,
procedural types and routines, with the comments, blank lines and
conditional directives between them.

    const   Name = constant expression;
    type    TName = record ... end;            (or packed record)
            PName = ^TName;                    (a pointer type: C writes T *)
            TName = type Pointer;              (an opaque handle)
            TName = OtherType;                 (an alias)
            TName = function(...): T; cdecl;   (a procedural type)
    function Name(...): T; cdecl;   procedure Name(...); cdecl;

Anything else - variables, enumerations, sets, variant records, typed
constants, routines that are not cdecl - is an error unless its name is
skipped; a skipped declaration is passed over without being translated."""

from . import TranslationError
from .expressions import ExpressionParser
from .pascal_source import BLANK_LINE, COMMENT, DIRECTIVE, END, IDENTIFIER, STRING

SECTION_WORDS = ('const', 'type', 'var', 'function', 'procedure', 'implementation', 'begin',
                 'resourcestring', 'threadvar', 'label', 'uses', 'interface', 'unit', 'end')


class Comment:
    def __init__(self, text, location, trailing):
        self.text = text
        self.location = location
        self.trailing = trailing


class BlankLine:
    pass


class Conditional:
    """{$ifdef SYMBOL} (kind 'if', negated False), {$ifndef} (negated),
    {$else} and {$endif}."""

    def __init__(self, kind, symbol, negated, location):
        self.kind = kind
        self.symbol = symbol
        self.negated = negated
        self.location = location


class Constant:
    def __init__(self, name, expression, location, conditions):
        self.name = name
        self.expression = expression
        self.location = location
        self.conditions = conditions
        self.trailing_comment = None


class NamedType:
    def __init__(self, name, location):
        self.name = name
        self.location = location


class PointerType:
    def __init__(self, target, location):
        self.target = target
        self.location = location


class ArrayType:
    """array[low..high] of element; one ArrayType per dimension."""

    def __init__(self, low, high, element, location):
        self.low = low
        self.high = high
        self.element = element
        self.location = location


class Field:
    def __init__(self, names, field_type, location, conditions):
        self.names = names
        self.field_type = field_type
        self.location = location
        self.conditions = conditions
        self.trailing_comment = None


class Record:
    """items are Fields, Comments, BlankLines and Conditionals. packing is
    None for Free Pascal's default (the C layout), 1 for a packed record or
    the value of {$packrecords N}."""

    def __init__(self, name, packing, location, conditions):
        self.name = name
        self.packing = packing
        self.location = location
        self.conditions = conditions
        self.items = []

    def fields(self):
        return [item for item in self.items if isinstance(item, Field)]


class PointerAlias:
    def __init__(self, name, target, location, conditions):
        self.name = name
        self.target = target
        self.location = location
        self.conditions = conditions


class TypeAlias:
    def __init__(self, name, aliased, location, conditions):
        self.name = name
        self.aliased = aliased
        self.location = location
        self.conditions = conditions


class OpaqueHandle:
    def __init__(self, name, location, conditions):
        self.name = name
        self.location = location
        self.conditions = conditions


class Parameter:
    """mode is '', 'const', 'constref', 'var' or 'out'; parameter_type is
    None for an untyped var/const parameter."""

    def __init__(self, name, mode, parameter_type, location):
        self.name = name
        self.mode = mode
        self.parameter_type = parameter_type
        self.location = location


class Routine:
    """A function, a procedure, or (is_procedural_type) a procedural type."""

    def __init__(self, name, parameters, result_type, varargs, location, conditions,
                 is_procedural_type=False):
        self.name = name
        self.parameters = parameters
        self.result_type = result_type
        self.varargs = varargs
        self.location = location
        self.conditions = conditions
        self.is_procedural_type = is_procedural_type


class DeclarationParser:
    def __init__(self, tokens, skipped_names):
        self.tokens = tokens
        self.position = 0
        self.skipped_names = skipped_names
        self.skipped_found = set()
        self.items = []
        self.conditions = []
        self.packing = None

    # --- Tokens -------------------------------------------------------------

    def peek(self, offset=0):
        """The next token that is not a comment, blank line or directive."""
        position = self.position
        while True:
            token = self.tokens[position]
            if token.kind not in (COMMENT, BLANK_LINE, DIRECTIVE):
                if offset == 0:
                    return token
                offset -= 1
            position += 1

    def take(self):
        """The next significant token; the comments, blank lines and
        directives before it go to the current item list."""
        self.take_layout(self.items)
        token = self.tokens[self.position]
        self.position += 1
        return token

    def take_layout(self, items):
        while self.tokens[self.position].kind in (COMMENT, BLANK_LINE, DIRECTIVE):
            token = self.tokens[self.position]
            self.position += 1
            if token.kind == COMMENT:
                items.append(Comment(token.text, token.location, token.trailing))
            elif token.kind == BLANK_LINE:
                items.append(BlankLine())
            else:
                self.directive(token, items)

    def take_inline(self):
        """The next significant token, where comments and directives may not
        come between (inside a declaration): they are errors."""
        token = self.tokens[self.position]
        while token.kind in (COMMENT, BLANK_LINE):
            self.position += 1
            token = self.tokens[self.position]
        if token.kind == DIRECTIVE:
            raise TranslationError(token.location, 'directive {$%s} inside a declaration' % token.text)
        self.position += 1
        return token

    def expect(self, text):
        token = self.take_inline()
        if token.text.lower() != text:
            raise TranslationError(token.location, 'expected %r, found %r' % (text, token.text))
        return token

    def identifier(self):
        token = self.take_inline()
        if token.kind != IDENTIFIER:
            raise TranslationError(token.location, 'expected a name, found %r' % token.text)
        return token

    def expression(self):
        self.skip_comments()
        parser = ExpressionParser(self.tokens, self.position)
        expression = parser.parse()
        self.position = parser.position
        return expression

    def skip_comments(self):
        while self.tokens[self.position].kind in (COMMENT, BLANK_LINE):
            self.position += 1

    # --- Directives ---------------------------------------------------------

    def directive(self, token, items):
        words = token.text.split()
        name = words[0].lower() if words else ''
        argument = words[1] if len(words) > 1 else ''
        if name in ('ifdef', 'ifndef'):
            conditional = Conditional('if', argument.upper(), name == 'ifndef', token.location)
            self.conditions.append(conditional)
            items.append(conditional)
        elif name == 'else':
            if not self.conditions:
                raise TranslationError(token.location, '{$else} without {$ifdef}')
            opening = self.conditions[-1]
            self.conditions[-1] = Conditional('else', opening.symbol, not opening.negated, token.location)
            items.append(self.conditions[-1])
        elif name == 'endif':
            if not self.conditions:
                raise TranslationError(token.location, '{$endif} without {$ifdef}')
            self.conditions.pop()
            items.append(Conditional('endif', None, False, token.location))
        elif name == 'packrecords':
            self.packing = {'c': None, 'default': None, 'normal': None}.get(argument.lower())
            if self.packing is None and argument.lower() not in ('c', 'default', 'normal'):
                if not argument.isdigit():
                    raise TranslationError(token.location, 'unknown {$packrecords %s}' % argument)
                self.packing = int(argument)
        elif name in ('mode', 'modeswitch', 'h', 'longstrings'):
            pass
        else:
            raise TranslationError(token.location, 'directive {$%s} is not understood' % token.text)

    def condition_path(self):
        return tuple((conditional.symbol, conditional.negated) for conditional in self.conditions)

    # --- Sections -------------------------------------------------------------

    def parse(self):
        while True:
            token = self.peek()
            if token.kind == END:
                self.take()
                break
            if token.is_word('implementation') or (token.is_word('end') and self.peek(1).is_symbol('.')):
                self.take()
                break
            if token.is_word('unit'):
                self.take()
                self.identifier_path()
                self.expect(';')
            elif token.is_word('interface'):
                self.take()
            elif token.is_word('uses'):
                self.take()
                self.skip_to_semicolon()
            elif token.is_word('const'):
                self.take()
                self.constant_section()
            elif token.is_word('type'):
                self.take()
                self.type_section()
            elif token.is_word('function', 'procedure'):
                self.take()
                self.routine(token.text.lower())
            else:
                raise TranslationError(token.location, '%r is not supported here' % token.text)
        if self.conditions:
            raise TranslationError(self.conditions[-1].location, '{$ifdef} without {$endif}')
        missing = set(self.skipped_names) - self.skipped_found
        if missing:
            raise TranslationError(self.tokens[0].location,
                                   'skipped names not declared: %s' % ', '.join(sorted(missing)))
        return self.items

    def identifier_path(self):
        self.identifier()
        while self.peek().is_symbol('.'):
            self.take_inline()
            self.identifier()

    def skip_to_semicolon(self):
        while not self.take_inline().is_symbol(';'):
            pass

    def at_section_end(self):
        token = self.peek()
        return token.kind == END or (token.kind == IDENTIFIER and token.text.lower() in SECTION_WORDS)

    def skip_declaration(self, name_token):
        """Passes over a skipped declaration: up to its ; outside records
        and parentheses."""
        self.skipped_found.add(name_token.text)
        depth = 0
        while True:
            token = self.take_inline()
            if token.kind == END:
                raise TranslationError(name_token.location, 'declaration of %s not ended' % name_token.text)
            if token.is_word('record', 'case') or token.is_symbol('(', '['):
                depth += 1
            elif token.is_word('end') or token.is_symbol(')', ']'):
                depth -= 1
            elif token.is_symbol(';') and depth == 0:
                return

    def constant_section(self):
        while not self.at_section_end():
            self.take_layout(self.items)
            if self.at_section_end():
                break
            name = self.identifier()
            if name.text in self.skipped_names:
                self.skip_declaration(name)
                continue
            if self.peek().is_symbol(':'):
                raise TranslationError(name.location, 'typed constant %s cannot be translated '
                                                      '(skip it, or make it an untyped constant)' % name.text)
            self.expect('=')
            constant = Constant(name.text, self.expression(), name.location, self.condition_path())
            self.expect(';')
            self.items.append(constant)
            self.attach_trailing_comment(constant)

    def attach_trailing_comment(self, declaration):
        token = self.tokens[self.position]
        if token.kind == COMMENT and token.trailing:
            declaration.trailing_comment = token.text
            self.position += 1

    def type_section(self):
        while not self.at_section_end():
            self.take_layout(self.items)
            if self.at_section_end():
                break
            name = self.identifier()
            if name.text in self.skipped_names:
                self.skip_declaration(name)
                continue
            self.expect('=')
            self.type_declaration(name)

    def type_declaration(self, name):
        conditions = self.condition_path()
        token = self.peek()
        if token.is_word('packed') and self.peek(1).is_word('record'):
            self.take_inline()
            self.take_inline()
            self.record(name, 1, conditions)
        elif token.is_word('record'):
            self.take_inline()
            self.record(name, self.packing, conditions)
        elif token.is_symbol('^'):
            self.take_inline()
            target = self.identifier()
            self.expect(';')
            self.items.append(PointerAlias(name.text, NamedType(target.text, target.location),
                                           name.location, conditions))
        elif token.is_word('type'):
            self.take_inline()
            aliased = self.identifier()
            if aliased.text.lower() != 'pointer':
                raise TranslationError(name.location, 'only "type Pointer" makes an opaque handle')
            self.expect(';')
            self.items.append(OpaqueHandle(name.text, name.location, conditions))
        elif token.is_word('function', 'procedure'):
            self.take_inline()
            routine = self.routine_signature(name, token.text.lower(), conditions, is_procedural_type=True)
            self.items.append(routine)
        elif token.is_symbol('('):
            raise TranslationError(name.location, 'enumeration %s cannot be translated (skip it, or '
                                                  'declare its values as constants)' % name.text)
        elif token.is_word('set'):
            raise TranslationError(name.location, 'set %s cannot be translated' % name.text)
        else:
            aliased = self.type_reference()
            self.expect(';')
            self.items.append(TypeAlias(name.text, aliased, name.location, conditions))

    def type_reference(self):
        token = self.take_inline()
        if token.is_symbol('^'):
            target = self.type_reference()
            return PointerType(target, token.location)
        if token.is_word('packed') and self.peek().is_word('array'):
            token = self.take_inline()
        if token.is_word('array'):
            if not self.peek().is_symbol('['):
                raise TranslationError(token.location, 'open or dynamic arrays cannot be translated')
            self.take_inline()
            bounds = []
            while True:
                low = self.expression()
                self.expect('..')
                high = self.expression()
                bounds.append((low, high))
                separator = self.take_inline()
                if separator.is_symbol(']'):
                    break
                if not separator.is_symbol(','):
                    raise TranslationError(separator.location, 'expected , or ] in array bounds')
            self.expect('of')
            element = self.type_reference()
            for low, high in reversed(bounds):
                element = ArrayType(low, high, element, token.location)
            return element
        if token.kind == IDENTIFIER and not token.is_word('record', 'set', 'file', 'string', 'class',
                                                          'object', 'interface'):
            return NamedType(token.text, token.location)
        raise TranslationError(token.location, 'type %r cannot be translated' % token.text)

    def record(self, name, packing, conditions):
        record = Record(name.text, packing, name.location, conditions)
        while True:
            self.take_layout(record.items)
            token = self.peek()
            if token.is_word('end'):
                self.take_inline()
                break
            if token.is_word('case'):
                raise TranslationError(token.location, 'variant record %s cannot be translated' % name.text)
            if token.kind == END:
                raise TranslationError(name.location, 'record %s not ended' % name.text)
            names = [self.identifier()]
            while self.peek().is_symbol(','):
                self.take_inline()
                names.append(self.identifier())
            self.expect(':')
            field = Field([field_name.text for field_name in names], self.type_reference(), names[0].location,
                          self.condition_path())
            if self.peek().is_symbol(';'):
                self.take_inline()
            record.items.append(field)
            self.attach_trailing_comment(field)
        self.expect(';')
        self.items.append(record)

    # --- Routines -------------------------------------------------------------

    def routine(self, kind):
        name = self.identifier()
        if name.text in self.skipped_names:
            self.skip_declaration(name)
            self.skip_routine_directives()
            return
        routine = self.routine_signature(name, kind, self.condition_path())
        self.items.append(routine)

    def skip_routine_directives(self):
        while self.peek().kind == IDENTIFIER and self.peek().text.lower() not in SECTION_WORDS:
            self.skip_to_semicolon()

    def routine_signature(self, name, kind, conditions, is_procedural_type=False):
        parameters = []
        if self.peek().is_symbol('('):
            self.take_inline()
            while not self.peek().is_symbol(')'):
                parameters.extend(self.parameter_group())
                if self.peek().is_symbol(';'):
                    self.take_inline()
            self.take_inline()
        result_type = None
        if kind == 'function':
            self.expect(':')
            result_type = self.type_reference()
        if is_procedural_type and self.peek().is_word('of'):
            raise TranslationError(name.location, 'method pointer %s cannot be translated' % name.text)
        self.expect(';')
        calling_convention, varargs = self.routine_directives(name)
        if calling_convention != 'cdecl':
            raise TranslationError(name.location, '%s is not cdecl: C cannot call it' % name.text)
        return Routine(name.text, parameters, result_type, varargs, name.location, conditions,
                       is_procedural_type)

    def routine_directives(self, name):
        calling_convention = None
        varargs = False
        while self.peek().kind == IDENTIFIER and self.peek().text.lower() not in SECTION_WORDS:
            directive = self.take_inline()
            word = directive.text.lower()
            if word in ('cdecl', 'stdcall', 'register', 'pascal', 'safecall', 'mwpascal', 'sysv_abi_default'):
                calling_convention = word
            elif word == 'varargs':
                varargs = True
            elif word in ('external', 'public', 'export'):
                # external 'library' name 'symbol' and the like: where the
                # code is, not what C sees.
                while not self.peek().is_symbol(';'):
                    following = self.take_inline()
                    if following.kind not in (IDENTIFIER, STRING):
                        raise TranslationError(following.location, 'unexpected %r' % following.text)
            elif word in ('inline', 'overload', 'assembler', 'forward', 'nostackframe'):
                raise TranslationError(directive.location, '%s routine %s cannot be translated' % (word, name.text))
            else:
                raise TranslationError(directive.location, 'routine directive %s is not understood' % word)
            self.expect(';')
        return calling_convention, varargs

    def parameter_group(self):
        mode = ''
        token = self.peek()
        if token.is_word('const', 'var', 'out', 'constref'):
            mode = self.take_inline().text.lower()
        names = [self.identifier()]
        while self.peek().is_symbol(','):
            self.take_inline()
            names.append(self.identifier())
        parameter_type = None
        if self.peek().is_symbol(':'):
            self.take_inline()
            if self.peek().is_word('array') and self.peek(1).is_word('of'):
                raise TranslationError(names[0].location, 'open array parameters cannot be translated')
            parameter_type = self.type_reference()
        elif mode not in ('var', 'out', 'const', 'constref'):
            raise TranslationError(names[0].location, 'parameter %s has no type' % names[0].text)
        if self.peek().is_symbol('='):
            raise TranslationError(names[0].location, 'default parameter values cannot be translated')
        return [Parameter(parameter_name.text, mode, parameter_type, parameter_name.location)
                for parameter_name in names]


def parse_declarations(tokens, skipped_names=()):
    return DeclarationParser(tokens, frozenset(skipped_names)).parse()
