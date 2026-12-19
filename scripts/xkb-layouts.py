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

"""Translates keyboard layouts of xkeyboard-config (MIT-style licence)
into the system's layout files (userland/data/keyboard/layouts/NAME.layout,
docs/architecture/keyboard-layouts.md):

    xkb-layouts.py [--xkb DIRECTORY] [--keysyms keysymdef.h] [OUTPUT-DIRECTORY]

DIRECTORY is xkeyboard-config's (/usr/share/X11/xkb, its symbols/ are
read); keysymdef.h (X11's protocol headers, /usr/include/X11) names the
keysyms. LAYOUTS below says which layouts are made and from what. Only
what the system's layouts hold is taken: the first group's first four
levels of the main block's keys (TLDE, AE01-AE13, AD01-AD12, AC01-AC12,
BKSL, AB01-AB11, LSGT, SPCE, KPPT); includes of files that switch levels
or groups (level3, level5, group, ...) are skipped; dead keys the system
has no accent table for are left out (and counted). The files written
carry xkeyboard-config's notice; its COPYING goes beside them as
LICENSE.xkeyboard-config.
"""

import argparse
import os
import re
import sys

# name: (xkb file, variant, description, extra lines)
LAYOUTS = {
    'us': ('us', 'basic', 'English (US)', []),
    'us-intl': ('us', 'intl', 'English (US, international with dead keys)',
                ['compose dead-acute c ç', 'compose dead-acute C Ç']),
    'dvorak': ('us', 'dvorak', 'English (Dvorak)', []),
    'colemak': ('us', 'colemak', 'English (Colemak)', []),
    'uk': ('gb', 'basic', 'English (UK)', []),
    'de': ('de', 'basic', 'German', []),
    'de-ch': ('ch', 'basic', 'German (Switzerland)', []),
    'fr-ch': ('ch', 'fr', 'French (Switzerland)', []),
    'fr': ('fr', 'basic', 'French', []),
    'be': ('be', 'basic', 'Belgian', []),
    'fr-ca': ('ca', 'fr', 'French (Canada)', []),
    'es': ('es', 'basic', 'Spanish', []),
    'latam': ('latam', 'basic', 'Spanish (Latin American)', []),
    'it': ('it', 'basic', 'Italian', []),
    'pt': ('pt', 'basic', 'Portuguese', []),
    'br': ('br', 'abnt2', 'Portuguese (Brazil)', []),
    'nl': ('nl', 'basic', 'Dutch', []),
    'se': ('se', 'basic', 'Swedish', []),
    'no': ('no', 'basic', 'Norwegian', []),
    'dk': ('dk', 'basic', 'Danish', []),
    'fi': ('fi', 'classic', 'Finnish', []),
    'is': ('is', 'basic', 'Icelandic', []),
    'pl': ('pl', 'basic', 'Polish', []),
    'cz': ('cz', 'basic', 'Czech', []),
    'sk': ('sk', 'basic', 'Slovak', []),
    'hu': ('hu', 'basic', 'Hungarian', []),
    'si': ('si', 'basic', 'Slovenian', []),
    'hr': ('hr', 'basic', 'Croatian', []),
    'tr': ('tr', 'basic', 'Turkish', []),
    'ee': ('ee', 'basic', 'Estonian', []),
    'lv': ('lv', 'basic', 'Latvian', []),
    'lt': ('lt', 'basic', 'Lithuanian', []),
    'ru': ('ru', 'basic', 'Russian', []),
    'ua': ('ua', 'basic', 'Ukrainian', []),
    'gr': ('gr', 'basic', 'Greek', []),
    'jp': ('jp', '106', 'Japanese (106 keys, Latin)', []),
}

KEY_NAMES = (['TLDE'] + [f'AE{n:02d}' for n in range(1, 14)] + [f'AD{n:02d}' for n in range(1, 13)] +
             [f'AC{n:02d}' for n in range(1, 13)] + ['BKSL'] + [f'AB{n:02d}' for n in range(1, 12)] +
             ['LSGT', 'SPCE', 'KPPT'])
# AC12 is BKSL's other name (the system's format takes both; one is written).
KEY_ALIASES = {'AC12': 'BKSL'}

# Files whose includes only switch levels, groups or modifiers.
SKIPPED_INCLUDES = {'level3', 'level5', 'group', 'nbsp', 'kpdl', 'keypad', 'compose', 'eurosign',
                    'capslock', 'ctrl', 'altwin', 'shift', 'lv3', 'lv5', 'rupeesign', 'pc', 'inet',
                    'terminate', 'srvr_ctrl', 'japan', 'kpdl'}

