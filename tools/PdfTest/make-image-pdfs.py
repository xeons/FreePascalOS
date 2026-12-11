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

"""Writes the image test file libpdf's host test reads (tools/PdfTest/images).

images.pdf has one page per test image: the image XObject /Im0 drawn
through a matrix (most at one image pixel to one point, so at 72 dpi
every pixel can be compared exactly; a few rotated and scaled), stencils
in blue. manifest.txt lists, a line a page, the image's name, its object
number and the matrix (a b c d e f, user space) it is drawn with.
NAME.ppm is pdftoppm's rendering (-r 72) of the page, when pdftoppm is
installed; the results are committed, so the test needs neither Python
nor poppler.

The samples follow formulas the test repeats (see PdfTest.Images):
  grey:  s = (x + 2 y) mod 2^b
  RGB:   (x mod 2^b, y mod 2^b, (x + y) mod 2^b)
  CMYK:  (x mod 2^b, y mod 2^b, (x y) mod 2^b, (x + y) div 4 mod 2^b)
Encoded images (DCT, JPX, CCITT) are made with Pillow from pictures of
flat blocks, so their colours are known within the codec's error.

    make-image-pdfs.py OUTPUT_FOLDER
"""

import io
import math
import os
import shutil
import subprocess
import sys
import zlib

from PIL import Image

WIDTH = 23
HEIGHT = 13
BLUE = (0, 0, 1)


class Builder:
    def __init__(self):
        self.objects = {}
        self.next_number = 3
        self.pages = []
        self.manifest = []

    def allocate(self):
        number = self.next_number
        self.next_number += 1
        return number

    def add(self, body, number=None):
        if number is None:
            number = self.allocate()
        self.objects[number] = body
        return number

    def stream(self, dictionary, data, number=None):
        return self.add(dictionary + b' /Length %d >>\nstream\n' % len(data) + data + b'\nendstream', number)

    def page(self, name, image, width, height, matrix, page_size=None, stencil=False, content=None):
        if page_size is None:
            page_size = (width + 4, height + 4)
        if content is None:
            fill = b'0 0 1 rg ' if stencil else b''
            content = fill + b'q %s cm /Im0 Do Q' % ' '.join('%g' % v for v in matrix).encode()
        contents = self.stream(b'<<', content)
        resources = b'<< /XObject << /Im0 %d 0 R >> >>' % image if image else b'<< >>'
        page = self.add(b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources %s /Contents %d 0 R >>'
                        % (page_size[0], page_size[1], resources, contents))
        self.pages.append(page)
        self.manifest.append('%s %d %s' % (name, image, ' '.join('%g' % v for v in matrix)))

    def image_page(self, name, image, width, height, stencil=False):
        self.page(name, image, width, height, (width, 0, 0, height, 2, 2), stencil=stencil)

    def build(self):
        self.objects[1] = b'<< /Type /Catalog /Pages 2 0 R >>'
        self.objects[2] = b'<< /Type /Pages /Kids [%s] /Count %d >>' % (
            b' '.join(b'%d 0 R' % p for p in self.pages), len(self.pages))
        out = bytearray(b'%PDF-1.7\n%\xe2\xe3\xcf\xd3\n')
        offsets = {}
        for number in sorted(self.objects):
            offsets[number] = len(out)
            out += b'%d 0 obj\n' % number + self.objects[number] + b'\nendobj\n'
        size = max(self.objects) + 1
        xref = len(out)
        out += b'xref\n0 %d\n0000000000 65535 f \n' % size
        for number in range(1, size):
            if number in offsets:
                out += b'%010d 00000 n \n' % offsets[number]
            else:
                out += b'0000000000 65535 f \n'
        out += b'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (size, xref)
        return bytes(out)


def pack(rows, bits):
    """Rows of sample lists to bytes, each row padded to a byte."""
    out = bytearray()
    for row in rows:
        if bits == 8:
            out += bytes(row)
        elif bits == 16:
            for value in row:
                out += bytes([value >> 8, value & 255])
        else:
            accumulator = 0
            count = 0
            for value in row:
                accumulator = (accumulator << bits) | value
                count += bits
                if count == 8:
                    out.append(accumulator)
                    accumulator = 0
                    count = 0
            if count:
                out.append(accumulator << (8 - count))
    return bytes(out)


def grey_sample(x, y, bits):
    return (x + 2 * y) % (1 << bits)


def rgb_samples(x, y, bits):
    m = 1 << bits
    return [x % m, y % m, (x + y) % m]


