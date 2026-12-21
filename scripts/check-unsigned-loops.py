#!/usr/bin/env python3
"""Finds for-loops whose unsigned counter can wrap when a count is zero.

In Free Pascal a for-loop's bounds are converted to the counter's type. With
an unsigned counter (Byte, Word, LongWord, QWord, SizeUInt, PtrUInt, ... or
an alias or non-negative subrange of one) an upper bound such as
"Count - 1" becomes the type's largest value when Count is 0, and the loop
runs about four billion (or 2^64) times instead of not at all:

    var Index: LongWord;
    for Index := 0 to Count - 1 do       { Count = 0: 4294967296 passes }
    for Index := Count - 1 downto 0 do   { the same, backwards }
    for Index := 0 to High(Items) do     { Items empty: High = -1 }

This script flags such loops: an unsigned counter (a local, parameter or
unit-level variable, resolved through nested routines and the type aliases
declared anywhere in the scanned trees) together with

  - a "to" loop whose upper bound has a subtraction or Pred() that is not a
    constant expression, or is High() of a dynamic or open array;
  - a "downto" loop whose start or lower bound has such a subtraction (or
    whose start is High() of a dynamic or open array).

Fix one by making the counter signed (Integer, LongInt, Int64, SizeInt)
when its values fit, or by guarding the loop (if Count > 0 then). A loop
whose bound truly cannot wrap may carry a reviewed exemption, a comment on
the loop's first or last header line that says why:

    for Index := 0 to Count - 1 do { unsigned-loop: Count >= 1 (checked above) }

    scripts/check-unsigned-loops.py              check kernel/, shared/,
                                                 rtl/, userland/, tools/,
                                                 hal/ and boot/
    scripts/check-unsigned-loops.py PATH...      check these files or trees
    scripts/check-unsigned-loops.py --exempted   also list exempted loops

Exits 1 when a loop is flagged.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_TREES = ['kernel', 'shared', 'rtl', 'userland', 'tools', 'hal', 'boot']
SOURCE_SUFFIXES = ('.pas', '.pp', '.inc', '.lpr', '.dpr')

UNSIGNED_BASE = {
    'byte', 'word', 'longword', 'dword', 'cardinal', 'qword', 'uint8',
    'uint16', 'uint32', 'uint64', 'sizeuint', 'ptruint', 'nativeuint',
    'valuint', 'aluuint', 'codepointer', 'thandle',
}
# Types that are known not to be unsigned integers, so an alias of the same
# name declared somewhere for a different purpose does not make them so.
SIGNED_BASE = {
    'shortint', 'smallint', 'integer', 'longint', 'int64', 'int8', 'int16',
    'int32', 'sizeint', 'ptrint', 'nativeint', 'valsint', 'alusint',
    'char', 'ansichar', 'widechar', 'boolean', 'bytebool', 'wordbool',
    'longbool', 'qwordbool', 'boolean8', 'boolean16', 'boolean32',
    'boolean64',
}
ROUTINE_WORDS = {'procedure', 'function', 'constructor', 'destructor', 'operator'}
DIRECTIVES = {
    'inline', 'overload', 'override', 'virtual', 'dynamic', 'abstract',
    'reintroduce', 'cdecl', 'stdcall', 'register', 'pascal', 'safecall',
    'assembler', 'nostackframe', 'forward', 'external', 'public', 'export',
    'alias', 'interrupt', 'noreturn', 'static', 'deprecated', 'platform',
    'experimental', 'unimplemented', 'iocheck', 'local', 'far', 'near',
    'ms_abi_default', 'ms_abi_cdecl', 'sysv_abi_default', 'sysv_abi_cdecl',
    'vectorcall', 'compilerproc', 'internproc', 'internconst', 'rtlproc',
    'weakexternal', 'varargs', 'mwpascal', 'hardfloat', 'section', 'message',
    'final', 'cppdecl', 'oldfpccall', 'saveregisters', 'softfloat', 'winapi',
    'cblock', 'syscall', 'enumerator', 'dispid', 'interrupt', 'noinline',
    'cvar',
}
NO_BODY_DIRECTIVES = {'forward', 'external', 'internproc', 'internconst',
                      'weakexternal', 'abstract'}
EXEMPTION = re.compile(r'unsigned-loop:\s*(\S.*)', re.S)


class Token:
    __slots__ = ('kind', 'text', 'low', 'file', 'line', 'pos')

    def __init__(self, kind, text, file, line, pos=0):
        self.kind = kind          # 'id', 'num', 'str', 'sym', 'inc'
        self.text = text
        self.low = text.lower() if kind == 'id' else text
        self.file = file
        self.line = line
        self.pos = pos

    def __repr__(self):
        return f'{self.text}@{self.line}'


IDENT = re.compile(r'&?[A-Za-z_][A-Za-z0-9_]*')
NUMBER = re.compile(r'\$[0-9A-Fa-f_]+|%[01_]+|&[0-7]+|[0-9][0-9_]*(?:\.(?!\.)[0-9]*)?(?:[eE][+-]?[0-9]+)?')
SYMBOLS = (':=', '..', '<=', '>=', '<>', '**', '><', '+=', '-=', '*=', '/=')
INCLUDE = re.compile(r'\{\$(?:i|include)\s+([^}%\s+\-][^}]*?)\s*\}', re.I)


def tokenize(text, file, exemptions):
    """Splits Pascal source into tokens; records exemption comments by line."""
    tokens = []
    i = 0
    n = len(text)
    line = 1
    while i < n:
        c = text[i]
        if c == '\n':
            line += 1
            i += 1
        elif c in ' \t\r\f\v':
            i += 1
        elif c == '/' and text.startswith('//', i):
            j = text.find('\n', i)
            j = n if j < 0 else j
            note_exemption(text[i:j], file, line, exemptions)
            i = j
        elif c == '{':
            j = text.find('}', i + 1)
            j = n if j < 0 else j + 1
            comment = text[i:j]
            m = INCLUDE.match(comment)
            if m:
                tokens.append(Token('inc', m.group(1).strip().strip("'"), file, line, i))
            else:
                note_exemption(comment, file, line, exemptions)
            line += comment.count('\n')
            i = j
        elif c == '(' and text.startswith('(*', i):
            j = text.find('*)', i + 2)
            j = n if j < 0 else j + 2
            comment = text[i:j]
            note_exemption(comment, file, line, exemptions)
            line += comment.count('\n')
            i = j
        elif c == "'" or (c == '#' and i + 1 < n and text[i + 1] in '0123456789$'):
            # A string: quoted parts and #char codes run together.
            j = i
            while j < n:
                if text[j] == "'":
                    k = j + 1
                    while k < n:
                        if text[k] == "'":
                            if k + 1 < n and text[k + 1] == "'":
                                k += 2
                                continue
                            break
                        if text[k] == '\n':
                            break
                        k += 1
                    j = k + 1
                elif text[j] == '#' and j + 1 < n and text[j + 1] in '0123456789$':
                    m = NUMBER.match(text, j + 1)
                    j = m.end() if m else j + 1
                else:
                    break
            tokens.append(Token('str', 'S', file, line, i))
            i = j
        else:
            m = IDENT.match(text, i)
            if m and not (c == '&' and text[i + 1:i + 2].isdigit()):
                word = m.group(0).lstrip('&')
                tokens.append(Token('id', word, file, line, i))
                i = m.end()
                continue
            m = NUMBER.match(text, i)
            if m and m.end() > i + (1 if c in '$%&' else 0):
                tokens.append(Token('num', m.group(0), file, line, i))
                i = m.end()
                continue
            for s in SYMBOLS:
                if text.startswith(s, i):
                    tokens.append(Token('sym', s, file, line, i))
                    i += len(s)
                    break
            else:
                tokens.append(Token('sym', c, file, line, i))
                i += 1
    return tokens


def note_exemption(comment, file, line, exemptions):
    m = EXEMPTION.search(comment)
    if m:
        reason = m.group(1).strip().rstrip('}').rstrip('*)').strip()
        if reason:
            last = line + comment.count('\n')
            for at in range(line, last + 1):
                exemptions[(file, at)] = reason


class Scope:
    def __init__(self, parent, name):
        self.parent = parent
        self.name = name
        self.vars = {}     # lower name -> type tokens (list of lowered texts)

    def lookup(self, name):
        scope = self
        while scope is not None:
            if name in scope.vars:
                return scope.vars[name]
            scope = scope.parent
        return None


class Source:
    """A file's tokens with its {$I} includes spliced in."""

    def __init__(self, checker, path):
        self.checker = checker
        self.path = path

    def tokens(self, path, depth=0):
        exemptions = self.checker.exemptions
        try:
            with open(os.path.join(ROOT, path), encoding='utf-8', errors='replace') as f:
                text = f.read()
        except OSError:
            return []
        out = []
        for token in tokenize(text, path, exemptions):
            if token.kind == 'inc':
                included = self.checker.resolve_include(path, token.text)
                if included and depth < 8:
                    self.checker.included.add(included)
                    out.extend(self.tokens(included, depth + 1))
                continue
            out.append(token)
        return out


