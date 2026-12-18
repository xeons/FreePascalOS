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

"""Writes C headers from FreePascalOS's Pascal declarations, so that C code
(mlibc's sysdeps, ports, C programs) uses the interfaces the Pascal side
defines instead of copies of them (docs/Architecture.md, "C headers from
Pascal declarations"). The headers there are, and the C names that differ
from the naming rule, are in scripts/c_headers/interfaces.py.

    make-c-headers.py header INTERFACE INCLUDE-DIRECTORY
        writes INTERFACE's header under INCLUDE-DIRECTORY (system-calls:
        INCLUDE-DIRECTORY/freepascalos/abi.h)
    make-c-headers.py layout-test INTERFACE C-PROGRAM PASCAL-PROGRAM
        writes a C and a Pascal program that print the size and the field
        offsets of every record and the value of every constant, the same
        lines when the header agrees with the Pascal declarations
    make-c-headers.py check-names INTERFACE HEADER... -- SOURCE...
        checks that every FPOS_/fpos_ name the C or C++ SOURCEs use is
        declared by the generated header or one of the HEADERs
    make-c-headers.py check-windowing HEADER PROTOCOL-UNIT
        checks that the constants of <freepascalos/windowing.h> have the
        values of Windowing.Protocol's
    make-c-headers.py dependencies INTERFACE
        prints the Pascal files INTERFACE's header is made from
    make-c-headers.py list
        prints the interfaces

A declaration the generator cannot translate is an error (with its file and
line) until interfaces.py skips it.
"""

import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from c_headers import TranslationError  # noqa: E402
from c_headers.interfaces import INTERFACES  # noqa: E402
from c_headers.translation import Translation  # noqa: E402
from c_headers.header_writer import write_header  # noqa: E402
from c_headers.layout_test import write_layout_test  # noqa: E402
from c_headers.name_check import check_names  # noqa: E402
from c_headers import windowing_check  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def usage():
    sys.stderr.write(__doc__)
    return 2


def translation_of(name):
    if name not in INTERFACES:
        raise SystemExit('make-c-headers: unknown interface %r (make-c-headers.py list)' % name)
    return Translation(INTERFACES[name], ROOT)


def main(arguments):
    if not arguments:
        return usage()
    command = arguments[0]
    try:
        if command == 'list':
            for name, interface in sorted(INTERFACES.items()):
                print('%-16s %s -> %s' % (name, interface.source, interface.header))
        elif command == 'header' and len(arguments) == 3:
            translation = translation_of(arguments[1])
            write_header(translation, os.path.join(arguments[2], translation.interface.header))
        elif command == 'layout-test' and len(arguments) == 4:
            write_layout_test(translation_of(arguments[1]), arguments[2], arguments[3])
        elif command == 'check-names' and '--' in arguments:
            separator = arguments.index('--')
            translation = translation_of(arguments[1])
            problems = check_names(translation, arguments[2:separator], arguments[separator + 1:])
            for problem in problems:
                sys.stderr.write('make-c-headers: %s\n' % problem)
            return 1 if problems else 0
        elif command == 'check-windowing' and len(arguments) == 3:
            return windowing_check.main(arguments[1], arguments[2])
        elif command == 'dependencies' and len(arguments) == 2:
            translation = translation_of(arguments[1])
            print(' '.join(os.path.relpath(path, ROOT) for path in translation.included_files))
        else:
            return usage()
    except TranslationError as error:
        sys.stderr.write('make-c-headers: %s\n' % error)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
