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

"""Writes libweb's compact copy of the Encoding Standard's multi-byte
indexes (userland/lib/web/data/multi-byte-indexes.txt).

The WHATWG publishes the indexes as https://encoding.spec.whatwg.org/indexes.json
(BSD-3-Clause where incorporated into source code). The file is downloaded
into DIRECTORY (default ~/Downloads/sources/encoding-indexes) with the
licence when it is not there yet, and the data file is written from it:

    encoding-indexes.py [DIRECTORY]

Run it again only to pick up a revision of the standard's indexes;
make-tables.py turns the data file into Pascal tables at build time.
"""

import json
import os
import sys
import urllib.request

INDEXES_URL = 'https://encoding.spec.whatwg.org/indexes.json'
LICENSE_URL = 'https://raw.githubusercontent.com/whatwg/encoding/main/LICENSE'
USER_AGENT = 'FreePascalOS-build/1.0 (encoding indexes)'
DATA_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'userland', 'lib', 'web', 'data',
                         'multi-byte-indexes.txt')
INDEXES = ['jis0208', 'jis0212', 'euc-kr', 'gb18030', 'big5', 'iso-2022-jp-katakana']
TOKENS_PER_LINE = 14


def download(url, path):
    request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read(16 * 1024 * 1024)
    with open(path, 'wb') as output:
        output.write(data)


def index_lines(values):
    """Lines of "pointer: code point ..." for the runs of defined pointers;
    "X+n" stands for X and the n code points after it (at the following
    pointers)."""
    lines = []
    pointer = 0
    while pointer < len(values):
        if values[pointer] is None:
            pointer += 1
            continue
        tokens = []
        start = pointer
        while pointer < len(values) and values[pointer] is not None and len(tokens) < TOKENS_PER_LINE:
            run_end = pointer
            while run_end + 1 < len(values) and values[run_end + 1] is not None and \
                    values[run_end + 1] == values[run_end] + 1:
                run_end += 1
            tokens.append('%X' % values[pointer] + ('+%d' % (run_end - pointer) if run_end > pointer else ''))
            pointer = run_end + 1
        lines.append('%d: %s' % (start, ' '.join(tokens)))
    return lines


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser('~/Downloads/sources/encoding-indexes')
    os.makedirs(directory, exist_ok=True)
    indexes_path = os.path.join(directory, 'indexes.json')
    if not os.path.exists(indexes_path):
        download(INDEXES_URL, indexes_path)
        download(LICENSE_URL, os.path.join(directory, 'LICENSE'))
    with open(indexes_path, encoding='utf-8') as source:
        indexes = json.load(source)
    with open(DATA_FILE, 'w', encoding='utf-8') as out:
        out.write('# The WHATWG Encoding Standard\'s multi-byte indexes, written by\n'
                  '# scripts/encoding-indexes.py from https://encoding.spec.whatwg.org/indexes.json\n'
                  '# (Copyright WHATWG (Apple, Google, Mozilla, Microsoft); BSD-3-Clause as\n'
                  '# incorporated into source code).\n'
                  '#\n'
                  '# "index NAME LENGTH" starts an index; each line after it is\n'
                  '# "POINTER: CODE POINT ...", the code points (hexadecimal) of POINTER and\n'
                  '# the pointers after it, where "X+N" is X and the N code points after it.\n'
                  '# Pointers not listed have no code point. "ranges gb18030 COUNT" lists\n'
                  '# the index gb18030 ranges as "POINTER CODE POINT" pairs.\n')
        for name in INDEXES:
            values = indexes[name]
            out.write('\nindex %s %d\n' % (name, len(values)))
            out.write('\n'.join(index_lines(values)))
            out.write('\n')
        ranges = indexes['gb18030-ranges']
        out.write('\nranges gb18030 %d\n' % len(ranges))
        for pointer, code_point in ranges:
            out.write('%d %X\n' % (pointer, code_point))


if __name__ == '__main__':
    main()
