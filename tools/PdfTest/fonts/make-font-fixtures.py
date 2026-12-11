#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Makes the font program fixtures of PdfTest.FontPrograms (see README):
# hand-made Type 1 and CFF fonts that use what the real fonts here do
# not (flex, seac, hint replacement, div, sbw, custom charsets and
# encodings, CID-keyed fonts with two font DICTs), and a subset of the
# URW Nimbus Sans Type 1 font when the host has it.
#
#   python3 make-font-fixtures.py [NimbusSans-Regular.t1]

import os
import re
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))


# ---------------------------------------------------------------- Type 1

def encrypt(data, key, prefix=b"\0\0\0\0"):
    out = bytearray()
    r = key
    for p in prefix + data:
        c = p ^ (r >> 8)
        out.append(c)
        r = ((c + r) * 52845 + 22719) & 0xFFFF
    return bytes(out)


def decrypt(data, key, skip):
    out = bytearray()
    r = key
    for c in data:
        out.append(c ^ (r >> 8))
        r = ((c + r) * 52845 + 22719) & 0xFFFF
    return bytes(out[skip:])


T1_OPS = {
    "hstem": [1], "vstem": [3], "vmoveto": [4], "rlineto": [5], "hlineto": [6],
    "vlineto": [7], "rrcurveto": [8], "closepath": [9], "callsubr": [10],
    "return": [11], "hsbw": [13], "endchar": [14], "rmoveto": [21],
    "hmoveto": [22], "vhcurveto": [30], "hvcurveto": [31],
    "dotsection": [12, 0], "vstem3": [12, 1], "hstem3": [12, 2], "seac": [12, 6],
    "sbw": [12, 7], "div": [12, 12], "callothersubr": [12, 16], "pop": [12, 17],
    "setcurrentpoint": [12, 33],
}


def type1_number(v):
    if -107 <= v <= 107:
        return bytes([v + 139])
    if 108 <= v <= 1131:
        v -= 108
        return bytes([(v >> 8) + 247, v & 255])
    if -1131 <= v <= -108:
        v = -v - 108
        return bytes([(v >> 8) + 251, v & 255])
    return bytes([255]) + struct.pack(">i", v)


def type1_charstring(text):
    out = bytearray()
    for word in text.split():
        if word in T1_OPS:
            out += bytes(T1_OPS[word])
        else:
            out += type1_number(int(word))
    return bytes(out)


T1_SUBRS = [
    "3 0 callothersubr pop pop setcurrentpoint return",
    "0 1 callothersubr return",
    "0 2 callothersubr return",
    "return",
    "0 100 hstem return",
    "5 callsubr return",
]

T1_GLYPHS = [
    (".notdef", "0 500 hsbw endchar"),
    ("A", "0 600 hsbw 0 0 rmoveto 300 700 rlineto 300 -700 rlineto closepath endchar"),
    ("acute", "250 300 hsbw 0 600 rmoveto 100 150 rlineto 50 -30 rlineto closepath endchar"),
    ("Aacute", "0 600 hsbw 250 300 100 65 194 seac"),
    ("flexglyph", "0 700 hsbw 100 0 rmoveto 0 200 rlineto 1 callsubr "
     "200 0 rmoveto 2 callsubr -150 20 rmoveto 2 callsubr 50 20 rmoveto 2 callsubr "
     "100 0 rmoveto 2 callsubr 100 0 rmoveto 2 callsubr 50 -20 rmoveto 2 callsubr "
     "50 -20 rmoveto 2 callsubr 50 500 200 0 callsubr 0 -200 rlineto closepath endchar"),
    ("hintrep", "0 400 hsbw 0 100 hstem 4 1 3 callothersubr pop callsubr "
     "50 50 rmoveto 100 hlineto 100 vlineto -100 hlineto closepath endchar"),
    ("divglyph", "0 1000 3 div hsbw 0 0 rmoveto 1000 3 div 0 rlineto 0 100 rlineto "
     "100000 1000 div 0 rlineto closepath endchar"),
    ("sbwglyph", "10 20 450 0 sbw 0 0 rmoveto 50 0 rlineto 0 50 rlineto closepath endchar"),
    ("curves", "0 500 hsbw 0 0 rmoveto 100 50 100 100 vhcurveto 100 50 -100 -100 hvcurveto "
     "closepath endchar"),
    ("deep", "0 500 hsbw 5 callsubr endchar"),
    ("broken", "0 500 hsbw rlineto endchar"),
]


