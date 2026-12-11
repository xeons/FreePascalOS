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

"""Writes the shading test files of libpdf's host test (tools/PdfTest/shadings).

Each file is one 100 x 100 pt page painting one shading, either with the
sh operator inside a rectangular clip or as a shading pattern filling a
rectangle. The page dictionary carries /ShadingTest, which tells the
test what the content stream does (no content renderer is needed):

    /Mode /Sh or /Pattern
    /Matrix  the cm before sh, or the pattern's matrix (to default space)
    /Clip    the clip or filled rectangle [x0 y0 x1 y1], in whole points

The shading is /Sh0 in the page's /Shading resources (and the pattern's
/Shading for pattern fills). When pdftoppm is installed, each file's
reference rendering at 72 dpi is written next to it as NAME.ppm (binary
PPM, as pdftoppm writes it by default), which the test compares with.

    make-shading-pdfs.py OUTPUT_FOLDER
"""

import os
import shutil
import struct
import subprocess
import sys


class Writer:
    """A PDF assembled from numbered objects with a correct xref table."""

    def __init__(self):
        self.objects = {}

    def add(self, number, body):
        self.objects[number] = body

    def stream(self, number, dictionary, data):
        self.objects[number] = (dictionary + b' /Length %d >>\nstream\n' % len(data)) + data + b'\nendstream'

    def build(self):
        out = bytearray(b'%PDF-1.7\n%\xe2\xe3\xcf\xd3\n')
        offsets = {}
        for number in sorted(self.objects):
            offsets[number] = len(out)
            out += b'%d 0 obj\n' % number + self.objects[number] + b'\nendobj\n'
        size = max(self.objects) + 1
        xref_offset = len(out)
        out += b'xref\n0 %d\n0000000000 65535 f \n' % size
        for number in range(1, size):
            if number in offsets:
                out += b'%010d 00000 n \n' % offsets[number]
            else:
                out += b'0000000000 65535 f \n'
        out += b'trailer\n<< /Size %d /Root 1 0 R >>\n' % size
        out += b'startxref\n%d\n%%%%EOF\n' % xref_offset
        return bytes(out)


def numbers(values):
    return b'[' + b' '.join(format_number(value).encode() for value in values) + b']'


def format_number(value):
    if isinstance(value, bool):
        return 'true' if value else 'false'
    if isinstance(value, int):
        return str(value)
    text = ('%.5f' % value).rstrip('0').rstrip('.')
    return text if text not in ('', '-0') else '0'


def page_file(shading, mode, matrix, clip, stream_data=None, extra_objects=None):
    """A one-page file; shading is the dictionary body (bytes), a stream's
    dictionary when stream_data is given."""
    writer = Writer()
    writer.add(1, b'<< /Type /Catalog /Pages 2 0 R >>')
    writer.add(2, b'<< /Type /Pages /Kids [3 0 R] /Count 1 >>')
    x0, y0, x1, y1 = clip
    rectangle = b'%d %d %d %d re' % (x0, y0, x1 - x0, y1 - y0)
    if mode == 'Sh':
        content = b'q ' + rectangle + b' W n ' + numbers(matrix)[1:-1] + b' cm /Sh0 sh Q\n'
        resources = b'<< /Shading << /Sh0 5 0 R >> >>'
    else:
        content = b'q /Pattern cs /P0 scn ' + rectangle + b' f Q\n'
        resources = b'<< /Shading << /Sh0 5 0 R >> /Pattern << /P0 6 0 R >> >>'
        writer.add(6, b'<< /Type /Pattern /PatternType 2 /Shading 5 0 R /Matrix ' + numbers(matrix) + b' >>')
    test = b'<< /Mode /' + mode.encode() + b' /Matrix ' + numbers(matrix) + b' /Clip ' + numbers(clip) + b' >>'
    writer.add(3, b'<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources ' + resources +
               b' /Contents 4 0 R /ShadingTest ' + test + b' >>')
    writer.stream(4, b'<<', content)
    if stream_data is None:
        writer.add(5, shading)
    else:
        writer.stream(5, shading, stream_data)
    for number, body in (extra_objects or {}).items():
        if isinstance(body, tuple):
            writer.stream(number, body[0], body[1])
        else:
            writer.add(number, body)
    return writer.build()


IDENTITY = [1, 0, 0, 1, 0, 0]
WHOLE_PAGE = [0, 0, 100, 100]


def exponential(c0, c1, exponent=1):
    return (b'<< /FunctionType 2 /Domain [0 1] /C0 ' + numbers(c0) + b' /C1 ' + numbers(c1) +
            b' /N ' + format_number(exponent).encode() + b' >>')


