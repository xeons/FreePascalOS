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

"""Writes the PDF files libpdf's host test reads (tools/PdfTest/files).

Every file is made byte by byte here, so the test controls exactly what
the parser sees: classic cross-reference tables, incremental updates,
broken offsets, missing tables, streams in every filter (each stream that
the test checks carries /Expected, the bytes it must decode to), and pages
drawn with the graphics operators the renderer checks by probing pixels.

Files made by qpdf from these (object streams, xref streams, linearized,
encrypted with RC4 and AES) are written too when qpdf is installed; the
results are committed, so the test itself needs neither Python nor qpdf.

    make-test-pdfs.py OUTPUT_FOLDER
"""

import os
import shutil
import subprocess
import sys
import zlib


class Writer:
    """A PDF assembled from numbered objects with a correct xref table."""

    def __init__(self, version=b'1.7'):
        self.version = version
        self.objects = {}

    def add(self, number, body):
        self.objects[number] = body

    def stream(self, number, dictionary, data):
        self.objects[number] = (dictionary + b' /Length %d >>\nstream\n' % len(data)) + data + b'\nendstream'

    def build(self, root=1, info=None, extra_trailer=b'', broken_offsets=False, omit_xref=False):
        out = bytearray(b'%PDF-' + self.version + b'\n%\xe2\xe3\xcf\xd3\n')
        offsets = {}
        for number in sorted(self.objects):
            offsets[number] = len(out)
            out += b'%d 0 obj\n' % number + self.objects[number] + b'\nendobj\n'
        size = max(self.objects) + 1
        xref_offset = len(out)
        trailer = b'<< /Size %d /Root %d 0 R' % (size, root)
        if info:
            trailer += b' /Info %d 0 R' % info
        trailer += extra_trailer + b' >>'
        if not omit_xref:
            out += b'xref\n0 %d\n0000000000 65535 f \n' % size
            for number in range(1, size):
                offset = offsets.get(number)
                if offset is None:
                    out += b'0000000000 65535 f \n'
                else:
                    if broken_offsets:
                        offset += 7
                    out += b'%010d 00000 n \n' % offset
            out += b'trailer\n' + trailer + b'\n'
        out += b'startxref\n%d\n%%%%EOF\n' % (xref_offset if not omit_xref else 0)
        return bytes(out)


def lzw_encode(data, early_change=True):
    """LZW as PDF's LZWDecode reads it (9 to 12 bit codes, clear first)."""
    table = {bytes([value]): value for value in range(256)}
    next_code = 258
    width = 9
    bits = []

    def emit(code):
        bits.append((code, width))

    emit(256)
    current = b''
    for value in data:
        candidate = current + bytes([value])
        if candidate in table:
            current = candidate
            continue
        emit(table[current])
        if next_code < 4096:
            table[candidate] = next_code
            next_code += 1
        # The decoder adds its entry one code later, so it is one behind.
        early = 1 if early_change else 0
        decoder_next = next_code - 1
        if next_code + early >= 4096:
            emit(256)
            table = {bytes([v]): v for v in range(256)}
            next_code = 258
            width = 9
        elif decoder_next + early >= 2048:
            width = 12
        elif decoder_next + early >= 1024:
            width = 11
        elif decoder_next + early >= 512:
            width = 10
        current = bytes([value])
    if current:
        emit(table[current])
    emit(257)
    out = bytearray()
    accumulator = 0
    count = 0
    for code, code_width in bits:
        accumulator = (accumulator << code_width) | code
        count += code_width
        while count >= 8:
            count -= 8
            out.append((accumulator >> count) & 255)
    if count:
        out.append((accumulator << (8 - count)) & 255)
    return bytes(out)


def ascii85_encode(data):
    out = bytearray()
    for start in range(0, len(data), 4):
        chunk = data[start:start + 4]
        padding = 4 - len(chunk)
        value = int.from_bytes(chunk + b'\0' * padding, 'big')
        if value == 0 and padding == 0:
            out += b'z'
            continue
        digits = []
        for _ in range(5):
            digits.append(value % 85)
            value //= 85
        encoded = bytes(33 + digit for digit in reversed(digits))
        out += encoded[:5 - padding]
    return bytes(out) + b'~>'


def run_length_encode(data):
    out = bytearray()
    position = 0
    while position < len(data):
        run = 1
        while position + run < len(data) and run < 128 and data[position + run] == data[position]:
            run += 1
        if run > 1:
            out += bytes([257 - run, data[position]])
            position += run
        else:
            literal = data[position:position + 128]
            out += bytes([len(literal) - 1]) + literal
            position += len(literal)
    return bytes(out + b'\x80')


