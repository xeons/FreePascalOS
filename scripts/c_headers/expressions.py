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

"""Constant expressions: parsed from Pascal tokens, evaluated as Free Pascal
evaluates them (64-bit integers; a typecast wraps to its type) and written
as C expressions over the C names of the constants they use.

Integer arithmetic (+ - * div mod), the bitwise operators (or and xor not
shl shr), parentheses, typecasts to the fixed-size integer types and
string literals are understood; anything else (real numbers, relational
operators, sets, functions such as SizeOf) is an error."""

from . import TranslationError
from .pascal_source import IDENTIFIER, NUMBER, STRING, SYMBOL

# The fixed-size integer types a constant may be cast to: their C type,
# their size in bytes and whether they are signed.
INTEGER_TYPES = {
    'byte': ('uint8_t', 1, False),
    'shortint': ('int8_t', 1, True),
    'word': ('uint16_t', 2, False),
    'smallint': ('int16_t', 2, True),
    'longword': ('uint32_t', 4, False),
    'cardinal': ('uint32_t', 4, False),
    'dword': ('uint32_t', 4, False),
    'longint': ('int32_t', 4, True),
    'qword': ('uint64_t', 8, False),
    'uint64': ('uint64_t', 8, False),
    'int64': ('int64_t', 8, True),
}

MULTIPLYING_OPERATORS = ('*', 'div', 'mod', 'and', 'shl', 'shr')
ADDING_OPERATORS = ('+', '-', 'or', 'xor')
C_OPERATORS = {'*': '*', 'div': '/', 'mod': '%', 'and': '&', 'shl': '<<', 'shr': '>>',
               '+': '+', '-': '-', 'or': '|', 'xor': '^'}
ASSOCIATIVE_OPERATORS = ('*', 'and', '+', 'or', 'xor')

INT32_RANGE = range(-2 ** 31, 2 ** 31)


class IntegerLiteral:
    def __init__(self, text, value):
        self.text = text
        self.value = value


class StringLiteral:
    def __init__(self, value):
        self.value = value


class NameReference:
    def __init__(self, name, location):
        self.name = name
        self.location = location


class UnaryOperation:
    def __init__(self, operator, operand):
        self.operator = operator
        self.operand = operand


class BinaryOperation:
    def __init__(self, operator, left, right):
        self.operator = operator
        self.left = left
        self.right = right


class TypeBound:
    """Low(T) or High(T) of an integer type."""

    def __init__(self, function, type_name):
        self.function = function
        self.type_name = type_name


class Typecast:
    def __init__(self, type_name, operand):
        self.type_name = type_name
        self.operand = operand


class ExpressionParser:
    """Parses one expression from tokens[position:], stopping at the first
    token that cannot continue it (; , .. ] and the like)."""

    def __init__(self, tokens, position):
        self.tokens = tokens
        self.position = position

    def peek(self):
        return self.tokens[self.position]

    def take(self):
        token = self.tokens[self.position]
        self.position += 1
        return token

    def parse(self):
        expression = self.parse_sum()
        token = self.peek()
        if token.is_symbol('=', '<>', '<', '>', '<=', '>=') or token.is_word('in', 'is', 'as'):
            raise TranslationError(token.location, 'operator %s is not supported in a constant' % token.text)
        if token.is_symbol('/'):
            raise TranslationError(token.location, 'real division is not supported in a constant')
        return expression

    def parse_sum(self):
        expression = self.parse_product()
        while True:
            token = self.peek()
            operator = token.text.lower() if token.kind in (IDENTIFIER, SYMBOL) else None
            if operator not in ADDING_OPERATORS:
                return expression
            self.take()
            expression = BinaryOperation(operator, expression, self.parse_product())

    def parse_product(self):
        expression = self.parse_factor()
        while True:
            token = self.peek()
            operator = token.text.lower() if token.kind in (IDENTIFIER, SYMBOL) else None
            if operator not in MULTIPLYING_OPERATORS:
                return expression
            self.take()
            expression = BinaryOperation(operator, expression, self.parse_factor())

    def parse_factor(self):
        token = self.take()
        if token.is_symbol('-', '+'):
            return UnaryOperation(token.text, self.parse_factor())
        if token.is_word('not'):
            return UnaryOperation('not', self.parse_factor())
        if token.is_symbol('('):
            expression = self.parse_sum()
            self.expect(')')
            return expression
        if token.kind == NUMBER:
            return IntegerLiteral(token.text, integer_value(token))
        if token.kind == STRING:
            return StringLiteral(token.text)
        if token.kind == IDENTIFIER:
            if self.peek().is_symbol('(') and token.is_word('low', 'high'):
                self.take()
                type_token = self.take()
                if type_token.kind != IDENTIFIER or type_token.text.lower() not in INTEGER_TYPES:
                    raise TranslationError(type_token.location, '%s(...) of %r is not supported in a constant'
                                           % (token.text, type_token.text))
                self.expect(')')
                return TypeBound(token.text.lower(), type_token.text.lower())
            if self.peek().is_symbol('('):
                if token.text.lower() not in INTEGER_TYPES:
                    raise TranslationError(token.location,
                                           '%s(...) is not supported in a constant' % token.text)
                self.take()
                operand = self.parse_sum()
                self.expect(')')
                return Typecast(token.text.lower(), operand)
            return NameReference(token.text, token.location)
        raise TranslationError(token.location, 'unexpected %r in a constant expression' % token.text)

    def expect(self, symbol):
        token = self.take()
        if not token.is_symbol(symbol):
            raise TranslationError(token.location, 'expected %r, found %r' % (symbol, token.text))