DEAD_KEYS = {'grave': 'grave', 'acute': 'acute', 'circumflex': 'circumflex', 'tilde': 'tilde',
             'perispomeni': 'tilde', 'macron': 'macron', 'breve': 'breve', 'abovedot': 'abovedot',
             'diaeresis': 'diaeresis', 'abovering': 'abovering', 'doubleacute': 'doubleacute',
             'caron': 'caron', 'cedilla': 'cedilla', 'ogonek': 'ogonek'}

NOTICE = """# The {name} keyboard layout: {description}.
#
# Translated by scripts/xkb-layouts.py from xkeyboard-config's
# symbols/{file}({variant}) (xkeyboard-config {version}). xkeyboard-config is
# distributed under the MIT-style permission notices in
# LICENSE.xkeyboard-config beside this file, which apply to this file too.
#
# Format: docs/architecture/keyboard-layouts.md. A key line is the key's
# name and its levels: plain, Shift, AltGr, AltGr with Shift.
"""


def read_keysyms(path):
    names = {}
    pattern = re.compile(r'#define XK_(\w+)\s+0x([0-9a-fA-F]+)\s*(?:/\*\s*(?:\(?U\+([0-9A-Fa-f]+)))?')
    with open(path, encoding='latin-1') as stream:
        for line in stream:
            match = pattern.match(line)
            if not match:
                continue
            name, value, unicode_value = match.group(1), int(match.group(2), 16), match.group(3)
            if unicode_value:
                names[name] = int(unicode_value, 16)
            elif 0x20 <= value <= 0xFF:
                names[name] = value
            elif value >= 0x01000000:
                names[name] = value - 0x01000000
    return names


class Stats:
    left_out_dead = 0


def strip_comments(text):
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)


def sections_of(path):
    """The symbols sections of a file: {variant: body}, and the default's name."""
    with open(path, encoding='utf-8') as stream:
        text = strip_comments(stream.read())
    sections = {}
    default = None
    for match in re.finditer(r'((?:\w+\s+)*)xkb_symbols\s+"([^"]+)"\s*\{', text):
        flags, variant = match.group(1), match.group(2)
        depth = 1
        position = match.end()
        while depth and position < len(text):
            if text[position] == '{':
                depth += 1
            elif text[position] == '}':
                depth -= 1
            position += 1
        sections[variant] = text[match.end():position - 1]
        if 'default' in flags.split() and default is None:
            default = variant
    return sections, default or (next(iter(sections)) if sections else None)


def symbol_value(symbol, keysyms):
    symbol = symbol.strip()
    if symbol in ('', 'NoSymbol', 'any'):
        return None
    if symbol == 'VoidSymbol':
        return '-'
    if symbol.startswith('dead_'):
        name = DEAD_KEYS.get(symbol[5:])
        if name is None:
            Stats.left_out_dead += 1
            return '-'
        return 'dead-' + name
    if re.fullmatch(r'U[0-9A-Fa-f]{4,6}', symbol):
        code = int(symbol[1:], 16)
    elif re.fullmatch(r'0x[0-9A-Fa-f]+', symbol):
        code = int(symbol, 16)
        if code >= 0x01000000:
            code -= 0x01000000
    elif symbol in keysyms:
        code = keysyms[symbol]
    elif len(symbol) == 1:
        code = ord(symbol)
    else:
        return '-'
    if code < 0x20 or 0x7F <= code < 0xA0 or code > 0x10FFFF:
        return '-'
    return code


def level_text(value):
    if value is None or value == '-':
        return '-'
    if isinstance(value, str):
        return value
    if value == 0x20:
        return 'space'
    # A bare '-' is a level with nothing on it: the hyphen-minus itself is
    # written by its code point.
    if value == 0x2D or value == 0xA0 or value == 0xAD or 0x300 <= value < 0x370 or 0x2000 <= value <= 0x200F or value == 0x202F:
        return f'U+{value:04X}'
    return chr(value)


def first_group_symbols(body):
    """The first group's symbols in a key's braces."""
    body = re.sub(r'\btype(\[\s*\w+\s*\])?\s*=\s*"[^"]*"\s*,?', '', body)
    body = re.sub(r'\b(virtualMods|repeat|locks)\s*=\s*[^,}]*,?', '', body)
    body = re.sub(r'\bactions\s*(\[\s*\w+\s*\])?\s*=\s*\[[^\]]*\]\s*,?', '', body)
    match = re.search(r'symbols\s*\[\s*[Gg]roup1\s*\]\s*=\s*\[([^\]]*)\]', body)
    if not match:
        match = re.search(r'\[([^\]]*)\]', body)
    if not match:
        return []
    return [part.strip() for part in match.group(1).split(',')]


