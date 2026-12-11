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

"""Makes the JBIG2 test streams of tools/PdfTest/jbig2.

A small JBIG2 encoder (ITU-T T.88): the MQ arithmetic encoder, the integer
and symbol ID encoders of Annex A, generic regions (templates 0-3, AT
pixels, TPGDON), MMR (T.6, with the code tables read from
userland/lib/image/Image.Tiff.CcittCodes.pas), refinement regions
(templates 0-1, TPGRON), symbol dictionaries and text regions (arithmetic
and Huffman, with standard and custom tables), pattern dictionaries and
halftone regions, striped pages of unknown height and every combination
operator.

Each stream is written as PDF embeds it (segments without a file header),
perhaps with a globals stream, and decoded with jbig2dec, which must give
the page the encoder meant; expected.txt then lists each stream with its
size and an FNV-1a hash of the page's packed rows (1 = black), which is
what the Pascal test checks DecodeJbig2 against.

Usage: make-jbig2-samples.py <output folder>
"""

import os
import random
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CCITT_CODES = os.path.join(HERE, '..', '..', 'userland', 'lib', 'image', 'Image.Tiff.CcittCodes.pas')

# ---------------------------------------------------------------- bitmaps

class Bitmap:
    def __init__(self, width, height, value=0):
        self.width = width
        self.height = height
        self.rows = [[value] * width for _ in range(height)]

    def get(self, x, y):
        if 0 <= x < self.width and 0 <= y < self.height:
            return self.rows[y][x]
        return 0

    def set(self, x, y, value):
        if 0 <= x < self.width and 0 <= y < self.height:
            self.rows[y][x] = value

    def packed(self):
        out = bytearray()
        for row in self.rows:
            for start in range(0, self.width, 8):
                byte = 0
                for bit in range(8):
                    byte <<= 1
                    if start + bit < self.width:
                        byte |= row[start + bit]
                out.append(byte)
        return bytes(out)

    def compose(self, other, x0, y0, operator):
        for y in range(other.height):
            for x in range(other.width):
                tx, ty = x0 + x, y0 + y
                if 0 <= tx < self.width and 0 <= ty < self.height:
                    old, new = self.rows[ty][tx], other.rows[y][x]
                    if operator == 0:
                        value = old | new
                    elif operator == 1:
                        value = old & new
                    elif operator == 2:
                        value = old ^ new
                    elif operator == 3:
                        value = 1 - (old ^ new)
                    else:
                        value = new
                    self.rows[ty][tx] = value

    def crop(self, x0, y0, width, height):
        result = Bitmap(width, height)
        for y in range(height):
            for x in range(width):
                result.rows[y][x] = self.get(x0 + x, y0 + y)
        return result


