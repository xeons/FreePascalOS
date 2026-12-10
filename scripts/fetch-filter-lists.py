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

"""Downloads the content blocker's bundled default filter lists.

The lists userland/data/contentblocking/filter-lists.list marks default
and bundled (their licences allow redistribution) are downloaded from
their official addresses into DIRECTORY (default
~/Downloads/sources/filter-lists), with the "!#include" files uBO's
lists pull in written into them (as uBO does when it fetches a list),
and the Public Suffix List beside them. MANIFEST says what was fetched
from where, and when.

    fetch-filter-lists.py [DIRECTORY]

The lists are never put in this repository: the userland build compiles
them into the system disk's filter image when they are there.
"""

import datetime
import os
import sys
import urllib.parse
import urllib.request

CATALOGUE = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'userland', 'data',
                         'contentblocking', 'filter-lists.list')
PUBLIC_SUFFIX_URL = 'https://publicsuffix.org/list/public_suffix_list.dat'
USER_AGENT = 'FreePascalOS-build/1.0 (filter list snapshot)'
LARGEST_LIST = 64 * 1024 * 1024


def read_catalogue(path):
    entries = []
    with open(path, encoding='utf-8') as source:
        for line in source:
            line = line.strip()
            if not line or line.startswith('#'):
                continue
            fields = [field.strip() for field in line.split(' | ')]
            if len(fields) != 8:
                raise SystemExit(f'{path}: bad line: {line}')
            entries.append(dict(id=fields[0], group=fields[1], default=fields[2] == 'yes',
                                bundled=fields[3] == 'yes', licence=fields[4], title=fields[5],
                                url=fields[6], update_days=fields[7]))
    return entries


def download(url):
    request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    with urllib.request.urlopen(request, timeout=60) as response:
        data = response.read(LARGEST_LIST + 1)
    if len(data) > LARGEST_LIST:
        raise ValueError(f'{url}: larger than {LARGEST_LIST} bytes')
    return data.decode('utf-8', errors='replace')


def with_includes(url, text, depth=0):
    """Writes the files "!#include NAME" names (beside the list, as uBO
    allows only) in place of the directive."""
    if depth > 3:
        return text
    lines = []
    for line in text.splitlines():
        if line.startswith('!#include '):
            name = line[len('!#include '):].strip()
            included_url = urllib.parse.urljoin(url, name)
            if urllib.parse.urlsplit(included_url).netloc != urllib.parse.urlsplit(url).netloc:
                continue
            lines.append(f'! >>>>>>>> {name}')
            lines.append(with_includes(included_url, download(included_url), depth + 1))
            lines.append(f'! <<<<<<<< {name}')
        else:
            lines.append(line)
    return '\n'.join(lines) + '\n'


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser('~/Downloads/sources/filter-lists')
    os.makedirs(directory, exist_ok=True)
    manifest = []
    now = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    for entry in read_catalogue(CATALOGUE):
        if not (entry['default'] and entry['bundled']):
            continue
        print(f'fetching {entry["id"]}: {entry["url"]}')
        text = with_includes(entry['url'], download(entry['url']))
        with open(os.path.join(directory, entry['id'] + '.txt'), 'w', encoding='utf-8') as output:
            output.write(text)
        manifest.append(f'{entry["id"]} | {entry["licence"]} | {entry["url"]} | {now}')
    print(f'fetching the Public Suffix List: {PUBLIC_SUFFIX_URL}')
    with open(os.path.join(directory, 'public_suffix_list.dat'), 'w', encoding='utf-8') as output:
        output.write(download(PUBLIC_SUFFIX_URL))
    manifest.append(f'public_suffix_list | MPL-2.0 | {PUBLIC_SUFFIX_URL} | {now}')
    with open(os.path.join(directory, 'MANIFEST'), 'w', encoding='utf-8') as output:
        output.write('\n'.join(manifest) + '\n')
    print(f'{len(manifest)} files in {directory}')


if __name__ == '__main__':
    main()
