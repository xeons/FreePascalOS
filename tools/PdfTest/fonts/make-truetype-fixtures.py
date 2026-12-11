#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Makes the TrueType fixtures of PdfTest.TrueTypeFonts (see README):
# tiny subsets of DejaVu Sans built the way careless PDF writers build
# them (tables missing, counts wrong, Macintosh and symbol maps, every
# cmap format, a broken cmap, a collection of two faces).
#
#   python3 -I make-truetype-fixtures.py [DejaVuSans.ttf]

import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_SOURCE = os.path.join(HERE, "..", "..", "..", "userland", "data", "fonts", "dejavu-sans", "DejaVuSans.ttf")

# The source glyphs kept, in order (all simple glyphs in DejaVu Sans).
KEPT = [".notdef", "A", "B", "C", "a", "b", "o", "space"]
# The characters they show.
CHARACTERS = [None, 0x41, 0x42, 0x43, 0x61, 0x62, 0x6F, 0x20]


def read_tables(data):
    count = struct.unpack(">H", data[4:6])[0]
    tables = {}
    for index in range(count):
        tag, _, offset, length = struct.unpack(">4sIII", data[12 + 16 * index:28 + 16 * index])
        tables[tag.decode("latin-1")] = data[offset:offset + length]
    return tables


def source_glyphs(tables):
    head = tables["head"]
    long_loca = struct.unpack(">h", head[50:52])[0] == 1
    glyph_count = struct.unpack(">H", tables["maxp"][4:6])[0]
    loca = tables["loca"]
    if long_loca:
        offsets = struct.unpack(">%dI" % (glyph_count + 1), loca[:4 * (glyph_count + 1)])
    else:
        offsets = [2 * v for v in struct.unpack(">%dH" % (glyph_count + 1), loca[:2 * (glyph_count + 1)])]
    metrics_count = struct.unpack(">H", tables["hhea"][34:36])[0]
    hmtx = tables["hmtx"]

    def metrics(glyph):
        if glyph < metrics_count:
            return struct.unpack(">Hh", hmtx[4 * glyph:4 * glyph + 4])
        advance = struct.unpack(">H", hmtx[4 * (metrics_count - 1):4 * (metrics_count - 1) + 2])[0]
        position = 4 * metrics_count + 2 * (glyph - metrics_count)
        return advance, struct.unpack(">h", hmtx[position:position + 2])[0]

    cmap = unicode_map(tables["cmap"])
    names = {".notdef": 0}
    for name, code in zip(KEPT[1:], CHARACTERS[1:]):
        names[name] = cmap[code]
    result = []
    for name in KEPT:
        glyph = names[name]
        data = tables["glyf"][offsets[glyph]:offsets[glyph + 1]]
        if data:
            assert struct.unpack(">h", data[:2])[0] >= 0, name + " is composite"
        result.append((name, data, metrics(glyph)))
    return result


def unicode_map(cmap):
    count = struct.unpack(">H", cmap[2:4])[0]
    for index in range(count):
        platform, encoding, offset = struct.unpack(">HHI", cmap[4 + 8 * index:12 + 8 * index])
        if (platform, encoding) == (3, 1):
            return read_format4(cmap[offset:])
    raise SystemExit("no (3,1) cmap")


def read_format4(table):
    segments = struct.unpack(">H", table[6:8])[0] // 2
    ends = struct.unpack(">%dH" % segments, table[14:14 + 2 * segments])
    base = 16 + 2 * segments
    starts = struct.unpack(">%dH" % segments, table[base:base + 2 * segments])
    deltas = struct.unpack(">%dh" % segments, table[base + 2 * segments:base + 4 * segments])
    range_base = base + 4 * segments
    ranges = struct.unpack(">%dH" % segments, table[range_base:range_base + 2 * segments])
    result = {}
    for segment in range(segments):
        for code in range(starts[segment], ends[segment] + 1):
            if ranges[segment] == 0:
                glyph = (code + deltas[segment]) & 0xFFFF
            else:
                position = range_base + 2 * segment + ranges[segment] + 2 * (code - starts[segment])
                glyph = struct.unpack(">H", table[position:position + 2])[0]
                if glyph:
                    glyph = (glyph + deltas[segment]) & 0xFFFF
            if glyph:
                result[code] = glyph
    return result


# ------------------------------------------------------------- cmap formats

def format0(mapping):
    glyphs = bytearray(256)
    for code, glyph in mapping.items():
        glyphs[code] = glyph
    return struct.pack(">HHH", 0, 262, 0) + bytes(glyphs)