def random_shapes(rng, width, height, count, density=0.5):
    """A bitmap of blobs and lines: compresses like scanned matter."""
    bitmap = Bitmap(width, height)
    for _ in range(count):
        kind = rng.randrange(3)
        x, y = rng.randrange(width), rng.randrange(height)
        w, h = rng.randrange(1, max(2, width // 4)), rng.randrange(1, max(2, height // 4))
        for yy in range(y, min(height, y + h)):
            for xx in range(x, min(width, x + w)):
                if kind == 0 or (kind == 1 and (xx + yy) % 3 == 0) or (kind == 2 and rng.random() < density):
                    bitmap.rows[yy][xx] = 1
    return bitmap


def glyph(rng, width, height):
    bitmap = Bitmap(width, height)
    for y in range(height):
        for x in range(width):
            edge = x in (0, width - 1) or y in (0, height - 1)
            if (edge and rng.random() < 0.8) or rng.random() < 0.25:
                bitmap.rows[y][x] = 1
    return bitmap

# ---------------------------------------------------------- MQ encoder

QE = [
    (0x5601, 1, 1, 1), (0x3401, 2, 6, 0), (0x1801, 3, 9, 0), (0x0AC1, 4, 12, 0), (0x0521, 5, 29, 0),
    (0x0221, 38, 33, 0), (0x5601, 7, 6, 1), (0x5401, 8, 14, 0), (0x4801, 9, 14, 0), (0x3801, 10, 14, 0),
    (0x3001, 11, 17, 0), (0x2401, 12, 18, 0), (0x1C01, 13, 20, 0), (0x1601, 29, 21, 0), (0x5601, 15, 14, 1),
    (0x5401, 16, 14, 0), (0x5101, 17, 15, 0), (0x4801, 18, 16, 0), (0x3801, 19, 17, 0), (0x3401, 20, 18, 0),
    (0x3001, 21, 19, 0), (0x2801, 22, 19, 0), (0x2401, 23, 20, 0), (0x2201, 24, 21, 0), (0x1C01, 25, 22, 0),
    (0x1801, 26, 23, 0), (0x1601, 27, 24, 0), (0x1401, 28, 25, 0), (0x1201, 29, 26, 0), (0x1101, 30, 27, 0),
    (0x0AC1, 31, 28, 0), (0x09C1, 32, 29, 0), (0x08A1, 33, 30, 0), (0x0521, 34, 31, 0), (0x0441, 35, 32, 0),
    (0x02A1, 36, 33, 0), (0x0221, 37, 34, 0), (0x0141, 38, 35, 0), (0x0111, 39, 36, 0), (0x0085, 40, 37, 0),
    (0x0049, 41, 38, 0), (0x0025, 42, 39, 0), (0x0015, 43, 40, 0), (0x0009, 44, 41, 0), (0x0005, 45, 42, 0),
    (0x0001, 45, 43, 0), (0x5601, 46, 46, 0)]


class Contexts:
    """A table of contexts: index -> [state, more probable symbol]."""
    def __init__(self):
        self.table = {}

    def get(self, index):
        if index not in self.table:
            self.table[index] = [0, 0]
        return self.table[index]


class MqEncoder:
    """The encoder of T.88 Annex E (INITENC, ENCODE, FLUSH)."""
    def __init__(self):
        self.a = 0x8000
        self.c = 0
        self.ct = 12
        self.out = bytearray([0])  # the byte before the first: never written

    def byte_out(self):
        if self.out[-1] == 0xFF:
            self._carry_free()
            return
        if self.c < 0x8000000:
            self.out.append((self.c >> 19) & 0xFF)
            self.c &= 0x7FFFF
            self.ct = 8
        else:
            self.out[-1] += 1
            if self.out[-1] == 0xFF:
                self.c &= 0x7FFFFFF
                self._carry_free()
            else:
                self.out.append((self.c >> 19) & 0xFF)
                self.c &= 0x7FFFF
                self.ct = 8

    def _carry_free(self):
        self.out.append((self.c >> 20) & 0xFF)
        self.c &= 0xFFFFF
        self.ct = 7

    def renormalize(self):
        while True:
            self.a = (self.a << 1) & 0xFFFF
            self.c <<= 1
            self.ct -= 1
            if self.ct == 0:
                self.byte_out()
            if self.a & 0x8000:
                break

    def encode(self, context, bit):
        state, mps = context
        qe, nmps, nlps, switch = QE[state]
        self.a -= qe
        if bit == mps:
            if self.a & 0x8000 == 0:
                if self.a < qe:
                    self.a = qe
                else:
                    self.c += qe
                context[0] = nmps
                self.renormalize()
            else:
                self.c += qe
        else:
            if self.a < qe:
                self.c += qe
            else:
                self.a = qe
            if switch:
                context[1] = 1 - mps
            context[0] = nlps
            self.renormalize()

    def finish(self):
        temp = self.c + self.a
        self.c |= 0xFFFF
        if self.c >= temp:
            self.c -= 0x8000
        self.c <<= self.ct
        self.byte_out()
        self.c <<= self.ct
        self.byte_out()
        data = bytes(self.out[1:])
        if not data.endswith(b'\xff'):
            data += b'\xff'
        return data + b'\xac'


def encode_integer(encoder, contexts, value):
    """Annex A; value None is the out-of-band value."""
    previous = [1]

    def bit(d):
        encoder.encode(contexts.get(previous[0]), d)
        if previous[0] < 256:
            previous[0] = (previous[0] << 1) | d
        else:
            previous[0] = (((previous[0] << 1) | d) & 511) | 256

    def bits(v, count):
        for shift in range(count - 1, -1, -1):
            bit((v >> shift) & 1)

    if value is None:
        bit(1)
        bit(0)
        bits(0, 2)
        return
    bit(1 if value < 0 else 0)
    m = abs(value)
    for prefix, count, low in ((0, 2, 0), (1, 4, 4), (2, 6, 20), (3, 8, 84), (4, 12, 340)):
        if m < low + (1 << count):
            for _ in range(prefix):
                bit(1)
            bit(0)
            bits(m - low, count)
            return
    for _ in range(5):
        bit(1)
    bits(m - 4436, 32)


def encode_id(encoder, contexts, value, length):
    previous = 1
    for shift in range(length - 1, -1, -1):
        d = (value >> shift) & 1
        encoder.encode(contexts.get(previous), d)
        previous = (previous << 1) | d

# -------------------------------------------------------- generic regions

GENERIC_PIXELS = {
    0: [(-1, 0), (-2, 0), (-3, 0), (-4, 0), 'A0', (2, -1), (1, -1), (0, -1), (-1, -1), (-2, -1), 'A1', 'A2',
        (1, -2), (0, -2), (-1, -2), 'A3'],
    1: [(-1, 0), (-2, 0), (-3, 0), 'A0', (2, -1), (1, -1), (0, -1), (-1, -1), (-2, -1), (2, -2), (1, -2),
        (0, -2), (-1, -2)],
    2: [(-1, 0), (-2, 0), 'A0', (1, -1), (0, -1), (-1, -1), (-2, -1), (1, -2), (0, -2), (-1, -2)],
    3: [(-1, 0), (-2, 0), (-3, 0), (-4, 0), 'A0', (1, -1), (0, -1), (-1, -1), (-2, -1), (-3, -1)],
}
TYPICAL_CONTEXTS = {0: 0x9B25, 1: 0x0795, 2: 0x00E5, 3: 0x0195}
NOMINAL_AT = {0: [(3, -1), (-3, -1), (2, -2), (-2, -2)], 1: [(3, -1)], 2: [(2, -1)], 3: [(2, -1)]}


def encode_generic(encoder, contexts, bitmap, template, at, typical=False, skip=None):
    pixels = []
    for entry in GENERIC_PIXELS[template]:
        pixels.append(at[int(entry[1])] if isinstance(entry, str) else entry)
    previous_typical = 0
    for y in range(bitmap.height):
        if typical:
            same = bitmap.rows[y] == (bitmap.rows[y - 1] if y > 0 else [0] * bitmap.width)
            same = 1 if same else 0
            encoder.encode(contexts.get(TYPICAL_CONTEXTS[template]), same ^ previous_typical)
            previous_typical = same
            if same:
                continue
        for x in range(bitmap.width):
            if skip is not None and skip.get(x, y):
                continue
            context = 0
            for index, (dx, dy) in enumerate(pixels):
                context |= bitmap.get(x + dx, y + dy) << index
            encoder.encode(contexts.get(context), bitmap.rows[y][x])


REFINEMENT_PIXELS = {
    0: [('R', 1, 1), ('R', 0, 1), ('R', -1, 1), ('R', 1, 0), ('R', 0, 0), ('R', -1, 0), ('R', 1, -1), ('R', 0, -1),
        ('R', 'A1'), ('G', -1, 0), ('G', 1, -1), ('G', 0, -1), ('G', 'A0')],
    1: [('R', 1, 1), ('R', 0, 1), ('R', 1, 0), ('R', 0, 0), ('R', -1, 0), ('R', 0, -1), ('G', -1, 0), ('G', 1, -1),
        ('G', 0, -1), ('G', -1, -1)],
}


def encode_refinement(encoder, contexts, bitmap, reference, template, dx, dy, at, typical=False):
    pixels = []
    for entry in REFINEMENT_PIXELS[template]:
        if entry[1] in ('A0', 'A1'):
            pixels.append((entry[0],) + at[int(entry[1][1])])
        else:
            pixels.append(entry)

    def uniform(x, y):
        rx, ry = x - dx, y - dy
        first = reference.get(rx - 1, ry - 1)
        for yy in (-1, 0, 1):
            for xx in (-1, 0, 1):
                if reference.get(rx + xx, ry + yy) != first:
                    return None
        return first

    ltp = 0
    for y in range(bitmap.height):
        if typical:
            row_typical = 1
            for x in range(bitmap.width):
                value = uniform(x, y)
                if value is not None and value != bitmap.rows[y][x]:
                    row_typical = 0
                    break
            encoder.encode(contexts.get(0x0010 if template == 0 else 0x0008), row_typical ^ ltp)
            ltp = row_typical
        for x in range(bitmap.width):
            if ltp and uniform(x, y) is not None:
                continue
            context = 0
            for index, (which, px, py) in enumerate(pixels):
                if which == 'R':
                    value = reference.get(x - dx + px, y - dy + py)
                else:
                    value = bitmap.get(x + px, y + py)
                context |= value << index
            encoder.encode(contexts.get(context), bitmap.rows[y][x])

# ------------------------------------------------------------------- MMR

def read_ccitt_codes():
    text = open(CCITT_CODES).read()
    tables = {}
    for name in ('WhiteCodes', 'BlackCodes', 'ExtendedMakeUpCodes'):
        start = text.index(name + ':')
        end = text.index(');', start)
        tables[name] = {int(run): code for run, code in
                        re.findall(r"\(Run: (\d+); Code: '([01]+)'\)", text[start:end])}
    for name in ('WhiteCodes', 'BlackCodes'):
        tables[name].update(tables['ExtendedMakeUpCodes'])
    return tables['WhiteCodes'], tables['BlackCodes']


class BitWriter:
    def __init__(self):
        self.bits = []

    def write(self, code):
        self.bits.extend(int(c) for c in code)

    def write_value(self, value, count):
        for shift in range(count - 1, -1, -1):
            self.bits.append((value >> shift) & 1)

    def align(self):
        while len(self.bits) % 8:
            self.bits.append(0)

    def data(self):
        self.align()
        return bytes(int(''.join(map(str, self.bits[i:i + 8])), 2) for i in range(0, len(self.bits), 8))


def encode_mmr(bitmap, end_of_block=False):
    white, black = read_ccitt_codes()

    def run_codes(run, table):
        codes = ''
        while run >= 2560:
            codes += table[2560]
            run -= 2560
        if run >= 64:
            codes += table[run // 64 * 64]
            run %= 64
        return codes + table[run]

    def changes(row):
        result, colour = [], 0
        for x, value in enumerate(row):
            if value != colour:
                result.append(x)
                colour = value
        return result

    writer = BitWriter()
    width = bitmap.width
    reference = []
    for row in bitmap.rows:
        current = changes(row)
        a0, colour = -1, 0
        while a0 < width:
            a1 = next((c for c in current if c > a0), width)
            a2 = next((c for c in current if c > a1), width)
            b1 = next((c for i, c in enumerate(reference) if c > a0 and i % 2 == colour), width)
            b2 = next((c for c in reference if c > b1), width)
            if b2 < a1:
                writer.write('0001')
                a0 = b2
            elif abs(a1 - b1) <= 3:
                writer.write({0: '1', 1: '011', 2: '000011', 3: '0000011',
                              -1: '010', -2: '000010', -3: '0000010'}[a1 - b1])
                a0 = a1
                colour = 1 - colour
            else:
                writer.write('001')
                start = max(a0, 0)
                first, second = (white, black) if colour == 0 else (black, white)
                writer.write(run_codes(a1 - start, first))
                writer.write(run_codes(a2 - a1, second))
                a0 = a2
        reference = current
    if end_of_block:
        writer.write('000000000001000000000001')
    return writer.data()

# ---------------------------------------------------------------- Huffman

INF = float('inf')
# The standard tables as T.88 B.5 prints them: (low, high, prefix, range
# bits, kind) with kind '' for a normal line, 'L' lower, 'U' upper, 'O' OOB.
STANDARD_TABLES = {
    1: [(0, 15, '0', 4, ''), (16, 271, '10', 8, ''), (272, 65807, '110', 16, ''), (65808, INF, '111', 32, 'U')],
    2: [(0, 0, '0', 0, ''), (1, 1, '10', 0, ''), (2, 2, '110', 0, ''), (3, 10, '1110', 3, ''),
        (11, 74, '11110', 6, ''), (75, INF, '111110', 32, 'U'), (None, None, '111111', 0, 'O')],
    4: [(1, 1, '0', 0, ''), (2, 2, '10', 0, ''), (3, 3, '110', 0, ''), (4, 11, '1110', 3, ''),
        (12, 75, '11110', 6, ''), (76, INF, '11111', 32, 'U')],
    6: [(-2048, -1025, '11100', 10, ''), (-1024, -513, '1000', 9, ''), (-512, -257, '1001', 8, ''),
        (-256, -129, '1010', 7, ''), (-128, -65, '11101', 6, ''), (-64, -33, '11110', 5, ''),
        (-32, -1, '1011', 5, ''), (0, 127, '00', 7, ''), (128, 255, '010', 7, ''), (256, 511, '011', 8, ''),
        (512, 1023, '1100', 9, ''), (1024, 2047, '1101', 10, ''), (-INF, -2049, '111110', 32, 'L'),
        (2048, INF, '111111', 32, 'U')],
    7: [(-1024, -513, '1000', 9, ''), (-512, -257, '000', 8, ''), (-256, -129, '1001', 7, ''),
        (-128, -65, '11010', 6, ''), (-64, -33, '11011', 5, ''), (-32, -1, '1010', 5, ''), (0, 31, '1011', 5, ''),
        (32, 63, '11100', 5, ''), (64, 127, '11101', 6, ''), (128, 255, '1100', 7, ''), (256, 511, '001', 8, ''),
        (512, 1023, '010', 9, ''), (1024, 2047, '011', 10, ''), (-INF, -1025, '11110', 32, 'L'),
        (2048, INF, '11111', 32, 'U')],
    8: [(-15, -8, '11111100', 3, ''), (-7, -6, '111111100', 1, ''), (-5, -4, '11111101', 1, ''),
        (-3, -3, '111111101', 0, ''), (-2, -2, '1111100', 0, ''), (-1, -1, '1010', 0, ''), (0, 1, '00', 1, ''),
        (2, 2, '11010', 0, ''), (3, 3, '111010', 0, ''), (4, 19, '100', 4, ''), (20, 21, '111011', 1, ''),
        (22, 37, '1011', 4, ''), (38, 69, '1100', 5, ''), (70, 133, '11011', 6, ''), (134, 261, '11100', 7, ''),
        (262, 389, '111100', 7, ''), (390, 645, '1111101', 8, ''), (646, 1669, '111101', 10, ''),
        (-INF, -16, '111111110', 32, 'L'), (1670, INF, '111111111', 32, 'U'), (None, None, '01', 0, 'O')],
    9: [(-31, -16, '11111100', 4, ''), (-15, -12, '111111100', 2, ''), (-11, -8, '11111101', 2, ''),
        (-7, -6, '111111101', 1, ''), (-5, -4, '1111100', 1, ''), (-3, -2, '1010', 1, ''), (-1, 0, '010', 1, ''),
        (1, 2, '011', 1, ''), (3, 4, '11010', 1, ''), (5, 6, '111010', 1, ''), (7, 38, '100', 5, ''),
        (39, 42, '111011', 2, ''), (43, 74, '1011', 5, ''), (75, 138, '1100', 6, ''), (139, 266, '11011', 7, ''),
        (267, 522, '11100', 8, ''), (523, 778, '111100', 8, ''), (779, 1290, '1111101', 9, ''),
        (1291, 3338, '111101', 11, ''), (-INF, -32, '111111110', 32, 'L'), (3339, INF, '111111111', 32, 'U'),
        (None, None, '00', 0, 'O')],
    10: [(-21, -6, '1111010', 4, ''), (-5, -5, '11111100', 0, ''), (-4, -4, '1111011', 0, ''),
         (-3, -3, '11000', 0, ''), (-2, 1, '00', 2, ''), (2, 2, '11001', 0, ''), (3, 3, '110110', 0, ''),
         (4, 4, '1111100', 0, ''), (5, 5, '11111101', 0, ''), (6, 69, '01', 6, ''), (70, 101, '11010', 5, ''),
         (102, 133, '110111', 5, ''), (134, 197, '111000', 6, ''), (198, 325, '111001', 7, ''),
         (326, 581, '111010', 8, ''), (582, 1093, '111011', 9, ''), (1094, 2117, '111100', 10, ''),
         (2118, 4165, '1111101', 11, ''), (-INF, -22, '11111110', 32, 'L'), (4166, INF, '11111111', 32, 'U'),
         (None, None, '10', 0, 'O')],
    11: [(1, 1, '0', 0, ''), (2, 3, '10', 1, ''), (4, 4, '1100', 0, ''), (5, 6, '1101', 1, ''), (7, 8, '11100', 1, ''),
         (9, 12, '11101', 2, ''), (13, 16, '111100', 2, ''), (17, 20, '1111010', 2, ''), (21, 28, '1111011', 3, ''),
         (29, 44, '1111100', 4, ''), (45, 76, '1111101', 5, ''), (77, 140, '1111110', 6, ''),
         (141, INF, '1111111', 32, 'U')],
    12: [(1, 1, '0', 0, ''), (2, 2, '10', 0, ''), (3, 4, '110', 1, ''), (5, 5, '11100', 0, ''), (6, 7, '11101', 1, ''),
         (8, 9, '111100', 1, ''), (10, 10, '1111010', 0, ''), (11, 12, '1111011', 1, ''), (13, 16, '1111100', 2, ''),
         (17, 24, '1111101', 3, ''), (25, 40, '1111110', 4, ''), (41, 72, '11111110', 5, ''),
         (73, INF, '11111111', 32, 'U')],
    13: [(1, 1, '0', 0, ''), (2, 2, '100', 0, ''), (3, 3, '1100', 0, ''), (4, 4, '11100', 0, ''), (5, 6, '1101', 1, ''),
         (7, 14, '101', 3, ''), (15, 16, '111010', 1, ''), (17, 20, '111011', 2, ''), (21, 28, '111100', 3, ''),
         (29, 44, '111101', 4, ''), (45, 76, '111110', 5, ''), (77, 140, '1111110', 6, ''),
         (141, INF, '1111111', 32, 'U')],
    14: [(-2, -2, '100', 0, ''), (-1, -1, '101', 0, ''), (0, 0, '0', 0, ''), (1, 1, '110', 0, ''), (2, 2, '111', 0, '')],
    15: [(-24, -9, '1111100', 4, ''), (-8, -5, '111100', 2, ''), (-4, -3, '11100', 1, ''), (-2, -2, '1100', 0, ''),
         (-1, -1, '100', 0, ''), (0, 0, '0', 0, ''), (1, 1, '101', 0, ''), (2, 2, '1101', 0, ''),
         (3, 4, '11101', 1, ''), (5, 8, '111101', 2, ''), (9, 24, '1111101', 4, ''), (-INF, -25, '1111110', 32, 'L'),
         (25, INF, '1111111', 32, 'U')],
}


def huffman_encode(writer, table, value):
    """Writes value (None: OOB) with a table of lines as above."""
    for low, high, prefix, bits, kind in table:
        if kind == 'O':
            if value is None:
                writer.write(prefix)
                return
            continue
        if value is None or not (low <= value <= high):
            continue
        writer.write(prefix)
        writer.write_value((high - value) if kind == 'L' else (value - low), bits)
        return
    raise ValueError('value %r not in table' % (value,))


def assign_codes(lengths):
    """B.3: canonical codes from prefix lengths."""
    counts = {}
    for length in lengths:
        counts[length] = counts.get(length, 0) + 1
    counts[0] = 0
    codes = [None] * len(lengths)
    first = 0
    for length in range(1, max(lengths + [0]) + 1):
        first = (first + counts.get(length - 1, 0)) * 2
        code = first
        for index, line_length in enumerate(lengths):
            if line_length == length:
                codes[index] = format(code, '0%db' % length)
                code += 1
    return codes


def custom_table(lines, low, high, oob, lower_prefix, upper_prefix, oob_prefix, prefix_bits=4, range_bits=5):
    """A code table segment's data (B.2) and the same table as lines for
    huffman_encode. lines: (prefix length, range length) of normal lines."""
    writer = BitWriter()
    flags = (1 if oob else 0) | ((prefix_bits - 1) << 1) | ((range_bits - 1) << 4)
    current = low
    lengths, ranges = [], []
    for prefix_length, range_length in lines:
        writer.write_value(prefix_length, prefix_bits)
        writer.write_value(range_length, range_bits)
        lengths.append(prefix_length)
        ranges.append((current, current + (1 << range_length) - 1, range_length, ''))
        current += 1 << range_length
    assert current >= high
    writer.write_value(lower_prefix, prefix_bits)
    writer.write_value(upper_prefix, prefix_bits)
    lengths += [lower_prefix, upper_prefix]
    ranges += [(-INF, low - 1, 32, 'L'), (high, INF, 32, 'U')]
    if oob:
        writer.write_value(oob_prefix, prefix_bits)
        lengths.append(oob_prefix)
        ranges.append((None, None, 0, 'O'))
    data = bytes([flags]) + low.to_bytes(4, 'big', signed=True) + high.to_bytes(4, 'big', signed=True) + writer.data()
    codes = assign_codes(lengths)
    table = [(r[0], r[1], code, r[2], r[3]) for r, code in zip(ranges, codes) if code is not None]
    return data, table

# ---------------------------------------------------------------- segments

def segment(number, kind, data, page=1, referred=(), retain=0, long_page=False):
    header = number.to_bytes(4, 'big')
    header += bytes([kind | (0x40 if long_page else 0)])
    if len(referred) <= 4:
        header += bytes([(len(referred) << 5) | retain])
    else:
        header += ((7 << 29) | len(referred)).to_bytes(4, 'big')
        header += bytes((len(referred) + 8) // 8)
    for r in referred:
        if number <= 256:
            header += bytes([r])
        elif number <= 65536:
            header += r.to_bytes(2, 'big')
        else:
            header += r.to_bytes(4, 'big')
    header += page.to_bytes(4 if long_page else 1, 'big')
    header += (0xFFFFFFFF if data is None else len(data)).to_bytes(4, 'big')
    return header


def full_segment(number, kind, data, **options):
    return segment(number, kind, data, **options) + data


def page_info(width, height, default_pixel=0, operator=0, striped=False, stripe_size=0, flags=0):
    data = width.to_bytes(4, 'big') + height.to_bytes(4, 'big') + bytes(8)
    data += bytes([flags | (default_pixel << 2) | (operator << 3) | 0x40])
    data += ((0x8000 if striped else 0) | stripe_size).to_bytes(2, 'big')
    return data


def region_info(width, height, x, y, operator):
    return (width.to_bytes(4, 'big') + height.to_bytes(4, 'big') + x.to_bytes(4, 'big') + y.to_bytes(4, 'big')
            + bytes([operator]))


def at_bytes(pairs):
    return b''.join(bytes([dx & 0xFF, dy & 0xFF]) for dx, dy in pairs)


def generic_region(bitmap, template, at, typical=False):
    encoder = MqEncoder()
    encode_generic(encoder, Contexts(), bitmap, template, at, typical)
    flags = (template << 1) | (8 if typical else 0)
    return bytes([flags]) + at_bytes(at) + encoder.finish()

# ----------------------------------------------------- symbols and text

def symbol_dictionary_arithmetic(symbols, template=0, at=None, export=None, refine_from=None, input_symbols=(),
                                 retain_flags=0, generic_contexts=None):
    """symbols: bitmaps, grouped by height in the order given. refine_from:
    for each symbol, None or (index of an earlier symbol, dx, dy)."""
    at = at or NOMINAL_AT[template]
    input_count = len(input_symbols)
    refagg = refine_from is not None
    flags = (2 if refagg else 0) | (template << 10) | retain_flags
    data = flags.to_bytes(2, 'big') + at_bytes(at if template == 0 else at[:1])
    if refagg:
        data += at_bytes([(-1, -1), (-1, -1)])
    total = input_count + len(symbols)
    export = export if export is not None else [i >= input_count for i in range(total)]
    data += sum(export).to_bytes(4, 'big') + len(symbols).to_bytes(4, 'big')
    encoder = MqEncoder()
    height_contexts, width_contexts, export_contexts = Contexts(), Contexts(), Contexts()
    aggregate_contexts, id_contexts, rdx_contexts, rdy_contexts = Contexts(), Contexts(), Contexts(), Contexts()
    generic = generic_contexts if generic_contexts is not None else Contexts()
    refinement = Contexts()
    code_length = max(0, (total - 1).bit_length())
    all_symbols = list(input_symbols)
    height, index = 0, 0
    while index < len(symbols):
        class_height = symbols[index].height
        encode_integer(encoder, height_contexts, class_height - height)
        height = class_height
        width = 0
        while index < len(symbols) and symbols[index].height == class_height:
            symbol = symbols[index]
            encode_integer(encoder, width_contexts, symbol.width - width)
            width = symbol.width
            if not refagg:
                encode_generic(encoder, generic, symbol, template, at)
            else:
                encode_integer(encoder, aggregate_contexts, 1)
                source, dx, dy = refine_from[index]
                encode_id(encoder, id_contexts, source, code_length)
                encode_integer(encoder, rdx_contexts, dx)
                encode_integer(encoder, rdy_contexts, dy)
                reference = all_symbols[source]
                encode_refinement(encoder, refinement, symbol, reference, 0, dx, dy, [(-1, -1), (-1, -1)])
            all_symbols.append(symbol)
            index += 1
        encode_integer(encoder, width_contexts, None)
    position, flag = 0, 0
    while position < total:
        run = 0
        while position + run < total and export[position + run] == flag:
            run += 1
        encode_integer(encoder, export_contexts, run)
        position += run
        flag = 1 - flag
    return data + encoder.finish()


def render_text(width, height, instances, symbols, operator=0, default_pixel=0, refinements=None):
    region = Bitmap(width, height, default_pixel)
    for index, (symbol_id, x, y) in enumerate(instances):
        bitmap = symbols[symbol_id]
        if refinements and index in refinements:
            refined = refinements[index]
            bitmap = refined[0]
        region.compose(bitmap, x, y, operator)
    return region


def symbol_code_table(count):
    """A Huffman symbol ID table giving every symbol a code of the same
    length: its run-code lengths, run codes, and the symbol codes."""
    length = max(1, (count - 1).bit_length())
    writer = BitWriter()
    run_lengths = [0] * 35
    run_lengths[length] = 1
    run_lengths[32] = 1
    for value in run_lengths:
        writer.write_value(value, 4)
    run_codes = assign_codes(run_lengths)
    filled = 0
    writer.write(run_codes[length])
    filled = 1
    while count - filled >= 3:
        repeat = min(6, count - filled)
        writer.write(run_codes[32])
        writer.write_value(repeat - 3, 2)
        filled += repeat
    while filled < count:
        writer.write(run_codes[length])
        filled += 1
    writer.align()
    codes = assign_codes([length] * count)
    return writer, codes


def text_region_segment_data(info, flags, huffman_flags, instance_count, refinement_at, coded):
    data = info + flags.to_bytes(2, 'big')
    if huffman_flags is not None:
        data += huffman_flags.to_bytes(2, 'big')
    if refinement_at:
        data += at_bytes(refinement_at)
    return data + instance_count.to_bytes(4, 'big') + coded


def text_region_stream(instances, symbols, corner=1, transposed=False, log_strips=0, ds_offset=0, huffman=None,
                       refinements=None, encoder=None, refinement_template=0):
    """Codes the instances (symbol, x, y of the top left of what is drawn):
    with the arithmetic encoder given (huffman None), or with the Huffman
    tables {'fs', 'ds', 'dt', 'rdw', 'rdh', 'rdx', 'rdy', 'rsize'} and the
    symbol codes 'ids' (returning the bytes). refinements (for SBREFINE):
    {instance index: (bitmap, rdw, rdh, rdx, rdy)}."""
    strips = 1 << log_strips
    items = []
    for index, (symbol_id, x, y) in enumerate(instances):
        bitmap = refinements[index][0] if refinements and index in refinements else symbols[symbol_id]
        w, h = bitmap.width, bitmap.height
        cx = x + (w - 1 if corner in (2, 3) else 0)
        cy = y + (h - 1 if corner in (0, 2) else 0)
        s, t = (cy, cx) if transposed else (cx, cy)
        items.append((t // strips, s, t, index, w, h))
    items.sort(key=lambda item: (item[0], item[1], item[3]))
    code_length = max(0, (len(symbols) - 1).bit_length())
    contexts = {name: Contexts() for name in ('dt', 'fs', 'ds', 'it', 'id', 'ri', 'rdw', 'rdh', 'rdx', 'rdy', 'gr')}
    writer = BitWriter()

    def value(name, v):
        if huffman is None:
            encode_integer(encoder, contexts[name], v)
        else:
            huffman_encode(writer, huffman[name], v)

    # The Huffman DT tables cannot code 0: start a strip above.
    initial = 1 if huffman is not None else 0
    value('dt', initial)
    strip_t, first_s, current_s = -initial * strips, 0, 0
    position = 0
    while position < len(items):
        strip = items[position][0]
        value('dt', strip - strip_t // strips)
        strip_t = strip * strips
        first = True
        while position < len(items) and items[position][0] == strip:
            _, s, t, index, w, h = items[position]
            symbol_id = instances[index][0]
            refined = refinements.get(index) if refinements else None
            pre = (w - 1) if (not transposed and corner in (2, 3)) else (h - 1) if (transposed and corner in (0, 2)) else 0
            cursor = s - pre
            if first:
                value('fs', cursor - first_s)
                first_s = cursor
                first = False
            else:
                value('ds', cursor - current_s - ds_offset)
            if strips > 1:
                if huffman is None:
                    encode_integer(encoder, contexts['it'], t - strip_t)
                else:
                    writer.write_value(t - strip_t, log_strips)
            if huffman is None:
                encode_id(encoder, contexts['id'], symbol_id, code_length)
            else:
                writer.write(huffman['ids'][symbol_id])
            if refinements is not None:
                if huffman is None:
                    encode_integer(encoder, contexts['ri'], 1 if refined else 0)
                else:
                    writer.write_value(1 if refined else 0, 1)
            if refined is not None:
                bitmap, rdw, rdh, rdx, rdy = refined
                value('rdw', rdw)
                value('rdh', rdh)
                value('rdx', rdx)
                value('rdy', rdy)
                dx, dy = (rdw >> 1) + rdx, (rdh >> 1) + rdy
                if huffman is None:
                    encode_refinement(encoder, contexts['gr'], bitmap, symbols[symbol_id], refinement_template, dx,
                                      dy, [(-1, -1), (-1, -1)])
                else:
                    part = MqEncoder()
                    encode_refinement(part, contexts['gr'], bitmap, symbols[symbol_id], refinement_template, dx, dy,
                                      [(-1, -1), (-1, -1)])
                    coded = part.finish()
                    huffman_encode(writer, huffman['rsize'], len(coded))
                    writer.align()
                    for byte in coded:
                        writer.write_value(byte, 8)
            post = (w - 1) if (not transposed and corner in (0, 1)) else (h - 1) if (transposed and corner in (1, 3)) else 0
            current_s = s + post
            position += 1
        value('ds', None)
    return writer.data() if huffman is not None else None


def refine_bitmap(rng, bitmap, dw=0, dh=0):
    """A slightly changed copy of a bitmap, perhaps larger or smaller."""
    result = Bitmap(bitmap.width + dw, bitmap.height + dh)
    for y in range(result.height):
        for x in range(result.width):
            value = bitmap.get(x, y)
            if rng.random() < 0.08:
                value = 1 - value
            result.rows[y][x] = value
    return result


def text_flags(huffman=False, refine=False, log_strips=0, corner=1, transposed=False, operator=0, default_pixel=0,
               ds_offset=0, refinement_template=0):
    return ((1 if huffman else 0) | (2 if refine else 0) | (log_strips << 2) | (corner << 4)
            | (0x40 if transposed else 0) | (operator << 7) | (default_pixel << 9) | ((ds_offset & 0x1F) << 10)
            | (refinement_template << 15))

# ---------------------------------------------------------------- samples

def fnv1a(data):
    value = 0x811C9DC5
    for byte in data:
        value = ((value ^ byte) * 0x01000193) & 0xFFFFFFFF
    return value


def sample_generic(rng):
    """Every generic template, with and without typical prediction and
    with moved AT pixels, combined with every operator."""
    page = Bitmap(160, 120)
    segments = full_segment(0, 48, page_info(160, 120))
    number = 1
    cases = [(0, NOMINAL_AT[0], False, 0), (1, [(-4, -1)], True, 0), (2, [(-3, -2)], True, 2),
             (3, NOMINAL_AT[3], True, 3), (0, [(-5, -1), (4, -1), (-1, -3), (5, -3)], True, 1),
             (2, NOMINAL_AT[2], False, 4)]
    for template, at, typical, operator in cases:
        width, height = rng.randrange(30, 90), rng.randrange(20, 60)
        bitmap = random_shapes(rng, width, height, 12)
        for y in range(1, height, 7):
            bitmap.rows[y] = list(bitmap.rows[y - 1])
        x, y = rng.randrange(0, 160 - width // 2), rng.randrange(0, 120 - height // 2)
        data = region_info(width, height, x, y, operator) + generic_region(bitmap, template, at, typical)
        segments += full_segment(number, 38, data)
        page.compose(bitmap, x, y, operator)
        number += 1
    segments += full_segment(number, 49, b'')
    return segments, b'', page


def sample_mmr(rng):
    page = Bitmap(300, 90)
    segments = full_segment(0, 48, page_info(300, 90))
    first = random_shapes(rng, 300, 50, 30)
    segments += full_segment(1, 38, region_info(300, 50, 0, 0, 0) + bytes([1]) + encode_mmr(first))
    page.compose(first, 0, 0, 0)
    second = random_shapes(rng, 200, 40, 25, 0.3)
    segments += full_segment(2, 39, region_info(200, 40, 50, 50, 2) + bytes([1]) + encode_mmr(second, True))
    page.compose(second, 50, 50, 2)
    segments += full_segment(3, 49, b'')
    return segments, b'', page


def sample_striped(rng):
    """A page of unknown height: stripes ended by end of stripe segments,
    default pixel 1, a generic region of unknown data length."""
    width = 120
    page = Bitmap(width, 0)
    segments = full_segment(0, 48, page_info(width, 0xFFFFFFFF, default_pixel=1, striped=True, stripe_size=40))
    number = 1
    top = 0
    for stripe in range(3):
        height = 40 if stripe < 2 else 25
        page.rows += [[1] * width for _ in range(height)]
        page.height += height
        bitmap = random_shapes(rng, width, height, 10)
        if stripe == 1:
            # Unknown data length: the data ends with 0xFF 0xAC and the row count.
            encoder = MqEncoder()
            encode_generic(encoder, Contexts(), bitmap, 0, NOMINAL_AT[0])
            coded = encoder.finish()
            data = region_info(width, 0xFFFFFFFF, 0, top, 2) + bytes([0]) + at_bytes(NOMINAL_AT[0]) + coded
            data += height.to_bytes(4, 'big')
            segments += segment(number, 38, None) + data
        else:
            data = region_info(width, height, 0, top, 2) + generic_region(bitmap, 1, [(3, -1)], True)
            segments += full_segment(number, 38, data)
        page.compose(bitmap, 0, top, 2)
        number += 1
        top += height
        segments += full_segment(number, 50, (top - 1).to_bytes(4, 'big'))
        number += 1
    segments += full_segment(number, 49, b'')
    return segments, b'', page


def sample_refinement(rng):
    """Refinements of what the page shows: template 0 with moved AT pixels
    and TPGRON, then template 1. (jbig2dec misplaces the reference of a
    refinement of the page that does not start at its top left corner;
    the intermediate sample has one.)"""
    page = Bitmap(100, 80)
    segments = full_segment(0, 48, page_info(100, 80, flags=2))
    base = random_shapes(rng, 70, 50, 9)
    segments += full_segment(1, 38, region_info(70, 50, 10, 5, 0) + generic_region(base, 0, NOMINAL_AT[0]))
    page.compose(base, 10, 5, 0)
    number = 2
    for template, at, typical, (x, y, width, height) in (
            (0, [(-1, -1), (-2, -1)], True, (0, 0, 80, 55)), (1, [(0, 0), (0, 0)], False, (0, 0, 100, 80))):
        area = page.crop(x, y, width, height)
        refined = refine_bitmap(rng, area)
        encoder = MqEncoder()
        encode_refinement(encoder, Contexts(), refined, area, template, 0, 0, at, typical=typical)
        flags = template | (2 if typical else 0)
        data = region_info(width, height, x, y, 4) + bytes([flags])
        if template == 0:
            data += at_bytes(at)
        segments += full_segment(number, 42, data + encoder.finish())
        page.compose(refined, x, y, 4)
        number += 1
    segments += full_segment(number, 49, b'')
    return segments, b'', page


def sample_intermediate(rng):
    """An intermediate generic region refined by an immediate refinement
    region that refers to it, and a refinement of part of the page (away
    from its top left corner). Neither is one jbig2dec decodes right."""
    page = Bitmap(100, 80)
    segments = full_segment(0, 48, page_info(100, 80, flags=2 | 0x20))
    base = random_shapes(rng, 70, 50, 9)
    segments += full_segment(1, 36, region_info(70, 50, 10, 5, 0) + generic_region(base, 0, NOMINAL_AT[0]))
    refined = refine_bitmap(rng, base)
    encoder = MqEncoder()
    at = [(-1, -1), (-2, -1)]
    encode_refinement(encoder, Contexts(), refined, base, 0, 0, 0, at, typical=True)
    segments += full_segment(2, 42, region_info(70, 50, 10, 5, 0) + bytes([2]) + at_bytes(at) + encoder.finish(),
                             referred=[1])
    page.compose(refined, 10, 5, 0)
    area = page.crop(30, 20, 50, 40)
    again = refine_bitmap(rng, area)
    encoder = MqEncoder()
    encode_refinement(encoder, Contexts(), again, area, 1, 0, 0, [(0, 0), (0, 0)], typical=True)
    segments += full_segment(3, 42, region_info(50, 40, 30, 20, 4) + bytes([3]) + encoder.finish())
    page.compose(again, 30, 20, 4)
    segments += full_segment(4, 49, b'')
    return segments, b'', page


def make_glyphs(rng, count, heights=(7, 9, 12, 16)):
    glyphs = []
    for height in heights:
        for _ in range(count // len(heights)):
            glyphs.append(glyph(rng, rng.randrange(3, 14), height))
    return glyphs


def scatter(rng, glyphs, width, height, count, top=-4):
    instances = []
    for _ in range(count):
        symbol_id = rng.randrange(len(glyphs))
        instances.append((symbol_id, rng.randrange(-4, width - 2), rng.randrange(top, height - 2)))
    return instances


def sample_text_arithmetic(rng):
    """A symbol dictionary in the globals; text regions with each
    reference corner, strips, transposition, an S offset, refinements."""
    glyphs = make_glyphs(rng, 40)
    globals_ = full_segment(0, 0, symbol_dictionary_arithmetic(glyphs), page=0)
    page = Bitmap(200, 150)
    segments = full_segment(1, 48, page_info(200, 150))
    number = 2
    cases = [dict(corner=1), dict(corner=0, log_strips=2, ds_offset=-2), dict(corner=3, transposed=True, log_strips=1),
             dict(corner=2, operator=2), dict(corner=1, refine=True)]
    for case in cases:
        width, height = rng.randrange(80, 150), rng.randrange(40, 90)
        x, y = rng.randrange(0, 200 - width), rng.randrange(0, 150 - height)
        instances = scatter(rng, glyphs, width, height, 30)
        refinements = None
        if case.get('refine'):
            refinements = {}
            for index in range(0, len(instances), 3):
                rdw, rdh = rng.randrange(-1, 3), rng.randrange(-1, 3)
                refinements[index] = (refine_bitmap(rng, glyphs[instances[index][0]], rdw, rdh), rdw, rdh,
                                      rng.randrange(-1, 2), rng.randrange(-1, 2))
        encoder = MqEncoder()
        text_region_stream(instances, glyphs, case.get('corner', 1), case.get('transposed', False),
                           case.get('log_strips', 0), case.get('ds_offset', 0), None, refinements, encoder)
        operator = case.get('operator', 0)
        flags = text_flags(refine=refinements is not None, log_strips=case.get('log_strips', 0),
                           corner=case.get('corner', 1), transposed=case.get('transposed', False),
                           operator=operator, ds_offset=case.get('ds_offset', 0))
        data = text_region_segment_data(region_info(width, height, x, y, 0), flags, None, len(instances),
                                        [(-1, -1), (-1, -1)] if refinements is not None else None, encoder.finish())
        segments += full_segment(number, 6, data, referred=[0])
        page.compose(render_text(width, height, instances, glyphs, operator, 0, refinements), x, y, 0)
        number += 1
    segments += full_segment(number, 49, b'')
    return segments, globals_, page


def huffman_symbol_dictionary(rng, glyphs, mmr):
    """A Huffman dictionary without refinement: tables B.4 and B.2, the
    collective bitmaps stored (BMSIZE 0) or MMR coded."""
    writer = BitWriter()
    order = sorted(range(len(glyphs)), key=lambda i: (glyphs[i].height, glyphs[i].width))
    ordered = [glyphs[i] for i in order]
    height, index = 0, 0
    while index < len(ordered):
        class_height = ordered[index].height
        huffman_encode(writer, STANDARD_TABLES[4], class_height - height)
        height = class_height
        width, members = 0, []
        while index < len(ordered) and ordered[index].height == class_height:
            huffman_encode(writer, STANDARD_TABLES[2], ordered[index].width - width)
            width = ordered[index].width
            members.append(ordered[index])
            index += 1
        huffman_encode(writer, STANDARD_TABLES[2], None)
        collective = Bitmap(sum(m.width for m in members), class_height)
        place = 0
        for member in members:
            collective.compose(member, place, 0, 4)
            place += member.width
        if mmr:
            coded = encode_mmr(collective)
            huffman_encode(writer, STANDARD_TABLES[1], len(coded))
        else:
            coded = collective.packed()
            huffman_encode(writer, STANDARD_TABLES[1], 0)
        writer.align()
        for byte in coded:
            writer.write_value(byte, 8)
    huffman_encode(writer, STANDARD_TABLES[1], 0)
    huffman_encode(writer, STANDARD_TABLES[1], len(glyphs))
    data = (1).to_bytes(2, 'big') + len(glyphs).to_bytes(4, 'big') + len(glyphs).to_bytes(4, 'big')
    return data + writer.data(), ordered


HUFFMAN_REFINEMENT_TEMPLATE = 1


def sample_text_huffman(rng, only=None):
    """Huffman dictionaries (stored and MMR collective bitmaps), Huffman
    text regions with standard tables, custom code tables and refinement."""
    first, first_symbols = huffman_symbol_dictionary(rng, make_glyphs(rng, 20), False)
    second, second_symbols = huffman_symbol_dictionary(rng, make_glyphs(rng, 16, (6, 10)), True)
    symbols = first_symbols + second_symbols
    page = Bitmap(220, 160)
    segments = full_segment(0, 48, page_info(220, 160))
    segments += full_segment(1, 0, first)
    segments += full_segment(2, 0, second)
    fs_data, fs_table = custom_table([(2, 10), (2, 10)], -1024, 1024, False, 2, 3, 0)
    ds_data, ds_table = custom_table([(2, 6), (1, 6)], -64, 64, True, 4, 4, 3)
    segments += full_segment(3, 53, fs_data)
    segments += full_segment(4, 53, ds_data)
    number = 5
    id_writer, codes = symbol_code_table(len(symbols))
    cases = [
        (dict(fs=6, ds=8, dt=11), 0, None),
        (dict(fs=7, ds=9, dt=12), 0x01 | (0x01 << 2) | (0x01 << 4), None),
        (dict(fs=6, ds=10, dt=13), (0x02 << 2) | (0x02 << 4), None),
        ('custom', 0x03 | (0x03 << 2), [3, 4]),
        ('refine', (0x01 << 6) | (0x01 << 8) | (0x01 << 10) | (0x01 << 12), None),
    ]
    for case, (tables, huffman_flags, custom) in enumerate(cases):
        if only is not None and case not in only:
            continue
        width, height = rng.randrange(80, 160), rng.randrange(40, 100)
        x, y = rng.randrange(0, 220 - width), rng.randrange(0, 160 - height)
        instances = scatter(rng, symbols, width, height, 25, top=0)
        refinements = None
        if tables == 'custom':
            huffman = {'fs': fs_table, 'ds': ds_table, 'dt': STANDARD_TABLES[11]}
        elif tables == 'refine':
            huffman = {'fs': STANDARD_TABLES[6], 'ds': STANDARD_TABLES[8], 'dt': STANDARD_TABLES[11],
                       'rdw': STANDARD_TABLES[15], 'rdh': STANDARD_TABLES[15], 'rdx': STANDARD_TABLES[15],
                       'rdy': STANDARD_TABLES[15], 'rsize': STANDARD_TABLES[1]}
            refinements = {}
            for index in range(0, len(instances), 2):
                rdw, rdh = rng.randrange(-1, 3), rng.randrange(-1, 3)
                refinements[index] = (refine_bitmap(rng, symbols[instances[index][0]], rdw, rdh), rdw, rdh,
                                      rng.randrange(-1, 2), rng.randrange(-1, 2))
        else:
            huffman = {name: STANDARD_TABLES[table] for name, table in tables.items()}
        huffman['ids'] = codes
        template = HUFFMAN_REFINEMENT_TEMPLATE
        coded = text_region_stream(instances, symbols, 1, False, 0, 0, huffman, refinements,
                                   refinement_template=template)
        flags = text_flags(huffman=True, refine=refinements is not None, corner=1, refinement_template=template)
        data = text_region_segment_data(region_info(width, height, x, y, 0), flags, huffman_flags, len(instances),
                                        [(-1, -1), (-1, -1)] if refinements is not None and template == 0 else None,
                                        id_writer.data() + coded)
        segments += full_segment(number, 6, data, referred=[1, 2] + (custom or []))
        page.compose(render_text(width, height, instances, symbols, 0, 0, refinements), x, y, 0)
        number += 1
    segments += full_segment(number, 49, b'')
    return segments, b'', page


def sample_aggregate(rng, retain):
    """A dictionary of symbols refined from those of another, drawn by a
    text region; with retain, a third dictionary goes on with the generic
    statistics the first retains (else starts afresh)."""
    base = make_glyphs(rng, 12, (8, 11))
    retained = Contexts()
    first = symbol_dictionary_arithmetic(base, template=1, at=[(3, -1)], retain_flags=0x200 if retain else 0,
                                         generic_contexts=retained)
    refine_from = []
    derived = []
    for index in range(10):
        source = rng.randrange(len(base))
        dx, dy = rng.randrange(-1, 2), rng.randrange(-1, 2)
        derived.append(refine_bitmap(rng, base[source]))
        refine_from.append((source, dx, dy))
    order = sorted(range(len(derived)), key=lambda i: derived[i].height)
    derived = [derived[i] for i in order]
    refine_from = [refine_from[i] for i in order]
    export = [False] * len(base) + [True] * len(derived)
    second = symbol_dictionary_arithmetic(derived, export=export, refine_from=refine_from, input_symbols=base)
    more = make_glyphs(rng, 6, (9,))
    third = symbol_dictionary_arithmetic(more, template=1, at=[(3, -1)], retain_flags=0x100 if retain else 0,
                                         generic_contexts=retained if retain else None,
                                         input_symbols=base, export=[False] * len(base) + [True] * len(more))
    symbols = derived + more
    page = Bitmap(150, 100)
    segments = full_segment(0, 48, page_info(150, 100))
    segments += full_segment(1, 0, first)
    segments += full_segment(2, 0, second, referred=[1])
    segments += full_segment(3, 0, third, referred=[1])
    instances = scatter(rng, symbols, 120, 70, 24)
    encoder = MqEncoder()
    text_region_stream(instances, symbols, 1, False, 0, 0, None, None, encoder)
    region = render_text(120, 70, instances, symbols)
    data = text_region_segment_data(region_info(120, 70, 15, 20, 0), text_flags(corner=1), None, len(instances),
                                    None, encoder.finish())
    segments += full_segment(4, 6, data, referred=[2, 3])
    page.compose(region, 15, 20, 0)
    segments += full_segment(5, 49, b'')
    return segments, b'', page


def split_segments(stream):
    """The (header, data) of each segment of an embedded stream (short
    page associations, known lengths)."""
    parts, position = [], 0
    while position < len(stream):
        start = position
        number = int.from_bytes(stream[position:position + 4], 'big')
        count = stream[position + 5] >> 5
        position += 6 + count * (1 if number <= 256 else 2 if number <= 65536 else 4) + 1
        length = int.from_bytes(stream[position:position + 4], 'big')
        position += 4
        parts.append((stream[start:position], stream[position:position + length]))
        position += length
    return parts


def sample_random_access(rng):
    """The generic sample as a file of the random-access organisation (all
    segment headers first, after the file header), ended by an end of file
    segment."""
    stream, _, page = sample_generic(rng)
    parts = split_segments(stream)
    number = len(parts)
    parts.append((segment(number, 51, b'', page=0), b''))
    data = bytes([0x97, 0x4A, 0x42, 0x32, 0x0D, 0x0A, 0x1A, 0x0A, 0x00]) + (1).to_bytes(4, 'big')
    data += b''.join(header for header, _ in parts) + b''.join(body for _, body in parts)
    return data, b'', page


def sample_halftone(rng, mmr):
    """A pattern dictionary and a halftone region: arithmetic with skipping
    and a rotated grid, or MMR."""
    pattern_width, pattern_height, levels = 4, 4, 9
    patterns = []
    for level in range(levels):
        pattern = Bitmap(pattern_width, pattern_height)
        cells = list(range(pattern_width * pattern_height))
        rng.shuffle(cells)
        for cell in cells[:level * 2]:
            pattern.rows[cell // pattern_width][cell % pattern_width] = 1
        patterns.append(pattern)
    collective = Bitmap(pattern_width * levels, pattern_height)
    for level, pattern in enumerate(patterns):
        collective.compose(pattern, level * pattern_width, 0, 4)
    if mmr:
        dictionary = bytes([1, pattern_width, pattern_height]) + (levels - 1).to_bytes(4, 'big') + encode_mmr(collective)
    else:
        encoder = MqEncoder()
        encode_generic(encoder, Contexts(), collective, 0, [(-pattern_width, 0), (-3, -1), (2, -2), (-2, -2)])
        dictionary = bytes([0, pattern_width, pattern_height]) + (levels - 1).to_bytes(4, 'big') + encoder.finish()
    width, height = 100, 70
    grid_width, grid_height = 30, 22
    if mmr:
        grid_x, grid_y, vector_x, vector_y = 0, 0, pattern_width * 256, 0
    else:
        grid_x, grid_y, vector_x, vector_y = -1000, 300, 1010, 60
    values = [[min(levels - 1, (x + y) * levels // (grid_width + grid_height) + rng.randrange(2))
               for x in range(grid_width)] for y in range(grid_height)]
    bits_per_value = (levels - 1).bit_length()
    region = Bitmap(width, height)
    skip = Bitmap(grid_width, grid_height)
    for mg in range(grid_height):
        for ng in range(grid_width):
            x = (grid_x + mg * vector_y + ng * vector_x) >> 8
            y = (grid_y + mg * vector_x - ng * vector_y) >> 8
            if x + pattern_width <= 0 or x >= width or y + pattern_height <= 0 or y >= height:
                skip.rows[mg][ng] = 1
            else:
                region.compose(patterns[values[mg][ng]], x, y, 0)
    use_skip = not mmr
    coded = b''
    encoder = MqEncoder()
    contexts = Contexts()
    previous = None
    for bit in range(bits_per_value - 1, -1, -1):
        plane = Bitmap(grid_width, grid_height)
        for y in range(grid_height):
            for x in range(grid_width):
                value = (values[y][x] >> bit) & 1
                if use_skip and skip.rows[y][x]:
                    value = 0
                plane.rows[y][x] = value
        gray = Bitmap(grid_width, grid_height)
        for y in range(grid_height):
            for x in range(grid_width):
                gray.rows[y][x] = plane.rows[y][x] ^ (previous.rows[y][x] if previous else 0)
        previous = plane
        if mmr:
            coded += encode_mmr(gray, True)
        else:
            encode_generic(encoder, contexts, gray, 0, NOMINAL_AT[0], skip=skip if use_skip else None)
    if not mmr:
        coded = encoder.finish()
    flags = (1 if mmr else 0) | (8 if use_skip else 0)
    data = region_info(width, height, 20, 15, 0) + bytes([flags])
    data += grid_width.to_bytes(4, 'big') + grid_height.to_bytes(4, 'big')
    data += grid_x.to_bytes(4, 'big', signed=True) + grid_y.to_bytes(4, 'big', signed=True)
    data += vector_x.to_bytes(2, 'big') + vector_y.to_bytes(2, 'big') + coded
    page = Bitmap(140, 100)
    segments = full_segment(0, 48, page_info(140, 100))
    segments += full_segment(1, 16, dictionary)
    segments += full_segment(2, 22, data, referred=[1])
    page.compose(region, 20, 15, 0)
    segments += full_segment(3, 49, b'')
    return segments, b'', page


SAMPLES = [
    ('generic', sample_generic),
    ('mmr', sample_mmr),
    ('striped', sample_striped),
    ('refinement', sample_refinement),
    ('intermediate', sample_intermediate),
    ('text-arithmetic', sample_text_arithmetic),
    ('text-huffman', lambda rng: sample_text_huffman(rng, (0, 1, 2, 3))),
    ('text-huffman-refine', lambda rng: sample_text_huffman(rng, (4,))),
    ('aggregate', lambda rng: sample_aggregate(rng, False)),
    ('retained', lambda rng: sample_aggregate(rng, True)),
    ('random-access', sample_random_access),
    ('halftone', lambda rng: sample_halftone(rng, False)),
    ('halftone-mmr', lambda rng: sample_halftone(rng, True)),
]


# Streams jbig2dec 0.20 does not decode as T.88 says: intermediate regions
# (not implemented), refinements of the page away from its top left corner,
# refined symbol instances in Huffman text regions (its result differs from
# the standard's procedure, 6.4.11, which this encoder and libpdf follow),
# retained symbol dictionary statistics (not implemented).
UNCHECKED = ('intermediate', 'text-huffman-refine', 'retained')


def jbig2dec_page(data, globals_):
    with tempfile.TemporaryDirectory() as folder:
        data_name = os.path.join(folder, 'page.jb2')
        open(data_name, 'wb').write(data)
        output = os.path.join(folder, 'out.pbm')
        if globals_:
            globals_name = os.path.join(folder, 'globals.jb2')
            open(globals_name, 'wb').write(globals_)
            command = ['jbig2dec', '-q', '-t', 'pbm', '-o', output, globals_name, data_name]
        elif data.startswith(b'\x97JB2'):
            command = ['jbig2dec', '-q', '-t', 'pbm', '-o', output, data_name]
        else:
            command = ['jbig2dec', '-q', '-e', '-t', 'pbm', '-o', output, data_name]
        subprocess.run(command, check=True)
        content = open(output, 'rb').read()
    match = re.match(rb'P4\s+(\d+)\s+(\d+)\s', content)
    return int(match.group(1)), int(match.group(2)), content[match.end():]


def main():
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    lines = []
    failures = 0
    for name, maker in SAMPLES:
        rng = random.Random(name)
        data, globals_, page = maker(rng)
        open(os.path.join(folder, name + '.jb2'), 'wb').write(data)
        globals_name = '-'
        if globals_:
            globals_name = name + '.globals'
            open(os.path.join(folder, globals_name), 'wb').write(globals_)
        expected = page.packed()
        if name in UNCHECKED:
            verdict = 'not checked'
        else:
            width, height, decoded = jbig2dec_page(data, globals_)
            agrees = (width, height, decoded) == (page.width, page.height, expected)
            verdict = 'agrees' if agrees else 'DISAGREES'
            if not agrees:
                failures += 1
        print('%-16s %4d x %-4d %6d bytes  jbig2dec %s' % (name, page.width, page.height, len(data), verdict))
        lines.append('%s %s %d %d %08x' % (name + '.jb2', globals_name, page.width, page.height, fnv1a(expected)))
    with open(os.path.join(folder, 'expected.txt'), 'w') as out:
        out.write('# stream globals width height fnv1a-of-packed-rows (made by make-jbig2-samples.py)\n')
        out.write('\n'.join(lines) + '\n')
    sys.exit(1 if failures else 0)


if __name__ == '__main__':
    main()