def type1_font(hex_eexec, len_iv, rd, np, nd):
    clear = (
        "%!PS-AdobeFont-1.0: Handmade 001.000\n"
        "%%Title: Handmade (a test font of FreePascalOS)\n"
        "11 dict begin\n"
        "/FontType 1 def\n"
        "/FontName /Handmade def\n"
        "/PaintType 0 def\n"
        "/FontMatrix [0.001 0 0.0002 0.001 0 0] readonly def\n"
        "/Encoding 256 array\n"
        "0 1 255 {1 index exch /.notdef put} for\n"
        "dup 65 /A put\n"
        "dup 194 /acute put\n"
        "dup 197 /Aacute put\n"
        "dup 70/flexglyph put\n"
        "dup 66/hintrep put\n"
        "readonly def\n"
        "/FontBBox {0 -100 1000 900} readonly def\n"
        "currentdict end\n"
        "currentfile eexec\n"
    ).encode()
    private = bytearray()
    private += b"dup /Private 8 dict dup begin\n"
    private += ("/RD{string currentfile exch readstring pop}executeonly def\n").encode()
    private += b"/BlueValues [-10 0 700 710] def\n"
    if len_iv != 4:
        private += b"/lenIV %d def\n" % len_iv
    def protect(cs):
        if len_iv < 0:
            return cs
        return encrypt(cs, 4330, b"\0" * len_iv)
    private += b"/Subrs %d array\n" % len(T1_SUBRS)
    for index, text in enumerate(T1_SUBRS):
        cs = protect(type1_charstring(text))
        private += b"dup %d %d %s " % (index, len(cs), rd.encode()) + cs + b" " + np.encode() + b"\n"
    private += b"noaccess def\nput\ndup /CharStrings %d dict dup begin\n" % len(T1_GLYPHS)
    for name, text in T1_GLYPHS:
        cs = protect(type1_charstring(text))
        private += b"/%s %d %s " % (name.encode(), len(cs), rd.encode()) + cs + b" " + nd.encode() + b"\n"
    private += b"end\nend\nreadonly put\nnoaccess put\ndup /FontName get exch definefont pop\n"
    private += b"mark currentfile closefile\n"
    encrypted = encrypt(bytes(private), 55665, b"\x13\x37\x42\x99")
    trailer = (("0" * 64 + "\n") * 8 + "cleartomark\n").encode()
    if hex_eexec:
        hexed = encrypted.hex()
        body = "\n".join(hexed[i:i + 64] for i in range(0, len(hexed), 64)).encode() + b"\n"
        return clear + body + trailer
    return clear, encrypted, trailer


def pfb(clear, binary, trailer):
    out = bytearray()
    for kind, part in ((1, clear), (2, binary), (1, trailer)):
        out += bytes([128, kind]) + struct.pack("<I", len(part)) + part
    out += bytes([128, 3])
    return bytes(out)


def nimbus_subset(path, keep):
    data = open(path, "rb").read()
    start = data.index(b"eexec") + 5
    while data[start] in b" \r\n\t":
        start += 1
    clear = data[:start]
    private = decrypt(data[start:], 55665, 4)
    head_end = private.index(b"/CharStrings")
    head = private[:head_end]
    glyphs = []
    for match in re.finditer(rb"/([^\s/\[\]{}()<>]+) (\d+) RD ", private[head_end:]):
        begin = head_end + match.end()
        name = match.group(1).decode()
        if name in keep:
            glyphs.append((name, private[begin:begin + int(match.group(2))]))
    body = bytearray(head)
    body += b"/CharStrings %d dict dup begin\n" % len(glyphs)
    for name, cs in glyphs:
        body += b"/%s %d RD " % (name.encode(), len(cs)) + cs + b" ND\n"
    body += b"end\nend\nreadonly put\nnoaccess put\ndup /FontName get exch definefont pop\n"
    body += b"mark currentfile closefile\n"
    trailer = (("0" * 64 + "\n") * 8 + "cleartomark\n").encode()
    return clear + encrypt(bytes(body), 55665, b"\x13\x37\x42\x99") + b"\n" + trailer