def format4(mapping, length_field=None, unsorted=False):
    segments = [(code, code, (glyph - code) & 0xFFFF) for code, glyph in sorted(mapping.items())]
    if unsorted:
        segments.reverse()
    segments.append((0xFFFF, 0xFFFF, 1))
    count = len(segments)
    body = struct.pack(">%dH" % count, *[s[1] for s in segments]) + b"\0\0"
    body += struct.pack(">%dH" % count, *[s[0] for s in segments])
    body += struct.pack(">%dH" % count, *[s[2] for s in segments])
    body += struct.pack(">%dH" % count, *([0] * count))
    length = 14 + len(body)
    if length_field is not None:
        length = length_field
    return struct.pack(">HHHHHHH", 4, length, 0, 2 * count, 0, 0, 0) + body


def format6(first, glyphs):
    return struct.pack(">HHHHH", 6, 10 + 2 * len(glyphs), 0, first, len(glyphs)) + \
        struct.pack(">%dH" % len(glyphs), *glyphs)


def format2(single, double):
    """single: byte -> glyph for one-byte codes; double: code -> glyph,
    all with the high byte 0x81."""
    keys = [0] * 256
    keys[0x81] = 8
    headers = []
    arrays = []
    # Subheader 0: the one-byte codes 0x00-0xFF (all but 0x81 use it).
    arrays.append([single.get(code, 0) for code in range(256)])
    headers.append((0, 256))
    lows = sorted(code & 0xFF for code in double)
    first = lows[0]
    arrays.append([double.get(0x8100 | low, 0) for low in range(first, lows[-1] + 1)])
    headers.append((first, len(arrays[1])))
    header_start = 6 + 512
    array_start = header_start + 8 * len(headers)
    out_headers = b""
    out_arrays = b""
    position = array_start
    for index, (first_code, count) in enumerate(headers):
        range_field = header_start + 8 * index + 6
        out_headers += struct.pack(">HHhH", first_code, count, 0, position - range_field)
        out_arrays += struct.pack(">%dH" % count, *arrays[index])
        position += 2 * count
    body = struct.pack(">256H", *keys) + out_headers + out_arrays
    return struct.pack(">HHH", 2, 6 + len(body), 0) + body


def format10(first, glyphs):
    return struct.pack(">HHIIII", 10, 0, 20 + 2 * len(glyphs), 0, first, len(glyphs)) + \
        struct.pack(">%dH" % len(glyphs), *glyphs)


def format12_or_13(format_number, groups):
    body = b"".join(struct.pack(">III", *group) for group in groups)
    return struct.pack(">HHIII", format_number, 0, 16 + len(body), 0, len(groups)) + body


def cmap_table(subtables):
    header = struct.pack(">HH", 0, len(subtables))
    offset = 4 + 8 * len(subtables)
    records = b""
    data = b""
    for platform, encoding, table in subtables:
        if table is None:
            records += struct.pack(">HHI", platform, encoding, 0x7FFFFF00)
            continue
        records += struct.pack(">HHI", platform, encoding, offset + len(data))
        data += table
    return header + records + data


# ------------------------------------------------------------- post tables

def post_format2(names):
    standard = {".notdef": 0, "space": 3, "A": 36, "B": 37, "C": 38, "a": 68, "b": 69, "o": 82}
    indices = []
    extra = []
    for name in names:
        if name in standard:
            indices.append(standard[name])
        else:
            indices.append(258 + len(extra))
            extra.append(name)
    body = struct.pack(">H%dH" % len(indices), len(indices), *indices)
    body += b"".join(bytes([len(n)]) + n.encode("latin-1") for n in extra)
    return struct.pack(">IIhhIIIII", 0x00020000, 0, -100, 50, 0, 0, 0, 0, 0) + body


def post_format25(standard_indices):
    offsets = [index - glyph for glyph, index in enumerate(standard_indices)]
    body = struct.pack(">H", len(offsets)) + struct.pack(">%db" % len(offsets), *offsets)
    return struct.pack(">IIhhIIIII", 0x00025000, 0, -100, 50, 0, 0, 0, 0, 0) + body


# ------------------------------------------------------------- the font

def build_font(tables, version=0x00010000):
    tags = sorted(tables)
    count = len(tags)
    offset = 12 + 16 * count
    directory = struct.pack(">IHHHH", version, count, 0, 0, 0)
    data = b""
    for tag in tags:
        table = tables[tag]
        directory += struct.pack(">4sIII", tag.encode("latin-1"), 0, offset + len(data), len(table))
        data += table + b"\0" * (-len(table) % 4)
    return directory + data


