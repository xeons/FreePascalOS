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

"""Pascal names to C names: CallGetTime becomes FPOS_CALL_GET_TIME,
TAbiFileInformation struct fpos_file_information and its field SizeInBytes
size_in_bytes. A header's renaming table (interfaces.py) overrides the
rule where a C name was chosen differently."""

import re

# The words of a name: a capital with the small letters and digits after
# it (Ipv6, Float32), a run of capitals not followed by a small letter
# (an acronym written in capitals), or small letters and digits.
WORD_PATTERN = re.compile(r'[A-Z][a-z0-9]+|[A-Z]+[0-9]*(?![a-z])|[a-z][a-z0-9]*|[0-9]+')

# Names C and C++ reserve, which a translated field or parameter may not
# take (mlibc is C++).
RESERVED_WORDS = frozenset('''
    alignas alignof and asm auto bool break case catch char class const constexpr continue
    default delete do double else enum explicit export extern false float for friend goto if
    inline int long mutable namespace new noexcept not nullptr operator or private protected
    public register restrict return short signed sizeof static struct switch template this
    throw true try typedef typeid typename union unsigned using virtual void volatile while
    xor
'''.split())


def words_of(name):
    words = WORD_PATTERN.findall(name)
    if ''.join(words) != name:
        raise ValueError('cannot split %r into words' % name)
    return words


def strip_name_prefix(name, prefixes):
    """name without the first of prefixes it starts with, when a capital
    follows (AbiTextCapacity, not Abilities)."""
    for prefix in prefixes:
        if name.startswith(prefix) and len(name) > len(prefix) and name[len(prefix)].isupper():
            return name[len(prefix):]
    return name


def constant_name(pascal_name, prefix, stripped_prefixes):
    words = words_of(strip_name_prefix(pascal_name, stripped_prefixes))
    return prefix + '_'.join(word.upper() for word in words)


def type_name(pascal_name, prefix, stripped_prefixes):
    """The C name of a type: its T dropped (TAbiPollEvent: fpos_poll_event)."""
    if pascal_name.startswith('T') and len(pascal_name) > 1 and pascal_name[1].isupper():
        pascal_name = pascal_name[1:]
    words = words_of(strip_name_prefix(pascal_name, stripped_prefixes))
    return prefix + '_'.join(word.lower() for word in words)


def member_name(pascal_name):
    """A field's or a parameter's C name (SizeInBytes: size_in_bytes)."""
    return '_'.join(word.lower() for word in words_of(pascal_name))


def routine_name(pascal_name, prefix, stripped_prefixes):
    words = words_of(strip_name_prefix(pascal_name, stripped_prefixes))
    return prefix + '_'.join(word.lower() for word in words)