# ------------------------------------------------------------------- CFF

def cff_index(items):
    if not items:
        return b"\0\0"
    data = b"".join(items)
    offsets = [1]
    for item in items:
        offsets.append(offsets[-1] + len(item))
    out = struct.pack(">HB", len(items), 4)
    for offset in offsets:
        out += struct.pack(">I", offset)
    return out + data


def dict_number(v):
    if isinstance(v, float):
        text = repr(v).replace("e-", "c").replace("e", "b")
        nibbles = []
        for ch in text:
            nibbles.append({"." : 0xA, "b": 0xB, "c": 0xC, "-": 0xE}.get(ch, None) if not ch.isdigit() else int(ch))
        nibbles.append(0xF)
        if len(nibbles) % 2:
            nibbles.append(0xF)
        return bytes([30] + [(nibbles[i] << 4) | nibbles[i + 1] for i in range(0, len(nibbles), 2)])
    return bytes([29]) + struct.pack(">i", v)


def cff_dict(entries):
    out = bytearray()
    for operator, operands in entries:
        for v in operands:
            out += dict_number(v)
        out += bytes(operator)
    return bytes(out)


T2_OPS = {
    "hstem": [1], "vstem": [3], "vmoveto": [4], "rlineto": [5], "hlineto": [6],
    "vlineto": [7], "rrcurveto": [8], "callsubr": [10], "return": [11],
    "endchar": [14], "rmoveto": [21], "hmoveto": [22], "callgsubr": [29],
    "vhcurveto": [30], "hvcurveto": [31],
}


def type2_charstring(text):
    out = bytearray()
    for word in text.split():
        if word in T2_OPS:
            out += bytes(T2_OPS[word])
        else:
            out += bytes([28]) + struct.pack(">h", int(word))
    return bytes(out)


def cff_font(top_entries_fn, strings, global_subrs, charset, encoding, charstrings, privates, extra=None):
    """Lays a CFF out; top_entries_fn(offsets) gives the Top DICT's entries."""
    header = bytes([1, 0, 4, 4])
    names = cff_index([b"Handmade"])
    string_index = cff_index([s.encode() for s in strings])
    gsubrs = cff_index([type2_charstring(s) for s in global_subrs])
    zero = {"charset": 0, "encoding": 0, "charstrings": 0, "private": (0, 0), "fdarray": 0, "fdselect": 0}
    top_size = len(cff_index([cff_dict(top_entries_fn(zero))]))
    position = len(header) + len(names) + top_size + len(string_index) + len(gsubrs)
    offsets = dict(zero)
    tail = bytearray()

    def place(key, blob):
        nonlocal position
        offsets[key] = position
        tail.extend(blob)
        position += len(blob)

    place("charset", charset)
    if encoding is not None:
        place("encoding", encoding)
    place("charstrings", cff_index([type2_charstring(s) for s in charstrings]))
    private_offsets = []
    for private_entries, local_subrs in privates:
        local = cff_index([type2_charstring(s) for s in local_subrs]) if local_subrs else b""
        size = len(cff_dict(private_entries(1 if local_subrs else 0)))
        blob = cff_dict(private_entries(size if local_subrs else 0)) + local
        private_offsets.append((size, position))
        place("private%d" % len(private_offsets), blob)
    offsets["private"] = private_offsets[0]
    if extra is not None:
        extra(offsets, private_offsets, place)
    top = cff_index([cff_dict(top_entries_fn(offsets))])
    assert len(top) == top_size
    return header + names + top + string_index + gsubrs + bytes(tail)