def apply_section(directory, file, variant, keys, state, keysyms, depth=0):
    if depth > 12:
        raise RuntimeError(f'{file}({variant}): includes too deep')
    sections, default = sections_of(os.path.join(directory, 'symbols', file))
    body = sections.get(variant or default)
    if body is None and variant == 'basic':
        body = sections.get(default)
    if body is None:
        raise RuntimeError(f'symbols/{file} has no variant {variant}')
    for statement in re.finditer(r'(include\s+"([^"]+)")|(name\s*\[\s*[Gg]roup1\s*\]\s*=\s*"([^"]*)")|'
                                 r'((?:replace\s+|override\s+|augment\s+)?key\s*<(\w+)>\s*\{(.*?)\}\s*;)',
                                 body, flags=re.S):
        if statement.group(1):
            for part in re.split(r'[+|]', statement.group(2)):
                match = re.fullmatch(r'\s*(\w[\w-]*)(?:\(([^)]*)\))?(?::\d+)?\s*', part)
                if not match or match.group(1) in SKIPPED_INCLUDES:
                    continue
                apply_section(directory, match.group(1), match.group(2), keys, state, keysyms, depth + 1)
        elif statement.group(3):
            state.setdefault('name', statement.group(4))
            if depth == 0:
                state['name'] = statement.group(4)
        else:
            name = KEY_ALIASES.get(statement.group(6), statement.group(6))
            if name not in KEY_NAMES:
                continue
            symbols = first_group_symbols(statement.group(7))
            levels = keys.setdefault(name, [None, None, None, None])
            for index, symbol in enumerate(symbols[:4]):
                value = symbol_value(symbol, keysyms)
                if value is not None:
                    levels[index] = value


def xkb_version(directory):
    for candidate in ('/usr/share/pkgconfig/xkeyboard-config.pc',):
        try:
            with open(candidate, encoding='utf-8') as stream:
                for line in stream:
                    if line.startswith('Version:'):
                        return line.split(':', 1)[1].strip()
        except OSError:
            pass
    return 'unknown version'


def write_layout(output, name, entry, keys, version):
    file, variant, description, extra = entry
    lines = [NOTICE.format(name=name, description=description, file=file, variant=variant,
                           version=version).rstrip('\n'), '',
             f'layout {name}', f'description {description}', '']
    for key in KEY_NAMES:
        levels = keys.get(key)
        if not levels or all(level in (None, '-') for level in levels):
            continue
        texts = [level_text(level) for level in levels]
        while len(texts) > 1 and texts[-1] == '-':
            texts.pop()
        lines.append(f'key {key}  ' + '  '.join(texts))
    if extra:
        lines.append('')
        lines.extend(extra)
    with open(os.path.join(output, name + '.layout'), 'w', encoding='utf-8') as stream:
        stream.write('\n'.join(lines) + '\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--xkb', default='/usr/share/X11/xkb')
    parser.add_argument('--keysyms', default='/usr/include/X11/keysymdef.h')
    parser.add_argument('output', nargs='?', default=os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', 'userland', 'data', 'keyboard', 'layouts'))
    arguments = parser.parse_args()
    keysyms = read_keysyms(arguments.keysyms)
    os.makedirs(arguments.output, exist_ok=True)
    version = xkb_version(arguments.xkb)
    for name, entry in LAYOUTS.items():
        keys = {}
        state = {}
        apply_section(arguments.xkb, entry[0], entry[1], keys, state, keysyms)
        # The space bar is xkeyboard-config's pc file's, which is not read.
        space = keys.setdefault('SPCE', [None, None, None, None])
        space[0] = space[0] or 0x20
        space[1] = space[1] or 0x20
        write_layout(arguments.output, name, entry, keys, version)
    licence = None
    for candidate in ('/usr/share/licenses/xkeyboard-config/COPYING',
                      '/usr/share/doc/xkeyboard-config/COPYING',
                      os.path.join(arguments.xkb, 'COPYING')):
        if os.path.isfile(candidate):
            licence = candidate
            break
    if licence is None:
        print('xkb-layouts: xkeyboard-config\'s COPYING not found: the layouts need it beside them',
              file=sys.stderr)
        return 1
    with open(licence, encoding='utf-8') as source, \
            open(os.path.join(arguments.output, 'LICENSE.xkeyboard-config'), 'w', encoding='utf-8') as target:
        target.write(source.read())
    print(f'{len(LAYOUTS)} layouts written to {arguments.output}'
          f' ({Stats.left_out_dead} dead keys without an accent table left out)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