def cmyk_samples(x, y, bits):
    m = 1 << bits
    return [x % m, y % m, (x * y) % m, ((x + y) // 4) % m]


def scaled(value, bits):
    """Spreads a small sample over the whole range so 16-bit images are not all dark."""
    if bits == 16:
        return value * 4099 % 65536
    return value


def raw_image(builder, bits, components, color_space, sample_function, extra=b'', compress=True):
    rows = []
    for y in range(HEIGHT):
        row = []
        for x in range(WIDTH):
            values = sample_function(x, y, bits)
            if not isinstance(values, list):
                values = [values]
            row += [scaled(v, bits) for v in values]
        rows.append(row)
    data = pack(rows, bits)
    filters = b''
    if compress:
        data = zlib.compress(data)
        filters = b' /Filter /FlateDecode'
    return builder.stream(b'<< /Type /XObject /Subtype /Image /Width %d /Height %d /BitsPerComponent %d '
                          b'/ColorSpace %s%s%s' % (WIDTH, HEIGHT, bits, color_space, filters, extra), data)


def blocks_picture(mode, colors, width=32, height=16):
    """A picture of four flat vertical bands (8 pixels wide each, aligned to JPEG blocks)."""
    picture = Image.new(mode, (width, height))
    for x in range(width):
        for y in range(height):
            picture.putpixel((x, y), colors[(x // 8) % len(colors)])
    return picture


def jpeg_bytes(picture, **options):
    buffer = io.BytesIO()
    picture.save(buffer, 'JPEG', quality=95, **options)
    return buffer.getvalue()


def jpx_bytes(picture):
    buffer = io.BytesIO()
    picture.save(buffer, 'JPEG2000', irreversible=False)
    return buffer.getvalue()


def ccitt_bytes(picture):
    """Group 4 data of a 1-bit picture (one strip), via a TIFF Pillow writes."""
    buffer = io.BytesIO()
    picture.save(buffer, 'TIFF', compression='group4')
    data = buffer.getvalue()
    buffer.seek(0)
    tiff = Image.open(buffer)
    offsets = tiff.tag_v2[273]
    counts = tiff.tag_v2[279]
    photometric = tiff.tag_v2[262]
    strips = b''.join(data[o:o + c] for o, c in zip(offsets, counts))
    return strips, photometric


def add_raw_images(builder):
    for bits in (1, 2, 4, 8, 16):
        number = raw_image(builder, bits, 1, b'/DeviceGray', grey_sample, compress=bits != 4)
        builder.image_page('grey%d' % bits, number, WIDTH, HEIGHT)
    for bits in (1, 2, 4, 8, 16):
        number = raw_image(builder, bits, 3, b'/DeviceRGB', rgb_samples)
        builder.image_page('rgb%d' % bits, number, WIDTH, HEIGHT)
    for bits in (1, 2, 4, 8, 16):
        number = raw_image(builder, bits, 4, b'/DeviceCMYK', cmyk_samples)
        builder.image_page('cmyk%d' % bits, number, WIDTH, HEIGHT)
    # Indexed, 2-bit, four colours; the index follows the grey formula.
    palette = b'<FF0000 00FF00 0000FF FFFF00>'
    number = raw_image(builder, 2, 1, b'[/Indexed /DeviceRGB 3 %s]' % palette, grey_sample)
    builder.image_page('indexed2', number, WIDTH, HEIGHT)
    # Indexed 8-bit over DeviceGray, with the index range reversed by /Decode.
    number = raw_image(builder, 8, 1, b'[/Indexed /DeviceGray 255 <%s>]' % bytes(range(256)).hex().encode(),
                       grey_sample, extra=b' /Decode [255 0]')
    builder.image_page('indexed8-decode', number, WIDTH, HEIGHT)
    number = raw_image(builder, 8, 1, b'/DeviceGray', grey_sample, extra=b' /Decode [1 0]')
    builder.image_page('grey8-decode', number, WIDTH, HEIGHT)
    number = raw_image(builder, 8, 3, b'/DeviceRGB', rgb_samples, extra=b' /Decode [1 0 0 1 1 0]')
    builder.image_page('rgb8-decode', number, WIDTH, HEIGHT)
    # A Lab image with the default ranges.
    number = raw_image(builder, 8, 3, b'[/Lab << /WhitePoint [0.9505 1 1.089] /Range [-100 100 -100 100] >>]',
                       lambda x, y, b: [min(255, x * 11), 128, 128])
    builder.image_page('lab8', number, WIDTH, HEIGHT)
    # A Separation (tint to grey through an exponential function).
    number = raw_image(builder, 8, 1,
                       b'[/Separation /Spot /DeviceRGB << /FunctionType 2 /Domain [0 1] /C0 [1 1 1] '
                       b'/C1 [1 0 0] /N 1 >>]', lambda x, y, b: x * 11)
    builder.image_page('separation8', number, WIDTH, HEIGHT)


def add_masks(builder):
    # Stencil: a checkerboard of 1-bit samples (sample 0 paints).
    rows = [[(x + y) % 2 for x in range(16)] for y in range(8)]
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 16 /Height 8 /ImageMask true', pack(rows, 1))
    builder.image_page('stencil', number, 16, 8, stencil=True)
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 16 /Height 8 /ImageMask true '
                            b'/Decode [1 0]', pack(rows, 1))
    builder.image_page('stencil-decode', number, 16, 8, stencil=True)
    rows = [[((x // 4) + (y // 4)) % 2 for x in range(16)] for y in range(8)]
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 16 /Height 8 /ImageMask true', pack(rows, 1))
    builder.image_page('stencil-blocks', number, 16, 8, stencil=True)
    # Colour key: grey x * 10, samples 100 to 150 masked.
    number = raw_image(builder, 8, 1, b'/DeviceGray', lambda x, y, b: x * 10, extra=b' /Mask [100 150]')
    builder.image_page('colorkey', number, WIDTH, HEIGHT)
    # Stencil mask stream at twice the image's size: image pixel (x, y)
    # covers mask pixels 2x..2x+1, 2y..2y+1; columns 0-3 fully shown,
    # 4-7 half (a checkerboard), 8-11 hidden.
    mask_rows = []
    for y in range(2 * 6):
        row = []
        for x in range(2 * 12):
            column = x // 2
            if column < 4:
                row.append(0)
            elif column < 8:
                row.append((x + y) % 2)
            else:
                row.append(1)
        mask_rows.append(row)
    mask = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 24 /Height 12 /ImageMask true',
                          pack(mask_rows, 1))
    rows = [[255, 0, 0] * 12 for y in range(6)]
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 12 /Height 6 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceRGB /Mask %d 0 R' % mask, pack(rows, 8))
    builder.image_page('stencilmask', number, 12, 6)
    # Soft mask: green image, alpha = 23 x (column).
    soft = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 12 /Height 6 /BitsPerComponent 8 '
                          b'/ColorSpace /DeviceGray', pack([[23 * x for x in range(12)] for y in range(6)], 8))
    rows = [[0, 255, 0] * 12 for y in range(6)]
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 12 /Height 6 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceRGB /SMask %d 0 R' % soft, pack(rows, 8))
    builder.image_page('smask', number, 12, 6)
    # Soft mask with /Matte white: red premultiplied against white at alpha
    # 128/255 is stored as (255, 127, 127).
    soft = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 12 /Height 6 /BitsPerComponent 8 '
                          b'/ColorSpace /DeviceGray /Matte [1 1 1]', pack([[128] * 12 for y in range(6)], 8))
    rows = [[255, 127, 127] * 12 for y in range(6)]
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 12 /Height 6 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceRGB /SMask %d 0 R' % soft, pack(rows, 8))
    builder.image_page('smask-matte', number, 12, 6)
    # A soft mask of a different size (6 x 3, nearest-neighbour doubled).
    soft = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 6 /Height 3 /BitsPerComponent 8 '
                          b'/ColorSpace /DeviceGray', pack([[255, 0] * 3 for y in range(3)], 8))
    rows = [[0, 0, 255] * 12 for y in range(6)]
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 12 /Height 6 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceRGB /SMask %d 0 R' % soft, pack(rows, 8))
    builder.image_page('smask-small', number, 12, 6)


DCT_RGB = [(255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 255)]
DCT_GREY = [0, 85, 170, 255]
DCT_CMYK = [(255, 0, 0, 0), (0, 255, 0, 0), (0, 0, 255, 0), (0, 0, 0, 128)]


def add_encoded(builder):
    data = jpeg_bytes(blocks_picture('L', DCT_GREY))
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceGray /Filter /DCTDecode', data)
    builder.image_page('dct-grey', number, 32, 16)
    data = jpeg_bytes(blocks_picture('RGB', DCT_RGB), subsampling=0)
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceRGB /Filter /DCTDecode', data)
    builder.image_page('dct-rgb', number, 32, 16)
    # Pillow writes CMYK JPEG with an Adobe segment and inverted samples.
    data = jpeg_bytes(blocks_picture('CMYK', DCT_CMYK))
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceCMYK /Filter /DCTDecode', data)
    builder.image_page('dct-cmyk', number, 32, 16)
    # The same with the /Decode array PDF writers put on Adobe's inverted CMYK.
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /BitsPerComponent 8 '
                            b'/ColorSpace /DeviceCMYK /Decode [1 0 1 0 1 0 1 0] /Filter /DCTDecode', data)
    builder.image_page('dct-cmyk-decode', number, 32, 16)
    data = jpx_bytes(blocks_picture('RGB', DCT_RGB))
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /Filter /JPXDecode', data)
    builder.image_page('jpx-rgb', number, 32, 16)
    data = jpx_bytes(blocks_picture('L', DCT_GREY))
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /ColorSpace /DeviceGray '
                            b'/Filter /JPXDecode', data)
    builder.image_page('jpx-grey', number, 32, 16)
    data = jpx_bytes(blocks_picture('RGBA', [(255, 0, 0, 255), (0, 255, 0, 128), (0, 0, 255, 0),
                                             (255, 255, 255, 255)]))
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /SMaskInData 1 '
                            b'/Filter /JPXDecode', data)
    builder.image_page('jpx-alpha', number, 32, 16)
    # CCITT group 4: a 1-bit picture of black and white bands.
    picture = blocks_picture('1', [0, 1, 0, 1], 32, 16)
    data, photometric = ccitt_bytes(picture)
    black_is_one = b'true' if photometric == 1 else b'false'
    number = builder.stream(b'<< /Type /XObject /Subtype /Image /Width 32 /Height 16 /BitsPerComponent 1 '
                            b'/ColorSpace /DeviceGray /Filter /CCITTFaxDecode /DecodeParms << /K -1 /Columns 32 '
                            b'/Rows 16 /BlackIs1 %s >>' % black_is_one, data)
    builder.image_page('ccitt', number, 32, 16)


def add_inline(builder):
    content = (b'q 8 0 0 4 2 2 cm\nBI /W 8 /H 4 /BPC 2 /CS [/I /RGB 3 <FF000000FF000000FFFFFFFF>] /F /AHx\nID\n'
               + pack([[(x + y) % 4 for x in range(8)] for y in range(4)], 2).hex().encode() + b'>\nEI\nQ')
    builder.page('inline', 0, 8, 4, (8, 0, 0, 4, 2, 2), content=content)


def add_transformed(builder):
    """Pages with the same images rotated and scaled (for the drawing checks)."""
    names = dict(line.split(' ', 2)[:2] for line in builder.manifest)
    angle = math.radians(30)
    for name, scale in (('rgb8', 3), ('smask', 4), ('stencil-blocks', 3), ('dct-rgb', 0.4)):
        number = int(names[name])
        width, height = {'rgb8': (WIDTH, HEIGHT), 'smask': (12, 6), 'stencil-blocks': (16, 8),
                         'dct-rgb': (32, 16)}[name]
        cosine = math.cos(angle) * scale
        sine = math.sin(angle) * scale
        matrix = (round(cosine * width, 4), round(sine * width, 4), round(-sine * height, 4),
                  round(cosine * height, 4), round(10 + sine * height, 4), 6)
        size = (int(abs(cosine * width) + abs(sine * height)) + 24, int(abs(sine * width) + abs(cosine * height)) + 16)
        builder.page(name + '-turned', number, width, height, matrix, page_size=size,
                     stencil=name.startswith('stencil'))


def write_ppm_references(folder, builder):
    """NAME.ppm from pdftoppm for every page; NAME-exact.ppm from pdftocairo
    for the pages drawn one image pixel to one device pixel (poppler's
    Splash backend smooths images it scales by less than 4 and widens them
    by a pixel, cairo draws them exactly)."""
    pdftoppm = shutil.which('pdftoppm')
    pdftocairo = shutil.which('pdftocairo')
    if not pdftoppm:
        print('pdftoppm not found: no reference renderings written')
        return
    document = os.path.join(folder, 'images.pdf')
    prefix = os.path.join(folder, 'reference')
    for index, line in enumerate(builder.manifest):
        name = line.split(' ')[0]
        page = str(index + 1)
        subprocess.run([pdftoppm, '-r', '72', '-f', page, '-l', page, '-singlefile', document, prefix], check=True)
        os.replace(prefix + '.ppm', os.path.join(folder, name + '.ppm'))
        if pdftocairo and not name.endswith('-turned'):
            subprocess.run([pdftocairo, '-png', '-r', '72', '-f', page, '-l', page, '-singlefile', document, prefix],
                           check=True)
            Image.open(prefix + '.png').convert('RGB').save(os.path.join(folder, name + '-exact.ppm'))
            os.remove(prefix + '.png')


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(2)
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    builder = Builder()
    add_raw_images(builder)
    add_masks(builder)
    add_encoded(builder)
    add_inline(builder)
    add_transformed(builder)
    with open(os.path.join(folder, 'images.pdf'), 'wb') as output:
        output.write(builder.build())
    with open(os.path.join(folder, 'manifest.txt'), 'w') as output:
        output.write('\n'.join(builder.manifest) + '\n')
    write_ppm_references(folder, builder)


if __name__ == '__main__':
    main()