def handmade_cff():
    strings = ["myglyph", "square"]
    # .notdef A acute Aacute space myglyph square
    charset = bytes([1]) + struct.pack(">HB", 34, 0) + struct.pack(">HB", 125, 0) + \
        struct.pack(">HB", 171, 0) + struct.pack(">HB", 1, 0) + struct.pack(">HB", 391, 1)
    # format 1 with a supplement: A 65, acute 194, Aacute 195, space 32;
    # square also 100, A also 101.
    encoding = bytes([0x81, 3, 65, 0, 194, 1, 32, 0, 2, 100]) + struct.pack(">H", 392) + \
        bytes([101]) + struct.pack(">H", 34)
    charstrings = [
        "endchar",
        "100 0 0 rmoveto 300 700 rlineto 300 -700 rlineto endchar",
        "-200 250 600 rmoveto 100 150 rlineto 50 -30 rlineto endchar",
        "100 50 100 65 194 endchar",
        "endchar",
        "50 50 rmoveto 100 0 100 100 0 100 rrcurveto endchar",
        "200 100 100 rmoveto -107 callsubr -107 callgsubr endchar",
    ]
    def private(subrs_offset):
        entries = [([20], [300]), ([21], [500])]
        if subrs_offset:
            entries.append(([19], [subrs_offset]))
        return entries
    def top(offsets):
        return [([12, 7], [0.0005, 0, 0.0001, 0.0005, 0, 0]), ([15], [offsets["charset"]]),
                ([16], [offsets["encoding"]]), ([17], [offsets["charstrings"]]),
                ([18], list(offsets["private"]))]
    return cff_font(top, strings, ["-400 hlineto return"], charset, encoding, charstrings,
                    [(private, ["400 hlineto 400 vlineto return"])])


def handmade_cid_cff():
    strings = ["Adobe", "Identity"]
    charset = bytes([2]) + struct.pack(">HH", 100, 1) + struct.pack(">HH", 5000, 0)
    charstrings = [
        "endchar",
        "0 0 rmoveto 500 hlineto 500 vlineto -500 hlineto endchar",
        "800 10 10 rmoveto 100 100 rlineto -100 hlineto endchar",
        "0 0 rmoveto -107 callsubr endchar",
    ]
    def private0(subrs_offset):
        return [([20], [1000]), ([21], [0])]
    def private1(subrs_offset):
        entries = [([20], [500]), ([21], [0])]
        if subrs_offset:
            entries.append(([19], [subrs_offset]))
        return entries
    def extra(offsets, private_offsets, place):
        place("fdselect", bytes([3]) + struct.pack(">H", 2) + struct.pack(">HB", 0, 0) +
              struct.pack(">HB", 3, 1) + struct.pack(">H", 4))
        dicts = [cff_dict([([12, 7], [0.001, 0, 0, 0.001, 0, 0]), ([18], list(private_offsets[0]))]),
                 cff_dict([([12, 7], [0.002, 0, 0, 0.002, 0, 0]), ([18], list(private_offsets[1]))])]
        place("fdarray", cff_index(dicts))
    def top(offsets):
        return [([12, 30], [391, 392, 0]), ([12, 7], [1, 0, 0, 1, 0, 0]), ([12, 34], [5001]),
                ([15], [offsets["charset"]]), ([17], [offsets["charstrings"]]),
                ([12, 36], [offsets["fdarray"]]), ([12, 37], [offsets["fdselect"]])]
    return cff_font(top, strings, [], charset, None, charstrings,
                    [(private0, None), (private1, ["100 hlineto 100 vlineto -100 hlineto return"])], extra)


def main():
    with open(os.path.join(HERE, "handmade-type1.pfa"), "wb") as f:
        f.write(type1_font(True, 4, "RD", "NP", "ND"))
    clear, binary, trailer = type1_font(False, -1, "-|", "|", "|-")
    with open(os.path.join(HERE, "handmade-type1.pfb"), "wb") as f:
        f.write(pfb(clear, binary, trailer))
    with open(os.path.join(HERE, "handmade.cff"), "wb") as f:
        f.write(handmade_cff())
    with open(os.path.join(HERE, "handmade-cid.cff"), "wb") as f:
        f.write(handmade_cid_cff())
    if len(sys.argv) > 1:
        keep = {".notdef", "space", "A", "Aacute", "B", "O", "a", "e", "f", "g", "i", "o", "s",
                "eight", "period", "comma", "ampersand", "germandbls"}
        with open(os.path.join(HERE, "nimbus-sans-subset.t1"), "wb") as f:
            f.write(nimbus_subset(sys.argv[1], keep))


main()