class Checker:
    def __init__(self, files):
        self.files = files
        self.by_name = {}
        for path in files:
            self.by_name.setdefault(os.path.basename(path).lower(), []).append(path)
        self.exemptions = {}
        self.included = set()
        self.aliases = {}      # lower type name -> list of type token lists
        self.constants = set()  # lower names declared in const sections
        self.findings = []     # (file, line, message, exemption or None)
        self.unresolved = 0
        self.loops = 0

    def resolve_include(self, from_path, name):
        candidate = os.path.normpath(os.path.join(os.path.dirname(from_path), name))
        if os.path.exists(os.path.join(ROOT, candidate)):
            return candidate
        for path in self.by_name.get(os.path.basename(name).lower(), []):
            return path
        return None

    # ---- pass 1: collect type aliases and constants everywhere ----------

    def collect(self, tokens):
        n = len(tokens)
        i = 0
        section = None
        while i < n:
            t = tokens[i]
            low = t.low if t.kind == 'id' else None
            if low in ('type', 'const', 'resourcestring'):
                section = low
            elif low in ('var', 'threadvar', 'begin', 'implementation', 'interface',
                         'procedure', 'function', 'constructor', 'destructor', 'label',
                         'uses', 'property') and not (low == 'interface' and i > 0 and tokens[i - 1].text == '='):
                section = None
            elif low and section and i + 1 < n and tokens[i + 1].text in ('=', ':') \
                    and (i == 0 or tokens[i - 1].text in (';', 'type', 'const', 'resourcestring')
                         or tokens[i - 1].low in ('type', 'const', 'resourcestring')):
                if section == 'const':
                    self.constants.add(low)
                elif tokens[i + 1].text == '=':
                    j = i + 2
                    depth = 0
                    body = []
                    while j < n:
                        x = tokens[j]
                        if x.text in ('(', '['):
                            depth += 1
                        elif x.text in (')', ']'):
                            depth -= 1
                        elif x.text == ';' and depth <= 0:
                            break
                        body.append(x.low if x.kind == 'id' else x.text)
                        if len(body) > 12:
                            break
                        j += 1
                    if body and body[0] not in ('record', 'class', 'object', 'interface',
                                                'packed', 'bitpacked', 'procedure',
                                                'function', 'reference'):
                        self.aliases.setdefault(low, []).append(body)
            i += 1

    def is_unsigned(self, type_tokens, seen=None):
        if not type_tokens:
            return False
        seen = seen or set()
        words = list(type_tokens)
        if words[0] == 'type':
            words = words[1:]
        # A qualified name: System.LongWord.
        while len(words) >= 3 and words[1] == '.':
            words = words[2:]
        if '..' in words:
            low = words[:words.index('..')]
            if len(low) == 1 and re.fullmatch(r'\$[0-9a-f_]+|%[01]+|[0-9]+', low[0], re.I):
                return True
            return False
        if len(words) != 1:
            return False
        name = words[0]
        if name in UNSIGNED_BASE:
            return True
        if name in SIGNED_BASE or name in seen:
            return False
        seen.add(name)
        return any(self.is_unsigned(body, seen) for body in self.aliases.get(name, []))

    def is_dynamic_array(self, type_tokens, seen=None):
        if not type_tokens:
            return False
        seen = seen or set()
        words = list(type_tokens)
        if words[:2] == ['array', 'of']:
            return True
        if len(words) == 1 and words[0] not in seen:
            seen.add(words[0])
            if words[0] in ('tbytes', 'rawbytestring'):
                return words[0] == 'tbytes'
            return any(self.is_dynamic_array(body, seen) for body in self.aliases.get(words[0], []))
        return False

    # ---- pass 2: parse routines and check loops -------------------------

    def check_file(self, path):
        tokens = Source(self, path).tokens(path)
        self.parse_unit(tokens, path)

    def parse_unit(self, tokens, path):
        self.tokens = tokens
        self.n = len(tokens)
        unit = Scope(None, path)
        # Until "interface" says otherwise (a program, an include file):
        # routine headers have bodies.
        mode = 'impl'
        i = 0
        while i < self.n:
            i = self.parse_declarations(i, unit, mode, top=True)
            if i >= self.n:
                break
            low = tokens[i].low
            if low == 'interface':
                mode = 'interface'
                i += 1
            elif low == 'implementation':
                mode = 'impl'
                i += 1
            elif low in ('begin', 'initialization', 'finalization', 'asm'):
                i = self.parse_body(i, unit)
            else:
                i += 1

    def at(self, i):
        return self.tokens[i] if i < self.n else None

    def skip_to_semicolon(self, i):
        """Index after the ';' that ends a declaration (paren depth 0)."""
        depth = 0
        while i < self.n:
            t = self.tokens[i]
            if t.text in ('(', '['):
                depth += 1
            elif t.text in (')', ']'):
                depth = max(0, depth - 1)
            elif t.text == ';' and depth == 0:
                return i + 1
            elif t.kind == 'id' and t.low in ('record', 'object') and depth == 0:
                i = self.skip_type_body(i)
                continue
            i += 1
        return i

    def skip_type_body(self, i):
        """From a record/class/object/interface keyword to after its 'end'."""
        depth = 0
        while i < self.n:
            t = self.tokens[i]
            if t.kind == 'id':
                if t.low in ('record', 'object', 'class', 'interface', 'dispinterface',
                             'objcclass', 'objcprotocol', 'cppclass') and self.opens_type_body(i):
                    depth += 1
                elif t.low == 'end':
                    depth -= 1
                    if depth <= 0:
                        return i + 1
            i += 1
        return i

    def opens_type_body(self, i):
        t = self.tokens[i]
        prev = self.tokens[i - 1] if i > 0 else None
        nxt = self.at(i + 1)
        prev_text = prev.low if prev is not None and prev.kind == 'id' else (prev.text if prev else '')
        if t.low == 'record':
            return prev_text in ('=', 'packed', 'bitpacked', ':', 'of', '(', ',')
        if prev_text not in ('=', 'packed', 'bitpacked'):
            return False
        if nxt is None:
            return False
        if t.low in ('class', 'objcclass') and nxt.low == 'of':
            return False
        if nxt.text == ';':
            return False
        if nxt.text == '(':
            # class(TBase); with no body
            depth = 0
            j = i + 1
            while j < self.n:
                if self.tokens[j].text == '(':
                    depth += 1
                elif self.tokens[j].text == ')':
                    depth -= 1
                    if depth == 0:
                        break
                j += 1
            after = self.at(j + 1)
            return not (after is not None and after.text == ';')
        return True

    def parse_declarations(self, i, scope, mode, top=False):
        """Parses declarations; returns the index of begin/asm or a unit keyword."""
        section = None
        while i < self.n:
            t = self.tokens[i]
            low = t.low if t.kind == 'id' else None
            if low in ('begin', 'asm', 'initialization', 'finalization'):
                return i
            if low in ('implementation',):
                return i
            if low == 'interface' and (i == 0 or self.tokens[i - 1].text == ';'):
                return i
            if low == 'end' and top:
                i += 1
                continue
            if low in ('unit', 'program', 'library', 'package'):
                i = self.skip_to_semicolon(i)
                continue
            if low in ('uses', 'exports', 'label'):
                i = self.skip_to_semicolon(i + 1)
                section = None
                continue
            if low in ('var', 'threadvar', 'const', 'resourcestring', 'type'):
                section = low
                i += 1
                continue
            if low == 'class' and self.at(i + 1) is not None and self.at(i + 1).low in ROUTINE_WORDS:
                i += 1
                continue
            if low in ('generic',) and self.at(i + 1) is not None and self.at(i + 1).low in ROUTINE_WORDS:
                i += 1
                continue
            if low in ROUTINE_WORDS:
                i = self.parse_routine(i, scope, mode)
                section = None
                continue
            if section in ('var', 'threadvar') and t.kind == 'id':
                i = self.parse_var_entry(i, scope)
                continue
            if section == 'type' and t.kind == 'id':
                i = self.parse_type_entry(i)
                continue
            if section in ('const', 'resourcestring') and t.kind == 'id':
                i = self.skip_to_semicolon(i)
                i = self.skip_directives(i)
                continue
            i += 1
        return i

    def skip_directives(self, i):
        while i < self.n:
            t = self.tokens[i]
            nxt = self.at(i + 1)
            if t.kind == 'id' and t.low in DIRECTIVES and not (nxt is not None and nxt.text in (':', ',')):
                i = self.skip_to_semicolon(i)
            else:
                break
        return i

    def parse_var_entry(self, i, scope):
        names = []
        while i < self.n:
            t = self.tokens[i]
            if t.kind == 'id':
                names.append(t.low)
                i += 1
                if self.at(i) is not None and self.at(i).text == ',':
                    i += 1
                    continue
            break
        t = self.at(i)
        if t is None or t.text != ':':
            return max(i, self.skip_to_semicolon(i))
        start = i + 1
        end = self.skip_to_semicolon(start)
        type_tokens = []
        for x in self.tokens[start:end - 1]:
            if x.text in ('=',) or (x.kind == 'id' and x.low in ('absolute',)):
                break
            type_tokens.append(x.low if x.kind == 'id' else x.text)
        for name in names:
            scope.vars[name] = type_tokens
        return self.skip_directives(end)

    def parse_type_entry(self, i):
        j = i
        while j < self.n and self.tokens[j].text != '=' and self.tokens[j].text != ';':
            j += 1
        if j >= self.n or self.tokens[j].text != '=':
            return j + 1
        j += 1
        # skip 'packed', 'type', etc.
        while j < self.n:
            t = self.tokens[j]
            if t.kind == 'id' and t.low in ('record', 'object', 'class', 'interface',
                                            'dispinterface', 'objcclass', 'objcprotocol',
                                            'cppclass') and self.opens_type_body(j):
                j = self.skip_type_body(j)
                return self.skip_directives(self.skip_to_semicolon(j))
            if t.text == ';':
                return self.skip_directives(j + 1)
            if t.kind == 'id' and t.low in ('procedure', 'function', 'reference'):
                return self.skip_directives(self.skip_to_semicolon(j))
            if t.text in ('(', '['):
                return self.skip_directives(self.skip_to_semicolon(j))
            j += 1
        return j

    def parse_params(self, i, scope):
        """From '(' parses parameter names and types into scope."""
        depth = 0
        group = []
        while i < self.n:
            t = self.tokens[i]
            if t.text == '(':
                depth += 1
                i += 1
                continue
            if t.text == ')':
                depth -= 1
                i += 1
                if depth == 0:
                    return i
                continue
            if depth == 1 and t.kind == 'id' and t.low in ('var', 'const', 'out', 'constref'):
                i += 1
                continue
            if depth == 1 and t.kind == 'id':
                group.append(t.low)
                i += 1
                continue
            if depth == 1 and t.text == ':':
                j = i + 1
                type_tokens = []
                inner = 0
                while j < self.n:
                    x = self.tokens[j]
                    if x.text in ('(', '['):
                        inner += 1
                    elif x.text in (')', ']'):
                        if inner == 0:
                            break
                        inner -= 1
                    elif x.text in (';', '=') and inner == 0:
                        break
                    type_tokens.append(x.low if x.kind == 'id' else x.text)
                    j += 1
                for name in group:
                    scope.vars[name] = type_tokens
                group = []
                i = j
                continue
            if depth == 1 and t.text == ';':
                group = []
            i += 1
        return i

    def parse_routine(self, i, outer, mode):
        kind = self.tokens[i].low
        prev = self.tokens[i - 1] if i > 0 else None
        if prev is not None and prev.low in ('=', ':', 'of', '('):
            # A procedural type.
            return self.skip_to_semicolon(i)
        name = self.at(i + 1)
        scope = Scope(outer, name.text if name is not None else '?')
        j = i + 1
        # Name (possibly qualified, generic parameters) up to '(' ':' or ';'.
        while j < self.n and self.tokens[j].text not in ('(', ':', ';'):
            j += 1
        if j < self.n and self.tokens[j].text == '(':
            j = self.parse_params(j, scope)
        # Result type and the header's ';'.
        if kind in ('function', 'operator') and j < self.n and self.tokens[j].text == ':':
            k = j + 1
            result = []
            while k < self.n and self.tokens[k].text != ';':
                result.append(self.tokens[k].low if self.tokens[k].kind == 'id' else self.tokens[k].text)
                k += 1
            scope.vars['result'] = result
            if name is not None and name.kind == 'id':
                scope.vars.setdefault(name.low, result)
        j = self.skip_to_semicolon(j)
        no_body = mode == 'interface'
        while j < self.n:
            t = self.tokens[j]
            if t.kind == 'id' and t.low in DIRECTIVES:
                if t.low in NO_BODY_DIRECTIVES:
                    no_body = True
                j = self.skip_to_semicolon(j)
            elif t.text == '[':
                j = self.skip_to_semicolon(j)
            else:
                break
        if no_body:
            return j
        j = self.parse_declarations(j, scope, 'impl')
        t = self.at(j)
        if t is not None and t.low in ('begin', 'asm'):
            j = self.parse_body(j, scope)
            if self.at(j) is not None and self.at(j).text == ';':
                j += 1
        return j

    def parse_body(self, i, scope):
        """From begin/asm/initialization to after the matching end."""
        first = self.tokens[i]
        if first.low == 'asm':
            return self.skip_asm(i)
        depth = 1
        i += 1
        while i < self.n:
            t = self.tokens[i]
            if t.kind == 'id':
                if t.low == 'asm':
                    i = self.skip_asm(i)
                    continue
                if t.low in ('begin', 'case', 'try'):
                    depth += 1
                elif t.low == 'end':
                    depth -= 1
                    if depth == 0:
                        return i + 1
                elif t.low == 'finalization' and first.low == 'initialization':
                    i += 1
                    continue
                elif t.low == 'for':
                    self.check_loop(i, scope)
            i += 1
        return i

    def skip_asm(self, i):
        i += 1
        while i < self.n:
            if self.tokens[i].kind == 'id' and self.tokens[i].low == 'end':
                return i + 1
            i += 1
        return i

    # ---- loops ----------------------------------------------------------

    def check_loop(self, i, scope):
        var = self.at(i + 1)
        assign = self.at(i + 2)
        if var is None or assign is None or var.kind != 'id' or assign.text != ':=':
            return
        j = i + 3
        depth = 0
        start = []
        direction = None
        while j < self.n:
            t = self.tokens[j]
            if t.text in ('(', '['):
                depth += 1
            elif t.text in (')', ']'):
                depth -= 1
            elif depth == 0 and t.kind == 'id' and t.low in ('to', 'downto'):
                direction = t.low
                break
            elif t.text == ';' or (t.kind == 'id' and t.low in ('do', 'begin', 'end')):
                return
            start.append(t)
            j += 1
        if direction is None:
            return
        j += 1
        bound = []
        depth = 0
        while j < self.n:
            t = self.tokens[j]
            if t.text in ('(', '['):
                depth += 1
            elif t.text in (')', ']'):
                depth -= 1
            elif depth == 0 and t.kind == 'id' and t.low == 'do':
                break
            elif t.text == ';':
                return
            bound.append(t)
            j += 1
        if j >= self.n:
            return
        self.loops += 1
        type_tokens = scope.lookup(var.low)
        if type_tokens is None:
            self.unresolved += 1
            return
        if not self.is_unsigned(type_tokens):
            return
        reasons = []
        guards = self.guard_conditions(i)
        if direction == 'to':
            why = self.risky(bound, scope, high_counts=True)
            if why and not self.guarded(guards, bound, start):
                reasons.append(f'upper bound "{self.text(bound)}" {why}')
        else:
            why = self.risky(start, scope, high_counts=True)
            if why and not self.guarded(guards, start):
                reasons.append(f'start "{self.text(start)}" {why}')
            why = self.risky(bound, scope, high_counts=False)
            if why and not self.guarded(guards, bound):
                reasons.append(f'lower bound "{self.text(bound)}" {why}')
        if not reasons:
            return
        first_line = self.tokens[i].line
        last_line = self.tokens[j].line
        path = self.tokens[i].file
        exemption = None
        for line in range(first_line, last_line + 1):
            exemption = self.exemptions.get((path, line)) or exemption
        type_text = ' '.join(type_tokens)
        message = (f'for {var.text} ({type_text}) {direction}: '
                   + '; '.join(reasons) + ' can wrap')
        self.findings.append((path, first_line, message, exemption))

    # ---- guards: "if Count > 0 then for Index := 0 to Count - 1 do" ------

    def guard_conditions(self, i):
        """What holds where the loop at i starts: the conjuncts of the
        if-condition whose then-branch it is, and the negated disjuncts of an
        "if ... then Exit;" (or Break, Continue) just before it."""
        facts = []
        if i >= 2 and self.tokens[i - 1].kind == 'id' and self.tokens[i - 1].low == 'then':
            facts += self.split(self.condition_before(i - 1), 'and')
        if i >= 4 and self.tokens[i - 1].text == ';':
            k = i - 2
            if self.tokens[k].text == ')':
                depth = 0
                while k > 0:
                    if self.tokens[k].text == ')':
                        depth += 1
                    elif self.tokens[k].text == '(':
                        depth -= 1
                        if depth == 0:
                            break
                    k -= 1
                k -= 1
            t = self.tokens[k]
            if t.kind == 'id' and t.low in ('exit', 'break', 'continue') and k > 0 and \
                    self.tokens[k - 1].kind == 'id' and self.tokens[k - 1].low == 'then':
                for part in self.split(self.condition_before(k - 1), 'or'):
                    fact = self.negate(part)
                    if fact:
                        facts.append(fact)
        return facts

    def condition_before(self, then_index):
        """The tokens between an if and the then at then_index."""
        k = then_index - 1
        depth = 0
        while k >= 0:
            t = self.tokens[k]
            if t.text in (')', ']'):
                depth += 1
            elif t.text in ('(', '['):
                depth -= 1
            elif depth == 0 and t.kind == 'id' and t.low == 'if':
                return self.tokens[k + 1:then_index]
            elif depth == 0 and (t.text == ';' or (t.kind == 'id' and t.low in (
                    'begin', 'then', 'do', 'else', 'end', 'of', 'repeat', 'try'))):
                return []
            k -= 1
        return []

    def split(self, tokens, word):
        """The parts of a condition joined by word (and, or) at the top
        level; none if the other one joins them too."""
        parts = [[]]
        depth = 0
        for t in tokens:
            if t.text in ('(', '['):
                depth += 1
            elif t.text in (')', ']'):
                depth -= 1
            elif depth == 0 and t.kind == 'id' and t.low in ('and', 'or', 'xor'):
                if t.low != word:
                    return []
                parts.append([])
                continue
            parts[-1].append(t)
        return [self.normal(part) for part in parts if part]

    @staticmethod
    def negate(condition):
        m = re.fullmatch(r'(.+?)(<=|=|<)(\d+)', condition)
        if m:
            left, operator, value = m.groups()
        else:
            m = re.fullmatch(r'(\d+)(>=|=|>)(.+)', condition)
            if not m:
                return None
            value, operator, left = m.groups()
            operator = {'>=': '<=', '=': '=', '>': '<'}[operator]
        if operator == '=':
            return left + '<>' + value if value == '0' else None
        return left + ('>=' if operator == '<' else '>') + value

    @staticmethod
    def normal(tokens):
        text = ''.join(t.low if t.kind == 'id' else t.text for t in tokens)
        while text.startswith('(') and text.endswith(')') and Checker.balanced(text[1:-1]):
            text = text[1:-1]
        return text

    @staticmethod
    def balanced(text):
        depth = 0
        for c in text:
            if c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
                if depth < 0:
                    return False
        return depth == 0

    CASTS = re.compile(r'^(?:longint|longword|integer|cardinal|dword|qword|int64|uint64|sizeint|sizeuint|'
                       r'ptrint|ptruint|nativeint|nativeuint|word|byte|smallint)\((.*)\)$')

    def guarded(self, conditions, expr, start=()):
        """Whether one of the conditions keeps expr from going below zero
        (or, for "to Start + Count - 1", below Start)."""
        if not conditions:
            return False
        text = self.normal(expr)
        m = re.fullmatch(r'(.+)-(\d+)', text)
        if m and self.balanced(m.group(1)):
            operand, amount = m.group(1), int(m.group(2))
        elif text.startswith('pred(') and text.endswith(')') and self.balanced(text[5:-1]):
            operand, amount = text[5:-1], 1
        elif text.startswith('high(') and text.endswith(')') and self.balanced(text[5:-1]):
            operand, amount = 'length(' + text[5:-1] + ')', 1
        else:
            return False
        operands = {operand}
        while operand.startswith('(') and operand.endswith(')') and self.balanced(operand[1:-1]):
            operand = operand[1:-1]
            operands.add(operand)
        cast = self.CASTS.match(operand)
        if cast and self.balanced(cast.group(1)):
            operands.add(cast.group(1))
        first = self.normal(start) + '+' if start else None
        if first and operand.startswith(first) and self.balanced(operand[len(first):]):
            operands.add(operand[len(first):])
        for condition in conditions:
            m = re.fullmatch(r'(.+?)(>=|<>|>)(\d+)', condition)
            if m:
                left, operator, value = m.group(1), m.group(2), int(m.group(3))
            else:
                m = re.fullmatch(r'(\d+)(<=|<>|<)(.+)', condition)
                if not m:
                    continue
                value, operator, left = int(m.group(1)), {'<=': '>=', '<>': '<>', '<': '>'}[m.group(2)], m.group(3)
            cast = self.CASTS.match(left)
            if left not in operands and not (cast and cast.group(1) in operands):
                continue
            if (operator == '>' and value >= amount - 1) or (operator == '>=' and value >= amount) or \
                    (operator == '<>' and value == 0 and amount == 1):
                return True
        return False

    @staticmethod
    def text(tokens):
        out = ' '.join(t.text for t in tokens)
        out = re.sub(r'\s*([.^\])\],])', r'\1', out)
        out = re.sub(r'([(\[@.])\s*', r'\1', out)
        out = re.sub(r'(\w) \(', r'\1(', out)
        return out

    def risky(self, expr, scope, high_counts):
        """Why the expression can go below zero, or None."""
        has_minus = False
        has_pred = False
        variable = False
        dynamic_high = False
        k = 0
        n = len(expr)
        while k < n:
            t = expr[k]
            if t.kind == 'sym' and t.text == '-' and k > 0:
                p = expr[k - 1]
                if p.kind in ('id', 'num', 'str') or p.text in (')', ']', '^'):
                    if not (p.kind == 'id' and p.low in ('and', 'or', 'xor', 'not', 'div', 'mod', 'shl', 'shr')):
                        has_minus = True
            if t.kind == 'id':
                nxt = expr[k + 1] if k + 1 < n else None
                if t.low in ('sizeof', 'bitsizeof', 'typeof', 'default') and nxt is not None and nxt.text == '(':
                    k = self.skip_parens(expr, k + 1)
                    continue
                if t.low in ('high', 'low') and nxt is not None and nxt.text == '(':
                    close = self.skip_parens(expr, k + 1)
                    inner = expr[k + 2:close - 1]
                    if len(inner) == 1 and inner[0].kind == 'id':
                        declared = scope.lookup(inner[0].low)
                        if declared is None:
                            pass  # a type or a constant: constant
                        elif self.is_dynamic_array(declared):
                            variable = True
                            if t.low == 'high' and high_counts:
                                dynamic_high = True
                        elif not (declared and declared[0] in ('array', 'packed', 'string', 'shortstring')):
                            variable = True
                    else:
                        variable = True
                    k = close
                    continue
                if t.low == 'pred' and nxt is not None and nxt.text == '(':
                    has_pred = True
                elif t.low in ('div', 'mod', 'and', 'or', 'xor', 'shl', 'shr', 'not', 'ord', 'pred', 'succ',
                               'chr', 'longint', 'longword', 'integer', 'cardinal', 'byte', 'word', 'qword',
                               'int64', 'sizeint', 'sizeuint', 'ptrint', 'ptruint', 'dword', 'smallint',
                               'shortint', 'nativeint', 'nativeuint', 'uint32', 'uint64', 'int32'):
                    pass
                elif t.low in self.constants and scope.lookup(t.low) is None:
                    pass
                else:
                    variable = True
            k += 1
        if dynamic_high:
            return 'is High() of an array that can be empty and'
        if not variable:
            return None
        if has_minus:
            return 'subtracts from a variable and'
        if has_pred:
            return 'is Pred() of a variable and'
        return None

    @staticmethod
    def skip_parens(expr, k):
        depth = 0
        while k < len(expr):
            if expr[k].text == '(':
                depth += 1
            elif expr[k].text == ')':
                depth -= 1
                if depth == 0:
                    return k + 1
            k += 1
        return k