def integer_value(token):
    text = token.text
    if text.startswith('$'):
        return int(text[1:], 16)
    if text.startswith('%'):
        return int(text[1:], 2)
    if text.startswith('&'):
        return int(text[1:], 8)
    if not text.isdigit():
        raise TranslationError(token.location, 'real number %s is not supported' % text)
    return int(text)


def type_bound(function, type_name):
    _, size, signed = INTEGER_TYPES[type_name]
    bits = size * 8
    if function == 'low':
        return -(1 << (bits - 1)) if signed else 0
    return (1 << (bits - 1)) - 1 if signed else (1 << bits) - 1


def wrap_to_type(value, type_name):
    _, size, signed = INTEGER_TYPES[type_name]
    bits = size * 8
    value &= (1 << bits) - 1
    if signed and value >= 1 << (bits - 1):
        value -= 1 << bits
    return value


def evaluate(expression, lookup_value):
    """The value of expression (an int or a str); lookup_value(reference)
    gives the value of a named constant."""
    if isinstance(expression, IntegerLiteral):
        return expression.value
    if isinstance(expression, StringLiteral):
        return expression.value
    if isinstance(expression, NameReference):
        return lookup_value(expression)
    if isinstance(expression, TypeBound):
        return type_bound(expression.function, expression.type_name)
    if isinstance(expression, Typecast):
        return wrap_to_type(require_integer(evaluate(expression.operand, lookup_value)), expression.type_name)
    if isinstance(expression, UnaryOperation):
        operand = evaluate(expression.operand, lookup_value)
        if expression.operator == '+':
            return require_integer(operand)
        if expression.operator == '-':
            return -require_integer(operand)
        if isinstance(expression.operand, Typecast):
            # not of a typed value stays in its type (not LongWord(0) is
            # $FFFFFFFF).
            return wrap_to_type(~require_integer(operand), expression.operand.type_name)
        return ~require_integer(operand)
    left = evaluate(expression.left, lookup_value)
    right = evaluate(expression.right, lookup_value)
    operator = expression.operator
    if isinstance(left, str) or isinstance(right, str):
        if operator == '+' and isinstance(left, str) and isinstance(right, str):
            return left + right
        raise ValueError('operator %s on a string' % operator)
    if operator == '+':
        return left + right
    if operator == '-':
        return left - right
    if operator == '*':
        return left * right
    if operator == 'div':
        quotient = abs(left) // abs(right)
        return quotient if (left < 0) == (right < 0) else -quotient
    if operator == 'mod':
        remainder = abs(left) % abs(right)
        return remainder if left >= 0 else -remainder
    if operator == 'and':
        return left & right
    if operator == 'or':
        return left | right
    if operator == 'xor':
        return left ^ right
    if operator == 'shl':
        return left << right
    if operator == 'shr':
        return left >> right
    raise ValueError('unknown operator %s' % operator)


def require_integer(value):
    if not isinstance(value, int):
        raise ValueError('a string where an integer is needed')
    return value


class CRendering:
    """C text of an expression and the kind of integer C gives it ('int',
    'uint32', 'int64' or 'uint64'), which decides when a wider operand is
    needed for C to compute what Free Pascal computes in 64 bits."""

    def __init__(self, text, kind, is_atom):
        self.text = text
        self.kind = kind
        self.is_atom = is_atom


def literal_kind(value, is_decimal):
    if value in INT32_RANGE:
        return 'int'
    if not is_decimal and 0 <= value < 2 ** 32:
        return 'uint32'
    if -2 ** 63 <= value < 2 ** 63:
        return 'int64'
    return 'uint64'