def glyph_tables(source, long_loca, units_head):
    glyf = b""
    offsets = []
    for _, data, _ in source:
        offsets.append(len(glyf))
        glyf += data + b"\0" * (-len(data) % 4)
    offsets.append(len(glyf))
    if long_loca:
        loca = struct.pack(">%dI" % len(offsets), *offsets)
    else:
        loca = struct.pack(">%dH" % len(offsets), *[o // 2 for o in offsets])
    head = bytearray(units_head)
    head[50:52] = struct.pack(">h", 1 if long_loca else 0)
    hmtx = b"".join(struct.pack(">Hh", *metrics) for _, _, metrics in source)
    return glyf, loca, bytes(head), hmtx


def hhea_table(source_hhea, count):
    hhea = bytearray(source_hhea)
    hhea[34:36] = struct.pack(">H", count)
    return bytes(hhea)


def maxp_table(source_maxp, count):
    maxp = bytearray(source_maxp)
    maxp[4:6] = struct.pack(">H", count)
    return bytes(maxp)


def main():
    source_path = sys.argv[1] if len(sys.argv) > 1 else DEFAULT_SOURCE
    with open(source_path, "rb") as handle:
        tables = read_tables(handle.read())
    source = source_glyphs(tables)
    count = len(source)
    glyf, loca_short, head_short, hmtx = glyph_tables(source, False, tables["head"])
    _, loca_long, head_long, _ = glyph_tables(source, True, tables["head"])

    # Minimal: head, loca, glyf, hmtx and a symbol map only; no maxp,
    # hhea, post or name. The symbol map's characters are at U+F041...
    symbol = {0xF000 + code: glyph for glyph, code in enumerate(CHARACTERS) if code}
    minimal = build_font({
        "head": head_short, "loca": loca_short, "glyf": glyf, "hmtx": hmtx,
        "cmap": cmap_table([(3, 0, format4(symbol))]),
    })

    # Macintosh: no head (units default to 1000, loca format guessed from
    # maxp), maxp counting too many glyphs, a (1,0) format 0 map and a
    # (3,1) format 6 map, post format 2 with names of its own.
    mac = {code: glyph for glyph, code in enumerate(CHARACTERS) if code}
    names = [".notdef", "A", "B", "C", "a", "b", "o.alt", "space"]
    macintosh = build_font({
        "loca": loca_long, "glyf": glyf, "hmtx": hmtx, "hhea": hhea_table(tables["hhea"], count),
        "maxp": maxp_table(tables["maxp"], 300),
        "cmap": cmap_table([(1, 0, format0(mac)), (3, 1, format6(0x41, [1, 2, 3]))]),
        "post": post_format2(names),
    }, version=0x74727565)

    # Every cmap format: (3,10) 12, (0,4) 13, (0,3) 10, (3,1) 2; post 2.5.
    formats = build_font({
        "head": head_short, "loca": loca_short, "glyf": glyf, "hmtx": hmtx,
        "hhea": hhea_table(tables["hhea"], 2), "maxp": maxp_table(tables["maxp"], count),
        "cmap": cmap_table([
            (3, 10, format12_or_13(12, [(0x1F600, 0x1F602, 1)])),
            (0, 4, format12_or_13(13, [(0x20000, 0x20010, 4)])),
            (0, 3, format10(0x10400, [5, 6])),
            (3, 1, format2({0x41: 1, 0x42: 2}, {0x8141: 3, 0x8143: 7})),
        ]),
        "post": post_format25([0, 36, 37, 38, 68, 69, 82, 3]),
    })

    # A broken cmap: a subtable past the end, then (3,1) format 4 with
    # its segments in reverse and a length of 0.
    broken = build_font({
        "head": head_short, "loca": loca_short, "glyf": glyf, "hmtx": hmtx,
        "maxp": maxp_table(tables["maxp"], count),
        "cmap": cmap_table([(3, 1, None), (3, 1, format4(mac, length_field=0, unsorted=True))]),
    })

    # A collection: the Macintosh face, then the minimal one.
    faces = [macintosh, minimal]
    header_size = 12 + 4 * len(faces)
    collection = bytearray(struct.pack(">IIIII", 0x74746366, 0x00010000, 2, 0, 0))
    position = header_size
    for index, face in enumerate(faces):
        collection[12 + 4 * index:16 + 4 * index] = struct.pack(">I", position)
        # Each face's table offsets count from the file's start.
        relocated = bytearray(face)
        table_count = struct.unpack(">H", face[4:6])[0]
        for table in range(table_count):
            entry = 12 + 16 * table
            offset = struct.unpack(">I", face[entry + 8:entry + 12])[0]
            relocated[entry + 8:entry + 12] = struct.pack(">I", offset + position)
        collection += relocated
        position += len(relocated)

    outputs = {
        "subset-minimal.ttf": minimal,
        "subset-macintosh.ttf": macintosh,
        "subset-formats.ttf": formats,
        "subset-broken-cmap.ttf": broken,
        "subset-collection.ttc": bytes(collection),
    }
    for name, data in outputs.items():
        with open(os.path.join(HERE, name), "wb") as handle:
            handle.write(data)
        print(name, len(data))


if __name__ == "__main__":
    main()
