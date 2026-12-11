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

"""Downloads Adobe's predefined CMaps (cmap-resources) for libpdf.

The archive of https://github.com/adobe-type-tools/cmap-resources
(BSD-3-Clause) is downloaded and unpacked into DIRECTORY (default
~/Downloads/sources/cmap-resources): one folder for each character
collection (Adobe-Japan1-7/CMap/... and its cid2code.txt, the table
the CID to Unicode maps are made from), the licence (LICENSE.md) and a
MANIFEST saying what was fetched from where, and when.

    fetch-cmaps.py [DIRECTORY]

The CMaps are never put in this repository: the userland build compiles
them (tools/CMapCompile) into the system disk's /lib/pdf/cmaps when they
are there.
"""

import datetime
import io
import os
import shutil
import sys
import tarfile
import urllib.request

ARCHIVE_URL = 'https://github.com/adobe-type-tools/cmap-resources/archive/refs/heads/master.tar.gz'
USER_AGENT = 'FreePascalOS-build/1.0 (CMap snapshot)'
LARGEST_ARCHIVE = 256 * 1024 * 1024


def download(url):
    request = urllib.request.Request(url, headers={'User-Agent': USER_AGENT})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read(LARGEST_ARCHIVE + 1)
    if len(data) > LARGEST_ARCHIVE:
        raise ValueError(f'{url}: larger than {LARGEST_ARCHIVE} bytes')
    return data


def wanted(name):
    """The licence, the README, and each collection's CMap files and
    cid2code.txt (the archive's first folder is cut off)."""
    parts = name.split('/')[1:]
    if len(parts) == 1:
        return parts[0] in ('LICENSE.md', 'README.md', 'VERSIONS.txt')
    if not parts[0].startswith('Adobe-'):
        return False
    if len(parts) == 2:
        return parts[1] == 'cid2code.txt'
    return len(parts) == 3 and parts[1] == 'CMap'


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser('~/Downloads/sources/cmap-resources')
    print(f'fetching {ARCHIVE_URL}')
    data = download(ARCHIVE_URL)
    staging = directory + '.partial'
    if os.path.isdir(staging):
        shutil.rmtree(staging)
    os.makedirs(staging)
    count = 0
    with tarfile.open(fileobj=io.BytesIO(data), mode='r:gz') as archive:
        for member in archive.getmembers():
            if not member.isfile() or not wanted(member.name):
                continue
            relative = '/'.join(member.name.split('/')[1:])
            if '..' in relative.split('/'):
                continue
            target = os.path.join(staging, relative)
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with archive.extractfile(member) as source, open(target, 'wb') as output:
                shutil.copyfileobj(source, output)
            count += 1
    now = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    with open(os.path.join(staging, 'MANIFEST'), 'w', encoding='utf-8') as output:
        output.write(f'cmap-resources | BSD-3-Clause | {ARCHIVE_URL} | {now}\n')
    if os.path.isdir(directory):
        shutil.rmtree(directory)
    os.rename(staging, directory)
    print(f'{count} files in {directory}')


if __name__ == '__main__':
    main()