def widest_kind(first, second):
    order = ('int', 'uint32', 'int64', 'uint64')
    return order[max(order.index(first), order.index(second))]


def render_c(expression, lookup_value, lookup_c_name, lookup_kind):
    """The C form of expression. lookup_c_name(reference) is the C name of a
    constant and lookup_kind(reference) the kind of its C value."""
    if isinstance(expression, IntegerLiteral):
        text = expression.text
        is_decimal = text.isdigit()
        if text.startswith('$'):
            text = '0x' + text[1:].upper()
        elif not is_decimal:
            text = str(expression.value)
        return CRendering(text, literal_kind(expression.value, is_decimal), True)
    if isinstance(expression, StringLiteral):
        return CRendering(c_string_literal(expression.value), 'string', True)
    if isinstance(expression, NameReference):
        return CRendering(lookup_c_name(expression), lookup_kind(expression), True)
    if isinstance(expression, TypeBound):
        c_type, size, signed = INTEGER_TYPES[expression.type_name]
        if expression.function == 'low' and not signed:
            return CRendering('0', 'int', True)
        macro = c_type[:-2].upper() + ('_MIN' if expression.function == 'low' else '_MAX')
        kind = ('int64' if signed else 'uint64') if size == 8 else ('int' if signed or size < 4 else 'uint32')
        return CRendering(macro, kind, True)
    if isinstance(expression, Typecast):
        c_type, size, signed = INTEGER_TYPES[expression.type_name]
        operand = render_c(expression.operand, lookup_value, lookup_c_name, lookup_kind)
        kind = ('int64' if signed else 'uint64') if size == 8 else ('int' if signed or size < 4 else 'uint32')
        return CRendering('((%s)%s)' % (c_type, parenthesized(operand)), kind, True)
    if isinstance(expression, UnaryOperation):
        operand = render_c(expression.operand, lookup_value, lookup_c_name, lookup_kind)
        operator = {'+': '+', '-': '-', 'not': '~'}[expression.operator]
        if operand.kind == 'string':
            raise ValueError('operator %s on a string' % expression.operator)
        return CRendering('%s%s' % (operator, parenthesized(operand)), operand.kind, False)
    left = render_c(expression.left, lookup_value, lookup_c_name, lookup_kind)
    right = render_c(expression.right, lookup_value, lookup_c_name, lookup_kind)
    if 'string' in (left.kind, right.kind):
        # Adjacent C string literals are joined.
        return CRendering('%s %s' % (left.text, right.text), 'string', False)
    value = evaluate(expression, lookup_value)
    kind = widest_kind(left.kind, right.kind)
    if expression.operator in ('shl',):
        kind = left.kind
    fits = value in INT32_RANGE or (kind == 'uint32' and 0 <= value < 2 ** 32) or kind in ('int64', 'uint64')
    left_text = child_text(left, expression.operator, expression.left)
    if not fits:
        # Free Pascal computes in 64 bits; C would overflow an int.
        left_text = '((int64_t)%s)' % parenthesized(left)
        kind = 'int64'
    right_text = child_text(right, expression.operator, expression.right, is_right=True)
    return CRendering('%s %s %s' % (left_text, C_OPERATORS[expression.operator], right_text), kind, False)


def child_text(rendering, parent_operator, child, is_right=False):
    if rendering.is_atom:
        return rendering.text
    if (not is_right and isinstance(child, BinaryOperation) and child.operator == parent_operator
            and parent_operator in ASSOCIATIVE_OPERATORS):
        return rendering.text
    return '(%s)' % rendering.text


def parenthesized(rendering):
    return rendering.text if rendering.is_atom else '(%s)' % rendering.text


def c_string_literal(value):
    pieces = ['"']
    for byte in value.encode('utf-8'):
        if byte == 0x22 or byte == 0x5C:
            pieces.append('\\' + chr(byte))
        elif 32 <= byte < 127:
            pieces.append(chr(byte))
        else:
            pieces.append('\\%03o' % byte)
    pieces.append('"')
    return ''.join(pieces)


def array_length_c(low, high, lookup_value, lookup_c_name, lookup_kind, location):
    """The C dimension of array[low..high]: high's constant itself for the
    usual array[0..Capacity - 1], otherwise a number."""
    if evaluate(low, lookup_value) != 0:
        raise TranslationError(location, 'an array must start at index 0 to be translated to C')
    if (isinstance(high, BinaryOperation) and high.operator == '-' and isinstance(high.right, IntegerLiteral)
            and high.right.value == 1):
        return render_c(high.left, lookup_value, lookup_c_name, lookup_kind).text
    return str(evaluate(high, lookup_value) + 1)