def list_files(paths):
    files = []
    trees = []
    for path in paths or DEFAULT_TREES:
        full = os.path.abspath(path if paths else os.path.join(ROOT, path))
        if os.path.isfile(full):
            relative = os.path.relpath(full, ROOT)
            files.append(full if relative.startswith('..') else relative)
        else:
            trees.append(os.path.relpath(full, ROOT))
    if trees:
        out = subprocess.run(['git', '-C', ROOT, 'ls-files', '--'] + trees,
                             capture_output=True, text=True, check=True).stdout.split('\n')
        files.extend(f for f in out if f.endswith(SOURCE_SUFFIXES))
    return files


def main(argv):
    show_exempted = '--exempted' in argv
    paths = [a for a in argv if not a.startswith('--')]
    files = list_files(paths)
    all_files = list_files([]) if paths else files
    checker = Checker(sorted(set(all_files) | set(files)))
    for path in sorted(set(all_files) | set(files)):
        try:
            with open(os.path.join(ROOT, path), encoding='utf-8', errors='replace') as f:
                checker.collect(tokenize(f.read(), path, {}))
        except OSError:
            pass
    # Units first so their includes are checked in context; an include file
    # nobody includes is checked on its own.
    units = [f for f in files if not f.endswith('.inc')]
    for path in units:
        checker.check_file(path)
    for path in files:
        if path.endswith('.inc') and path not in checker.included:
            checker.check_file(path)
    seen = set()
    flagged = 0
    exempted = 0
    for path, line, message, exemption in sorted(checker.findings):
        if (path, line, message) in seen:
            continue
        seen.add((path, line, message))
        if exemption:
            exempted += 1
            if show_exempted:
                print(f'{path}:{line}: exempted ({exemption}): {message}')
            continue
        flagged += 1
        print(f'{path}:{line}: {message}')
    sys.stdout.flush()
    print(f'check-unsigned-loops: {checker.loops} for-loops, {flagged} flagged, '
          f'{exempted} exempted', file=sys.stderr)
    if flagged:
        print('An unsigned for-loop counter wraps when the bound goes below zero '
              '(Count - 1 with Count = 0). Make the counter signed, guard the loop, '
              'or add "{ unsigned-loop: <why it cannot wrap> }" on the loop line '
              '(docs/architecture/toolchain.md, "Unsigned loop counters").', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