def stitched(*functions, bounds):
    encode = [0, 1] * len(functions)
    return (b'<< /FunctionType 3 /Domain [0 1] /Functions [' + b' '.join(functions) + b'] /Bounds ' +
            numbers(bounds) + b' /Encode ' + numbers(encode) + b' >>')


def pack(fields):
    """Big-endian fields: a list of (value, bits) with byte-sized bits."""
    out = bytearray()
    for value, bits in fields:
        out += int(value).to_bytes(bits // 8, 'big')
    return bytes(out)


def coordinate(value, bits, low=0, high=100):
    return round((value - low) / (high - low) * ((1 << bits) - 1))


def component(value, bits, low=0, high=1):
    return round((value - low) / (high - low) * ((1 << bits) - 1))


def vertex(point, colour, coordinate_bits, component_bits, flag=None, decode_t=None):
    fields = []
    if flag is not None:
        fields.append((flag, 8))
    fields.append((coordinate(point[0], coordinate_bits), coordinate_bits))
    fields.append((coordinate(point[1], coordinate_bits), coordinate_bits))
    for value in colour:
        if decode_t:
            fields.append((component(value, component_bits, *decode_t), component_bits))
        else:
            fields.append((component(value, component_bits), component_bits))
    return pack(fields)


def type1_function():
    program = b'{ 2 copy add 2 div }'
    shading = (b'<< /ShadingType 1 /ColorSpace /DeviceRGB /Domain [0 1 0 1] /Matrix [80 0 0 80 10 10]'
               b' /Function 7 0 R >>')
    extra = {7: (b'<< /FunctionType 4 /Domain [0 1 0 1] /Range [0 1 0 1 0 1]', program)}
    return page_file(shading, 'Sh', IDENTITY, WHOLE_PAGE, extra_objects=extra)


def type1_sampled_pattern():
    # A 2 x 2 sampled function (bilinear) over part of its domain, rotated
    # by the matrix, as a pattern with a background.
    samples = bytes([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0])
    shading = (b'<< /ShadingType 1 /ColorSpace /DeviceRGB /Domain [0 2 0 1] /Matrix [20 20 -40 40 50 10]'
               b' /Background [0.2 0.3 0.4] /Function 7 0 R >>')
    extra = {7: (b'<< /FunctionType 0 /Domain [0 2 0 1] /Range [0 1 0 1 0 1] /Size [2 2]'
                 b' /BitsPerSample 8', samples)}
    return page_file(shading, 'Pattern', IDENTITY, [5, 5, 95, 95], extra_objects=extra)


def type2_extend():
    shading = (b'<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [20 20 80 60] /Extend [true true] /Function ' +
               exponential([1, 0, 0], [0, 0, 1]) + b' >>')
    return page_file(shading, 'Sh', IDENTITY, [5, 5, 95, 95])


def type2_function_array_pattern():
    functions = b'[' + exponential([1], [0]) + b' ' + exponential([0], [1], 2) + b' ' + \
        exponential([0.5], [0.5]) + b']'
    shading = (b'<< /ShadingType 2 /ColorSpace /DeviceRGB /Coords [30 50 70 50] /Domain [0 1]'
               b' /Extend [false false] /Background [0.5 0.5 0.5] /Function ' + functions + b' >>')
    return page_file(shading, 'Pattern', IDENTITY, [10, 10, 90, 90])


def type2_gray_stitched_cm():
    function = stitched(exponential([0], [1]), exponential([1], [0.3]), bounds=[0.4])
    shading = (b'<< /ShadingType 2 /ColorSpace /DeviceGray /Coords [0 0 1 0] /Domain [0 1]'
               b' /Extend [true false] /Function ' + function + b' >>')
    return page_file(shading, 'Sh', [60, 30, -30, 60, 30, 20], [10, 10, 90, 90])


def type3_extend():
    shading = (b'<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords [50 50 5 50 50 40] /Extend [true true]'
               b' /Function ' + exponential([1, 1, 0], [0, 0.5, 1]) + b' >>')
    return page_file(shading, 'Sh', IDENTITY, WHOLE_PAGE)


def type3_inside():
    shading = (b'<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords [40 40 0 55 55 40] /Extend [false true]'
               b' /Function ' + exponential([1, 0, 0], [0, 1, 0]) + b' >>')
    return page_file(shading, 'Sh', IDENTITY, [5, 5, 95, 95])


def type3_shrinking():
    shading = (b'<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords [30 50 25 70 50 8] /Extend [true true]'
               b' /Function ' + exponential([0, 0, 1], [1, 0.5, 0]) + b' >>')
    return page_file(shading, 'Sh', IDENTITY, WHOLE_PAGE)


def type3_bbox_pattern():
    shading = (b'<< /ShadingType 3 /ColorSpace /DeviceRGB /Coords [40 40 10 60 50 45] /Extend [false false]'
               b' /BBox [10 10 80 70] /Background [0.9 0.8 0.1] /Function ' +
               exponential([0, 0.6, 0], [0.5, 0, 0.5]) + b' >>')
    return page_file(shading, 'Pattern', [0.8, 0, 0, 0.8, 10, 10], [0, 0, 100, 100])


TYPE4_VERTICES = [
    # flag, point, colour
    (0, (10, 10), (1, 0, 0)),
    (0, (50, 15), (0, 1, 0)),
    (0, (20, 50), (0, 0, 1)),
    (1, (55, 55), (1, 1, 0)),   # with the second and third
    (2, (30, 90), (0, 1, 1)),   # with the first and third of the last
    (1, (75, 80), (1, 0, 1)),
    (0, (60, 10), (1, 1, 1)),   # a fresh triangle
    (0, (90, 20), (0, 0, 0)),
    (0, (85, 60), (0.5, 0.2, 0.8)),
]


def type4_free():
    data = b''.join(vertex(point, colour, 16, 8, flag) for flag, point, colour in TYPE4_VERTICES)
    shading = (b'<< /ShadingType 4 /ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 8'
               b' /BitsPerFlag 8 /Decode [0 100 0 100 0 1 0 1 0 1]')
    return page_file(shading, 'Sh', IDENTITY, WHOLE_PAGE, stream_data=data)


def type4_function_pattern():
    t_range = (-1, 2)
    data = b''.join(vertex(point, (sum(colour) / 3 * 3 - 1,), 16, 16, flag, t_range)
                    for flag, point, colour in TYPE4_VERTICES)
    function = stitched(exponential([1, 0, 0], [0, 1, 0]), exponential([0, 1, 0], [0, 0, 1]), bounds=[0.5])
    function = function.replace(b'/Domain [0 1]', b'/Domain [-1 2]', 1)
    shading = (b'<< /ShadingType 4 /ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 16'
               b' /BitsPerFlag 8 /Decode [0 100 0 100 -1 2] /Background [0.95 0.95 0.95] /Function ' +
               function)
    return page_file(shading, 'Pattern', [0.9, 0.1, -0.1, 0.9, 10, 0], [5, 5, 95, 95], stream_data=data)


def type5_lattice():
    rows = []
    for row in range(3):
        for column in range(4):
            x = 10 + column * 26 + (5 if row == 1 else 0)
            y = 10 + row * 38 + (6 if column == 2 else 0)
            gray = ((row * 4 + column) * 37 % 100) / 100
            rows.append(vertex((x, y), (gray,), 32, 8))
    shading = (b'<< /ShadingType 5 /ColorSpace /DeviceGray /BitsPerCoordinate 32 /BitsPerComponent 8'
               b' /VerticesPerRow 4 /Decode [0 100 0 100 0 1]')
    return page_file(shading, 'Sh', IDENTITY, WHOLE_PAGE, stream_data=b''.join(rows))


def line_points(start, finish, bend=(0, 0)):
    """The two inner control points of a cubic from start to finish."""
    one = (start[0] + (finish[0] - start[0]) / 3 + bend[0], start[1] + (finish[1] - start[1]) / 3 + bend[1])
    two = (start[0] + 2 * (finish[0] - start[0]) / 3 + bend[0],
           start[1] + 2 * (finish[1] - start[1]) / 3 + bend[1])
    return [one, two]


def boundary(corners, bends):
    """Twelve boundary points in stream order: corners p00 p03 p33 p30 and
    a bend for each edge (u=0, v=1, u=1, v=0)."""
    points = []
    for edge in range(4):
        start = corners[edge]
        finish = corners[(edge + 1) % 4]
        points.append(start)
        points.extend(line_points(start, finish, bends[edge]))
    return points


def patch_bytes(flag, points, colours, coordinate_bits=16, component_bits=8, decode_t=None):
    fields = [(flag, 8)]
    for point in points:
        fields.append((coordinate(point[0], coordinate_bits), coordinate_bits))
        fields.append((coordinate(point[1], coordinate_bits), coordinate_bits))
    for colour in colours:
        for value in colour:
            if decode_t:
                fields.append((component(value, component_bits, *decode_t), component_bits))
            else:
                fields.append((component(value, component_bits), component_bits))
    return pack(fields)


def coons_patches():
    """Four Coons patches in a square: the first given whole, each next
    continuing an edge of the one before with flags 2, 1 and 3."""
    first = boundary([(10, 50), (10, 90), (50, 90), (50, 50)], [(-4, 0), (0, 5), (6, 3), (0, 0)])
    second = boundary([(50, 90), (50, 50), (90, 50), (90, 90)], [(6, 3), (0, 0), (5, 0), (0, 4)])
    third = boundary([(50, 50), (90, 50), (90, 10), (50, 10)], [(0, 0), (4, 0), (0, -5), (-3, 0)])
    fourth = boundary([(50, 10), (50, 50), (10, 50), (10, 10)], [(-3, 0), (0, 0), (-4, 0), (0, -4)])
    # The shared edges must be the earlier patch's points exactly.
    assert second[0:4] == first[6:10]
    assert third[0:4] == second[3:7]
    assert fourth[0:4] == third[9:12] + third[0:1]
    return [
        (0, first, [(1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0)]),
        (2, second[4:], [(1, 0, 1), (0, 1, 1)]),
        (1, third[4:], [(1, 1, 1), (0, 0, 0)]),
        (3, fourth[4:], [(0.5, 0.5, 0), (0.2, 0.4, 0.9)]),
    ]


def type6_coons():
    patches = coons_patches()
    data = b''.join(patch_bytes(flag, points, colours) for flag, points, colours in patches)
    shading = (b'<< /ShadingType 6 /ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 8'
               b' /BitsPerFlag 8 /Decode [0 100 0 100 0 1 0 1 0 1]')
    return page_file(shading, 'Sh', IDENTITY, WHOLE_PAGE, stream_data=data)


def tensor_points(corners, bends, inner):
    """Sixteen points in stream order: the boundary, then p11 p12 p22 p21."""
    return boundary(corners, bends) + inner


def type7_tensor_pattern():
    first = tensor_points([(10, 10), (10, 60), (60, 60), (60, 10)], [(-5, 0), (0, 4), (0, 0), (0, -3)],
                          [(30, 20), (15, 50), (40, 45), (50, 30)])
    second_boundary = boundary([(10, 60), (60, 60), (95, 95), (20, 92)], [(0, 4), (3, 0), (0, 0), (-3, 0)])
    assert second_boundary[0:4] == first[3:7]
    second = second_boundary[4:] + [(30, 72), (50, 75), (70, 85), (35, 88)]
    t_range = (0, 1)
    data = patch_bytes(0, first, [(0,), (0.3,), (0.6,), (0.2,)], 16, 16, t_range)
    data += patch_bytes(1, second, [(1,), (0.8,)], 16, 16, t_range)
    function = stitched(exponential([0, 0, 1], [0, 1, 0]), exponential([0, 1, 0], [1, 0.3, 0]), bounds=[0.5])
    shading = (b'<< /ShadingType 7 /ColorSpace /DeviceRGB /BitsPerCoordinate 16 /BitsPerComponent 16'
               b' /BitsPerFlag 8 /Decode [0 100 0 100 0 1] /Background [1 0.9 0.9] /Function ' + function)
    return page_file(shading, 'Pattern', IDENTITY, [5, 5, 95, 95], stream_data=data)


FILES = {
    'type1-function': type1_function,
    'type1-sampled-pattern': type1_sampled_pattern,
    'type2-extend': type2_extend,
    'type2-function-array-pattern': type2_function_array_pattern,
    'type2-gray-stitched-cm': type2_gray_stitched_cm,
    'type3-extend': type3_extend,
    'type3-inside': type3_inside,
    'type3-shrinking': type3_shrinking,
    'type3-bbox-pattern': type3_bbox_pattern,
    'type4-free': type4_free,
    'type4-function-pattern': type4_function_pattern,
    'type5-lattice': type5_lattice,
    'type6-coons': type6_coons,
    'type7-tensor-pattern': type7_tensor_pattern,
}


def main():
    if len(sys.argv) != 2:
        print('usage: make-shading-pdfs.py OUTPUT_FOLDER')
        return 2
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    renderer = shutil.which('pdftoppm')
    for name, make in FILES.items():
        path = os.path.join(folder, name + '.pdf')
        with open(path, 'wb') as output:
            output.write(make())
        if renderer:
            prefix = os.path.join(folder, name)
            subprocess.run([renderer, '-r', '72', '-singlefile', path, prefix], check=True)
    return 0


if __name__ == '__main__':
    sys.exit(main())