def png_predict(data, columns):
    out = bytearray()
    previous = bytes(columns)
    for start in range(0, len(data), columns):
        row = data[start:start + columns]
        filter_type = (start // columns) % 5
        encoded = bytearray()
        for index, value in enumerate(row):
            left = row[index - 1] if index else 0
            above = previous[index]
            upper_left = previous[index - 1] if index else 0
            if filter_type == 0:
                predicted = 0
            elif filter_type == 1:
                predicted = left
            elif filter_type == 2:
                predicted = above
            elif filter_type == 3:
                predicted = (left + above) // 2
            else:
                estimate = left + above - upper_left
                pa, pb, pc = abs(estimate - left), abs(estimate - above), abs(estimate - upper_left)
                predicted = left if pa <= pb and pa <= pc else (above if pb <= pc else upper_left)
            encoded.append((value - predicted) & 255)
        out += bytes([filter_type]) + encoded
        previous = row
    return bytes(out)


def pdf_string(data):
    return b'<' + data.hex().encode() + b'>'


def simple_document(pages_content, info=True, extra_page_entries=b''):
    writer = Writer()
    count = len(pages_content)
    kids = b' '.join(b'%d 0 R' % (10 + index * 2) for index in range(count))
    writer.add(1, b'<< /Type /Catalog /Pages 2 0 R >>')
    writer.add(2, b'<< /Type /Pages /Kids [%s] /Count %d /MediaBox [0 0 200 200] /Resources << >> >>' % (kids, count))
    if info:
        writer.add(3, b'<< /Title (Test Document) /Author <FEFF00C4006E006E0061> /Producer (make-test-pdfs) >>')
    for index, content in enumerate(pages_content):
        page = 10 + index * 2
        writer.add(page, b'<< /Type /Page /Parent 2 0 R /Contents %d 0 R%s >>' % (page + 1, extra_page_entries))
        writer.stream(page + 1, b'<<', content)
    return writer


def make_basic(folder):
    writer = simple_document([b'0 0 1 rg 10 10 50 50 re f', b'1 0 0 rg 100 100 50 50 re f'])
    data = writer.build(info=3)
    write(folder, 'basic.pdf', data)
    write(folder, 'broken-offsets.pdf', writer.build(info=3, broken_offsets=True))
    write(folder, 'no-xref.pdf', writer.build(info=3, omit_xref=True))
    write(folder, 'truncated.pdf', data[:len(data) * 3 // 4])
    # An incremental update replacing the second page's content.
    update = bytearray(data)
    offset = len(update)
    update += b'11 0 obj\n<< /Length 25 >>\nstream\n0 1 0 rg 0 0 200 200 re f\nendstream\nendobj\n'
    xref = len(update)
    update += b'xref\n0 1\n0000000000 65535 f \n11 1\n%010d 00000 n \n' % offset
    previous = data.rindex(b'startxref')
    previous_offset = int(data[previous + 10:].split()[0])
    update += b'trailer\n<< /Size 14 /Root 1 0 R /Info 3 0 R /Prev %d >>\nstartxref\n%d\n%%%%EOF\n' % (
        previous_offset, xref)
    write(folder, 'incremental.pdf', bytes(update))


def make_filters(folder):
    text = b'BT /F1 12 Tf 20 100 Td (Filters decode this text) Tj ET\n' * 20
    image = bytes((x * 7 + y * 3) & 255 for y in range(16) for x in range(24))
    writer = Writer()
    streams = b' '.join(b'%d 0 R' % number for number in range(10, 24))
    writer.add(1, b'<< /Type /Catalog /Pages 2 0 R /TestStreams [%s] >>' % streams)
    writer.add(2, b'<< /Type /Pages /Kids [3 0 R] /Count 1 /Resources << >> >>')
    writer.add(3, b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R >>')
    writer.stream(4, b'<<', b'0 0 0 rg 0 0 10 10 re f')
    expected = b' /Expected ' + pdf_string(text)
    writer.stream(10, b'<< /Filter /ASCIIHexDecode' + expected, text.hex().encode() + b'>')
    writer.stream(11, b'<< /Filter /ASCII85Decode' + expected, ascii85_encode(text))
    writer.stream(12, b'<< /Filter /RunLengthDecode' + expected, run_length_encode(text))
    writer.stream(13, b'<< /Filter /LZWDecode' + expected, lzw_encode(text))
    writer.stream(14, b'<< /Filter /LZWDecode /DecodeParms << /EarlyChange 0 >>' + expected,
                  lzw_encode(text, early_change=False))
    writer.stream(15, b'<< /Filter /FlateDecode' + expected, zlib.compress(text))
    writer.stream(16, b'<< /Filter [/ASCII85Decode /FlateDecode]' + expected, ascii85_encode(zlib.compress(text)))
    writer.stream(17, b'<< /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 24 >> /Expected ' +
                  pdf_string(image), zlib.compress(png_predict(image, 24)))
    writer.stream(18, b'<< /Filter [/AHx /Fl]' + expected, zlib.compress(text).hex().encode() + b'>')
    # Raw deflate without the zlib header, and zlib data cut short.
    raw = zlib.compressobj(9, zlib.DEFLATED, -15)
    writer.stream(19, b'<< /Filter /FlateDecode' + expected, raw.compress(text) + raw.flush())
    long_text = bytes(range(256)) * 64
    writer.stream(20, b'<< /Filter /LZWDecode /Expected ' + pdf_string(long_text), lzw_encode(long_text))
    tiff_rows = bytearray()
    for row in range(4):
        values = [(row * 10 + column * 5) & 255 for column in range(12)]
        previous = 0
        for value in values:
            tiff_rows.append((value - previous) & 255)
            previous = value
    tiff_expected = bytes((row * 10 + column * 5) & 255 for row in range(4) for column in range(12))
    writer.stream(21, b'<< /Filter /FlateDecode /DecodeParms << /Predictor 2 /Columns 12 >> /Expected ' +
                  pdf_string(tiff_expected), zlib.compress(bytes(tiff_rows)))
    for number, (scheme, k) in enumerate((('group4', -1), ('group3', 0)), start=22):
        encoded, expected = ccitt_sample(scheme)
        if encoded is None:
            continue
        writer.stream(number, b'<< /Filter /CCITTFaxDecode /DecodeParms << /K %d /Columns 64 /Rows 40 >> '
                      b'/Expected %s' % (k, pdf_string(expected)), encoded)
    write(folder, 'filters.pdf', writer.build())


def ccitt_sample(scheme):
    """A 64 x 40 bilevel picture coded by libtiff (through Pillow), and
    the rows PDF's CCITTFaxDecode gives for it (0 is black)."""
    try:
        import io
        from PIL import Image, ImageDraw
    except ImportError:
        return None, None
    picture = Image.new('1', (64, 40), 1)
    drawing = ImageDraw.Draw(picture)
    drawing.rectangle((5, 5, 30, 20), fill=0)
    drawing.ellipse((35, 10, 60, 38), fill=0)
    # Pillow writes bilevel TIFFs as BlackIsZero, so fax "white" runs
    # would be its zeros (black): code the inverted picture instead.
    from PIL import ImageOps
    buffer = io.BytesIO()
    ImageOps.invert(picture.convert('L')).convert('1').save(buffer, 'TIFF', compression=scheme)
    tiff = Image.open(io.BytesIO(buffer.getvalue()))
    if tiff.tag_v2.get(262) != 1:
        return None, None
    offsets, counts = tiff.tag_v2.get(273), tiff.tag_v2.get(279)
    if len(offsets) != 1:
        return None, None
    encoded = buffer.getvalue()[offsets[0]:offsets[0] + counts[0]]
    return encoded, picture.tobytes()


def make_graphics(folder):
    """Pages whose pixels the renderer test probes (200 x 200 points)."""
    pages = [
        # 1: fills, even-odd, stroke, colour spaces.
        b'1 0 0 rg 0 0 100 100 re f '
        b'0 0 1 RG 10 w 120 20 m 180 20 l S '
        b'0.5 g 0 120 m 80 120 l 80 200 l 0 200 l h 20 140 m 60 140 l 60 180 l 20 180 l h f* '
        b'0 1 0 0 k 120 120 60 60 re f',
        # 2: transform, clipping, alpha.
        b'q 1 0 0 1 100 100 cm 0 1 0 rg 0 0 50 50 re f Q '
        b'q 0 0 50 50 re W n 1 0 0 rg 0 0 200 200 re f Q '
        b'/G1 gs 0 0 1 rg 100 0 100 100 re f',
    ]
    writer = simple_document(pages, info=False, extra_page_entries=b' /Resources 5 0 R')
    writer.add(5, b'<< /ExtGState << /G1 << /ca 0.5 >> >> >>')
    write(folder, 'graphics.pdf', writer.build())


# Helvetica's widths for codes 32 to 126 (Adobe's AFM, as in every PDF
# library's standard font metrics).
HELVETICA_WIDTHS = [
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556,
    556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278,
    500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469,
    556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500,
    278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584]


def make_text(folder):
    """Text in a standard font for extraction and rendering checks."""
    pages = [
        b'BT /F1 24 Tf 20 150 Td (Hello) Tj [( W) 20 (orld)] TJ 0 -40 Td (Second line) Tj '
        b'1 0 0 1 20 60 Tm [(Gap) -2000 (here)] TJ ET',
    ]
    writer = simple_document(pages, info=False, extra_page_entries=b' /Resources 5 0 R')
    writer.add(5, b'<< /Font << /F1 6 0 R >> >>')
    widths = b' '.join(b'%d' % width for width in HELVETICA_WIDTHS)
    writer.add(6, b'<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding '
               b'/FirstChar 32 /LastChar 126 /Widths [' + widths + b'] >>')
    write(folder, 'text.pdf', writer.build())


# Lines of CJK text, each in a font with a predefined CMap and no
# program (the viewer substitutes one), and no ToUnicode: its text comes
# through the CMap (codes to CIDs) and the collection's CID to Unicode
# map, both from /lib/pdf/cmaps.
CJK_LINES = [
    ('90ms-RKSJ-H', 'Japan1', 'cp932', '\u65e5\u672c\u8a9e\u306e\u30c6\u30ad\u30b9\u30c8PDF'),
    ('UniJIS-UTF16-V', 'Japan1', 'utf-16-be', '\u7e26\u66f8\u304d\u3001\u6f22\u5b57'),
    ('UniGB-UCS2-H', 'GB1', 'utf-16-be', '\u4e2d\u6587\u6587\u672c'),
    ('B5pc-H', 'CNS1', 'big5', '\u7e41\u9ad4\u4e2d\u6587'),
    ('KSCms-UHC-H', 'Korea1', 'cp949', '\ud55c\uad6d\uc5b4 \ud14d\uc2a4\ud2b8'),
]


def make_cjk_text(folder):
    """Japanese, Chinese and Korean text through predefined CMaps."""
    content = b'BT'
    for index, (_, _, codec, text) in enumerate(CJK_LINES):
        data = text.encode(codec).hex().encode()
        content += b' /F%d 16 Tf 1 0 0 1 10 %d Tm <%s> Tj' % (index + 1, 170 - 30 * index, data)
    content += b' ET'
    writer = simple_document([content], info=False, extra_page_entries=b' /Resources 5 0 R')
    fonts = b' '.join(b'/F%d %d 0 R' % (index + 1, 20 + 3 * index) for index in range(len(CJK_LINES)))
    writer.add(5, b'<< /Font << ' + fonts + b' >> >>')
    for index, (cmap, ordering, _, _) in enumerate(CJK_LINES):
        number = 20 + 3 * index
        name = b'CJKFont%d' % index
        writer.add(number, b'<< /Type /Font /Subtype /Type0 /BaseFont /%s /Encoding /%s /DescendantFonts [%d 0 R] >>'
                   % (name, cmap.encode(), number + 1))
        writer.add(number + 1, b'<< /Type /Font /Subtype /CIDFontType0 /BaseFont /%s /CIDSystemInfo << /Registry '
                   b'(Adobe) /Ordering (%s) /Supplement 2 >> /FontDescriptor %d 0 R /DW 1000 >>'
                   % (name, ordering.encode(), number + 2))
        writer.add(number + 2, b'<< /Type /FontDescriptor /FontName /%s /Flags 6 /FontBBox [0 -120 1000 880] '
                   b'/ItalicAngle 0 /Ascent 880 /Descent -120 /CapHeight 700 /StemV 80 >>' % name)
    write(folder, 'cjk-predefined.pdf', writer.build())


def write(folder, name, data):
    with open(os.path.join(folder, name), 'wb') as handle:
        handle.write(data)


def run_qpdf(folder, source, target, *arguments):
    qpdf = shutil.which('qpdf')
    if not qpdf:
        return
    subprocess.run([qpdf, *arguments, os.path.join(folder, source), os.path.join(folder, target)], check=False,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    make_basic(folder)
    make_filters(folder)
    make_graphics(folder)
    make_text(folder)
    make_cjk_text(folder)
    run_qpdf(folder, 'basic.pdf', 'object-streams.pdf', '--object-streams=generate', '--deterministic-id')
    run_qpdf(folder, 'basic.pdf', 'linearized.pdf', '--linearize', '--deterministic-id')
    for name, bits, extra in (('rc4-40', '40', []), ('rc4-128', '128', ['--use-aes=n']),
                              ('aes-128', '128', ['--use-aes=y']), ('aes-256', '256', [])):
        run_qpdf(folder, 'basic.pdf', 'encrypted-%s.pdf' % name, '--allow-weak-crypto', '--static-id', '--encrypt',
                 'user', 'owner', bits, *extra, '--')
    run_qpdf(folder, 'basic.pdf', 'encrypted-empty-user.pdf', '--static-id', '--encrypt', '', 'owner', '256', '--')
    run_qpdf(folder, 'filters.pdf', 'encrypted-filters.pdf', '--static-id', '--encrypt', '', 'owner', '128',
             '--use-aes=y', '--')


if __name__ == '__main__':
    main()
