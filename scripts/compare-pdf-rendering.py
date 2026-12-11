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
"""Scores libpdf's rendering against pdftoppm (poppler).

    compare-pdf-rendering.py [--dpi N] [--pages N] [--keep FOLDER] PDF...

Each page is drawn by build/tools/PdfTest (make pdf-test builds it) and
by pdftoppm at the same resolution. The score of a page is the mean
absolute difference of its channels (0 is identical, 255 the opposite)
and the share of pixels whose largest channel difference passes 64 (a
visible difference rather than anti-aliasing). The worst pages come
last. With --keep, both renderings and a difference picture are written
into FOLDER as PPM files.

Only standard library Python; pdftoppm must be installed. Files are read
as untrusted data: nothing in them is executed.
"""

import argparse
import os
import subprocess
import sys
import tempfile


def read_ppm(path):
    with open(path, 'rb') as handle:
        data = handle.read()
    fields = []
    position = 0
    while len(fields) < 4:
        while data[position:position + 1].isspace():
            position += 1
        if data[position:position + 1] == b'#':
            while data[position:position + 1] not in (b'\n', b''):
                position += 1
            continue
        start = position
        while not data[position:position + 1].isspace():
            position += 1
        fields.append(data[start:position])
    position += 1
    if fields[0] != b'P6':
        raise ValueError('not a P6 file: ' + path)
    width, height = int(fields[1]), int(fields[2])
    return width, height, data[position:position + width * height * 3]


def page_count(path):
    try:
        output = subprocess.run(['pdfinfo', path], capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.TimeoutExpired):
        return 1
    for line in output.splitlines():
        if line.startswith('Pages:'):
            return int(line.split()[1])
    return 1


def score(ours, theirs):
    width = min(ours[0], theirs[0])
    height = min(ours[1], theirs[1])
    total = 0
    visible = 0
    difference = bytearray(width * height * 3)
    for y in range(height):
        row_a = ours[2][y * ours[0] * 3:(y * ours[0] + width) * 3]
        row_b = theirs[2][y * theirs[0] * 3:(y * theirs[0] + width) * 3]
        for x in range(width):
            channel_differences = [abs(row_a[x * 3 + c] - row_b[x * 3 + c]) for c in range(3)]
            total += sum(channel_differences)
            largest = max(channel_differences)
            if largest > 64:
                visible += 1
            offset = (y * width + x) * 3
            difference[offset:offset + 3] = bytes([255 - largest] * 3)
    pixels = max(1, width * height)
    return total / (pixels * 3), 100.0 * visible / pixels, (width, height, bytes(difference))


def write_ppm(path, picture):
    width, height, data = picture
    with open(path, 'wb') as handle:
        handle.write(b'P6\n%d %d\n255\n' % (width, height))
        handle.write(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--dpi', type=int, default=72)
    parser.add_argument('--pages', type=int, default=3, help='pages per file at most')
    parser.add_argument('--keep', help='folder for the renderings')
    parser.add_argument('--renderer', default='build/tools/PdfTest')
    parser.add_argument('--fonts', default='userland/data/fonts')
    parser.add_argument('files', nargs='+')
    arguments = parser.parse_args()
    results = []
    with tempfile.TemporaryDirectory() as scratch:
        for path in arguments.files:
            name = os.path.basename(path)
            for page in range(1, min(page_count(path), arguments.pages) + 1):
                ours_path = os.path.join(scratch, 'ours.ppm')
                theirs_prefix = os.path.join(scratch, 'theirs')
                try:
                    ours_run = subprocess.run(['prlimit', '--as=4000000000', '--', arguments.renderer, 'render', path,
                                               str(page), str(arguments.dpi), ours_path, arguments.fonts],
                                              capture_output=True, text=True, timeout=300)
                    subprocess.run(['pdftoppm', '-cropbox', '-r', str(arguments.dpi), '-f', str(page), '-l', str(page),
                                    '-singlefile', path, theirs_prefix], capture_output=True, timeout=300)
                except subprocess.TimeoutExpired:
                    results.append((name, page, None, None, 'timeout'))
                    continue
                if ours_run.returncode != 0 or not os.path.exists(ours_path):
                    results.append((name, page, None, None, 'libpdf failed: ' + ours_run.stdout.strip()[-80:]))
                    continue
                if not os.path.exists(theirs_prefix + '.ppm'):
                    results.append((name, page, None, None, 'pdftoppm failed'))
                    continue
                ours = read_ppm(ours_path)
                theirs = read_ppm(theirs_prefix + '.ppm')
                mean, visible, difference = score(ours, theirs)
                note = ours_run.stdout.strip().split('\n')[-1]
                if (ours[0], ours[1]) != (theirs[0], theirs[1]):
                    note += ' (sizes %dx%d and %dx%d)' % (ours[0], ours[1], theirs[0], theirs[1])
                results.append((name, page, mean, visible, note))
                if arguments.keep:
                    os.makedirs(arguments.keep, exist_ok=True)
                    stem = os.path.join(arguments.keep, '%s-%d' % (os.path.splitext(name)[0], page))
                    os.replace(ours_path, stem + '-libpdf.ppm')
                    os.replace(theirs_prefix + '.ppm', stem + '-pdftoppm.ppm')
                    write_ppm(stem + '-difference.ppm', difference)
                else:
                    os.remove(ours_path)
                    os.remove(theirs_prefix + '.ppm')
    results.sort(key=lambda item: -1 if item[2] is None else item[2])
    results.reverse()
    results.sort(key=lambda item: (item[2] is None, item[2] or 0))
    scored = [item for item in results if item[2] is not None]
    for name, page, mean, visible, note in results:
        if mean is None:
            print('%-40s %3d  %s' % (name[:40], page, note))
        else:
            print('%-40s %3d  mean %6.2f  visible %6.2f%%  %s' % (name[:40], page, mean, visible, note))
    if scored:
        print('pages %d, average mean difference %.2f, average visible %.2f%%' % (
            len(scored), sum(item[2] for item in scored) / len(scored), sum(item[3] for item in scored) / len(scored)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
