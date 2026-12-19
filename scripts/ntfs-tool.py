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

"""
Minimal NTFS tool for building test images without root or FUSE.

mkntfs makes the volume and ntfscp (both ntfs-3g) copies files into it,
but nothing in ntfs-3g makes a folder or the unusual files a reader must
cope with without mounting the volume (FUSE, not there in containers).
This helper does those on the image directly, on a volume made by mkntfs
with 4 KiB clusters:

    ntfs-tool.py populate <image> <source-directory>
        Copies a directory tree in: folders made here, files by ntfscp.
    ntfs-tool.py mkdir <image> <path> [--dos-name NAME] [--hidden]
        Makes a folder (its parent must exist), with a DOS (8.3) name
        beside its long one if asked.
    ntfs-tool.py compress <image> <path>
        Stores a file's data LZNT1 compressed (64 KiB units).
    ntfs-tool.py sparsify <image> <path> <first-cluster> <count>
        Gives clusters of a file (that hold zeros) back: holes.
    ntfs-tool.py link <image> <path> <target> [--kind symlink|junction|lx]
        Makes an empty file (or folder, junction) a link: a reparse point.
    ntfs-tool.py set-attributes <image> <path> [--hidden] [--system]
        [--readonly] [--encrypted]
        Sets file attributes (--encrypted also flags the data encrypted,
        without encrypting it).
    ntfs-tool.py volume-flags <image> <value>
        Sets the $Volume flags (1: dirty).
    ntfs-tool.py log-restart <image> [--version MAJOR.MINOR] [--unclean]
        Writes $LogFile's two restart pages as Windows leaves them (a
        client in use; --unclean: the volume not marked clean, as after a
        crash; version 2.0 is what Fast Startup leaves).
    ntfs-tool.py free-leaked <image>
        Gives back clusters marked in use that nothing uses (ntfscp -N
        leaves some when it moves streams out of a full record).
    ntfs-tool.py check <image>
        Checks what a driver wrote, as far as ntfs-3g's tools do not: the
        records and clusters in use against $MFT's and the volume's
        bitmaps (nothing lost, nothing shared), every name against its
        folder's index and back, each index tree (sorted, balanced, its
        blocks marked in use), the sizes the index entries repeat, and
        that the volume was left clean. Exits 1 on any problem.

Folders get one index entry in the parent, which must have room for it
in the leaf where it belongs (no splits: folders made here hold few
entries, and ntfscp, which splits, adds the files afterwards).
"""

import argparse
import os
import struct
import subprocess
import sys
import time

FILE_MAGIC = b"FILE"
INDEX_MAGIC = b"INDX"
END = 0xFFFFFFFF
STANDARD_INFORMATION = 0x10
ATTRIBUTE_LIST = 0x20
FILE_NAME = 0x30
SECURITY_DESCRIPTOR = 0x50
DATA = 0x80
INDEX_ROOT = 0x90
INDEX_ALLOCATION = 0xA0
BITMAP = 0xB0
REPARSE_POINT = 0xC0
I30 = "$I30".encode("utf-16-le")
ROOT = 5
FIRST_FREE_RECORD = 64

ATTRIBUTE_READ_ONLY = 0x01
ATTRIBUTE_HIDDEN = 0x02
ATTRIBUTE_SYSTEM = 0x04
ATTRIBUTE_ARCHIVE = 0x20
ATTRIBUTE_SPARSE = 0x200
ATTRIBUTE_REPARSE = 0x400
ATTRIBUTE_COMPRESSED = 0x800
ATTRIBUTE_ENCRYPTED = 0x4000
ATTRIBUTE_DIRECTORY_INDEX = 0x10000000

# As ntfs-3g's ntfs_sd_add_everyone: Administrators own it, Everyone may
# do anything.
EVERYONE_DESCRIPTOR = bytes.fromhex(
    "0100048014000000240000000000000034000000"
    "01020000000000052000000020020000"
    "01020000000000052000000020020000"
    "02001c0001000000"
    "00031400ff011f00010100000000000100000000")

NTFS_EPOCH_OFFSET = 116444736000000000


def now_ntfs():
    return int(time.time() * 10000000) + NTFS_EPOCH_OFFSET


def align8(value):
    return (value + 7) & ~7


class NtfsError(Exception):
    pass


def decode_runs(data, offset, lowest_vcn=0):
    """[(vcn, lcn or None, length)] from mapping pairs at offset."""
    runs = []
    vcn = lowest_vcn
    lcn = 0
    while offset < len(data) and data[offset] != 0:
        header = data[offset]
        length_size = header & 0x0F
        offset_size = header >> 4
        offset += 1
        length = int.from_bytes(data[offset:offset + length_size], "little", signed=True)
        offset += length_size
        if offset_size == 0:
            runs.append((vcn, None, length))
        else:
            lcn += int.from_bytes(data[offset:offset + offset_size], "little", signed=True)
            runs.append((vcn, lcn, length))
        offset += offset_size
        vcn += length
    return runs


def signed_size(value):
    size = 1
    while not -(1 << (8 * size - 1)) <= value < (1 << (8 * size - 1)):
        size += 1
    return size


def encode_runs(runs):
    out = bytearray()
    lcn = 0
    for _vcn, run_lcn, length in runs:
        length_bytes = length.to_bytes(signed_size(length), "little", signed=True)
        if run_lcn is None:
            out.append(len(length_bytes))
            out += length_bytes
        else:
            delta = run_lcn - lcn
            delta_bytes = delta.to_bytes(signed_size(delta), "little", signed=True)
            out.append(len(length_bytes) | (len(delta_bytes) << 4))
            out += length_bytes + delta_bytes
            lcn = run_lcn
    out.append(0)
    return bytes(out)


def merge_runs(runs):
    merged = []
    for vcn, lcn, length in runs:
        if merged:
            last_vcn, last_lcn, last_length = merged[-1]
            if (last_lcn is None and lcn is None) or (
                    last_lcn is not None and lcn is not None and last_lcn + last_length == lcn):
                merged[-1] = (last_vcn, last_lcn, last_length + length)
                continue
        merged.append((vcn, lcn, length))
    return merged


class Attribute:
    def __init__(self, record, offset):
        self.record = record
        self.offset = offset
        data = record
        self.type, self.length = struct.unpack_from("<II", data, offset)
        self.non_resident = data[offset + 8]
        name_length = data[offset + 9]
        name_offset = struct.unpack_from("<H", data, offset + 10)[0]
        self.flags = struct.unpack_from("<H", data, offset + 12)[0]
        self.name = bytes(data[offset + name_offset:offset + name_offset + 2 * name_length])
        if not self.non_resident:
            value_length, value_offset = struct.unpack_from("<IH", data, offset + 16)
            self.value_offset = offset + value_offset
            self.value_length = value_length

    def value(self):
        return self.record[self.value_offset:self.value_offset + self.value_length]

    def sizes(self):
        return struct.unpack_from("<QQQ", self.record, self.offset + 40)

    def runs(self):
        lowest_vcn = struct.unpack_from("<Q", self.record, self.offset + 16)[0]
        pairs_offset = struct.unpack_from("<H", self.record, self.offset + 32)[0]
        return decode_runs(self.record[:self.offset + self.length], self.offset + pairs_offset, lowest_vcn)


class Volume:
    def __init__(self, path):
        self.file = open(path, "r+b")
        boot = self.read_bytes(0, 512)
        if boot[3:11] != b"NTFS    ":
            raise NtfsError("not an NTFS volume")
        self.sector_size = struct.unpack_from("<H", boot, 11)[0]
        self.cluster_size = self.sector_size * boot[13]
        self.mft_lcn, self.mirror_lcn = struct.unpack_from("<QQ", boot, 0x30)
        records = struct.unpack_from("<b", boot, 0x40)[0]
        self.record_size = records * self.cluster_size if records > 0 else 1 << -records
        blocks = struct.unpack_from("<b", boot, 0x44)[0]
        self.index_block_size = blocks * self.cluster_size if blocks > 0 else 1 << -blocks
        self.mft_runs = [(0, self.mft_lcn, max(1, self.record_size // self.cluster_size))]
        mft = self.read_record(0)
        data = self.find(mft, DATA)
        self.mft_runs = data.runs()
        self.mft_records = data.sizes()[2] // self.record_size
        upcase = self.read_attribute(10, DATA)
        self.upcase = list(struct.unpack(f"<{len(upcase) // 2}H", upcase))

    # --- Raw access ---------------------------------------------------

    def read_bytes(self, offset, length):
        self.file.seek(offset)
        data = self.file.read(length)
        if len(data) != length:
            raise NtfsError("read past the end of the image")
        return data

    def write_bytes(self, offset, data):
        self.file.seek(offset)
        self.file.write(data)

    def run_offset(self, runs, byte_offset):
        vcn = byte_offset // self.cluster_size
        for run_vcn, lcn, length in runs:
            if run_vcn <= vcn < run_vcn + length:
                if lcn is None:
                    return None
                return (lcn + vcn - run_vcn) * self.cluster_size + byte_offset % self.cluster_size
        raise NtfsError("offset not mapped")

    def read_runs(self, runs, offset, length):
        out = bytearray()
        while length > 0:
            piece = min(length, self.cluster_size - offset % self.cluster_size)
            disk = self.run_offset(runs, offset)
            out += bytes(piece) if disk is None else self.read_bytes(disk, piece)
            offset += piece
            length -= piece
        return bytes(out)

    def write_runs(self, runs, offset, data):
        position = 0
        while position < len(data):
            piece = min(len(data) - position, self.cluster_size - offset % self.cluster_size)
            disk = self.run_offset(runs, offset)
            if disk is None:
                raise NtfsError("write into a hole")
            self.write_bytes(disk, data[position:position + piece])
            offset += piece
            position += piece

    # --- Records ------------------------------------------------------

    def remove_fixups(self, data, magic):
        if data[:4] != magic:
            raise NtfsError(f"bad {magic!r} record")
        usa_offset, usa_count = struct.unpack_from("<HH", data, 4)
        usn = data[usa_offset:usa_offset + 2]
        for index in range(1, usa_count):
            end = index * 512 - 2
            if data[end:end + 2] != usn:
                raise NtfsError("torn record")
            data[end:end + 2] = data[usa_offset + 2 * index:usa_offset + 2 * index + 2]
        return data

    def apply_fixups(self, data):
        data = bytearray(data)
        usa_offset, usa_count = struct.unpack_from("<HH", data, 4)
        usn = struct.unpack_from("<H", data, usa_offset)[0] + 1
        if usn >= 0xFFFF:
            usn = 1
        struct.pack_into("<H", data, usa_offset, usn)
        for index in range(1, usa_count):
            end = index * 512 - 2
            data[usa_offset + 2 * index:usa_offset + 2 * index + 2] = data[end:end + 2]
            struct.pack_into("<H", data, end, usn)
        return bytes(data)

    def read_record(self, number):
        data = bytearray(self.read_runs(self.mft_runs, number * self.record_size, self.record_size))
        return self.remove_fixups(data, FILE_MAGIC)

    def write_record(self, number, data):
        fixed = self.apply_fixups(data)
        self.write_runs(self.mft_runs, number * self.record_size, fixed)
        if number < 4:
            self.write_bytes(self.mirror_lcn * self.cluster_size + number * self.record_size, fixed)

    def attributes(self, record):
        offset = struct.unpack_from("<H", record, 20)[0]
        while struct.unpack_from("<I", record, offset)[0] != END:
            attribute = Attribute(record, offset)
            yield attribute
            offset += attribute.length

    def find(self, record, kind, name=b""):
        for attribute in self.attributes(record):
            if attribute.type == kind and attribute.name == name:
                return attribute
        return None

    def read_attribute(self, number, kind, name=b""):
        record = self.read_record(number)
        attribute = self.find(record, kind, name)
        if attribute is None:
            raise NtfsError(f"record {number} has no attribute {kind:#x}")
        if not attribute.non_resident:
            return bytes(attribute.value())
        return self.read_runs(attribute.runs(), 0, attribute.sizes()[1])

    def write_attribute_bytes(self, number, kind, offset, data, name=b""):
        record = self.read_record(number)
        attribute = self.find(record, kind, name)
        if attribute.non_resident:
            self.write_runs(attribute.runs(), offset, data)
        else:
            start = attribute.value_offset + offset
            record[start:start + len(data)] = data
            self.write_record(number, record)

    # --- Changing records ---------------------------------------------

    def replace_attribute(self, record, attribute, new_bytes):
        """Puts new_bytes (a whole attribute) in place of attribute."""
        in_use = struct.unpack_from("<I", record, 24)[0]
        allocated = struct.unpack_from("<I", record, 28)[0]
        new_bytes = new_bytes + bytes(align8(len(new_bytes)) - len(new_bytes))
        new_in_use = in_use - attribute.length + len(new_bytes)
        if new_in_use > allocated:
            raise NtfsError("record full")
        tail = record[attribute.offset + attribute.length:in_use]
        record[attribute.offset:new_in_use] = bytearray(new_bytes) + tail
        record[new_in_use:in_use] = bytes(max(0, in_use - new_in_use))
        del record[allocated:]
        if len(record) < allocated:
            record += bytes(allocated - len(record))
        struct.pack_into("<I", record, attribute.offset + 4, len(new_bytes))
        struct.pack_into("<I", record, 24, new_in_use)

    def insert_attribute(self, record, new_bytes):
        """Inserts a whole attribute where its type sorts."""
        kind = struct.unpack_from("<I", new_bytes, 0)[0]
        position = None
        for attribute in self.attributes(record):
            if attribute.type > kind:
                position = attribute.offset
                break
        in_use = struct.unpack_from("<I", record, 24)[0]
        if position is None:
            position = in_use - 8
        new_bytes = bytearray(new_bytes + bytes(align8(len(new_bytes)) - len(new_bytes)))
        struct.pack_into("<I", new_bytes, 4, len(new_bytes))
        instance = struct.unpack_from("<H", record, 40)[0]
        struct.pack_into("<H", new_bytes, 14, instance)
        struct.pack_into("<H", record, 40, instance + 1)
        allocated = struct.unpack_from("<I", record, 28)[0]
        if in_use + len(new_bytes) > allocated:
            raise NtfsError("record full")
        record[position:in_use + len(new_bytes)] = new_bytes + record[position:in_use]
        del record[allocated:]
        struct.pack_into("<I", record, 24, in_use + len(new_bytes))

    @staticmethod
    def resident(kind, value, name=b"", indexed=False):
        value_offset = align8(24 + len(name))
        out = bytearray(align8(value_offset + len(value)))
        struct.pack_into("<IIBBHHH", out, 0, kind, len(out), 0, len(name) // 2, 24, 0, 0)
        struct.pack_into("<IHBB", out, 16, len(value), value_offset, 1 if indexed else 0, 0)
        out[24:24 + len(name)] = name
        out[value_offset:value_offset + len(value)] = value
        return bytes(out)

    @staticmethod
    def non_resident(kind, runs, sizes, flags=0, compression_unit=0, compressed_size=None, name=b""):
        pairs = encode_runs(runs)
        header = 72 if compressed_size is not None else 64
        name_offset = header
        pairs_offset = align8(header + len(name))
        out = bytearray(align8(pairs_offset + len(pairs)))
        highest = (runs[-1][0] + runs[-1][2] - 1) if runs else 0xFFFFFFFFFFFFFFFF
        struct.pack_into("<IIBBHHH", out, 0, kind, len(out), 1, len(name) // 2, name_offset, flags, 0)
        struct.pack_into("<QQHB", out, 16, 0, highest, pairs_offset, compression_unit)
        struct.pack_into("<QQQ", out, 40, *sizes)
        if compressed_size is not None:
            struct.pack_into("<Q", out, 64, compressed_size)
        out[name_offset:name_offset + len(name)] = name
        out[pairs_offset:pairs_offset + len(pairs)] = pairs
        return bytes(out)

    # --- Bitmaps ------------------------------------------------------

    def set_bits(self, number, kind, first, count, value):
        for bit in range(first, first + count):
            byte = self.read_attribute_bytes(number, kind, bit // 8, 1)[0]
            byte = byte | (1 << (bit % 8)) if value else byte & ~(1 << (bit % 8))
            self.write_attribute_bytes(number, kind, bit // 8, bytes([byte]))

    def read_attribute_bytes(self, number, kind, offset, length):
        record = self.read_record(number)
        attribute = self.find(record, kind)
        if attribute.non_resident:
            return self.read_runs(attribute.runs(), offset, length)
        return bytes(attribute.value()[offset:offset + length])

    def free_clusters(self, lcn, count):
        self.set_bits(6, DATA, lcn, count, False)

    def allocate_clusters(self, count, near):
        """A run of count free clusters (from near on if it can), taken."""
        bitmap = self.read_attribute(6, DATA)
        total = struct.unpack_from("<Q", self.read_bytes(0, 512), 0x28)[0] * self.sector_size // self.cluster_size
        for start in list(range(near, total)) + list(range(0, near)):
            if start + count > total:
                continue
            if all(not bitmap[lcn // 8] & (1 << (lcn % 8)) for lcn in range(start, start + count)):
                self.set_bits(6, DATA, start, count, True)
                return start
        raise NtfsError("volume full")

    def grow_mft(self, records):
        """Makes the MFT records more records long (formatted, unused)."""
        mft = self.read_record(0)
        data = self.find(mft, DATA)
        allocated, size, _initialized = data.sizes()
        runs = data.runs()
        new_size = size + records * self.record_size
        if new_size > allocated:
            clusters = (new_size - allocated + self.cluster_size - 1) // self.cluster_size
            last_vcn, last_lcn, last_length = runs[-1]
            lcn = self.allocate_clusters(clusters, last_lcn + last_length)
            runs = merge_runs(runs + [(last_vcn + last_length, lcn, clusters)])
            allocated += clusters * self.cluster_size
        bitmap = self.find(mft, BITMAP)
        if (bitmap.sizes()[1] if bitmap.non_resident else bitmap.value_length) * 8 < new_size // self.record_size:
            raise NtfsError("the MFT bitmap would have to grow")
        attribute = bytearray(self.non_resident(DATA, runs, (allocated, new_size, new_size)))
        struct.pack_into("<H", attribute, 14, struct.unpack_from("<H", mft, data.offset + 14)[0])
        self.replace_attribute(mft, data, bytes(attribute))
        self.write_record(0, mft)
        self.mft_runs = runs
        usa_count = self.record_size // 512 + 1
        for number in range(size // self.record_size, new_size // self.record_size):
            record = bytearray(self.record_size)
            first_attribute = align8(0x30 + 2 * usa_count)
            struct.pack_into("<4sHHQHHHHIIQHHI", record, 0, FILE_MAGIC, 0x30, usa_count, 0, 1, 0,
                             first_attribute, 0, first_attribute + 8, self.record_size, 0, 0, 0, number)
            struct.pack_into("<I", record, first_attribute, END)
            self.write_record(number, record)
        self.mft_records = new_size // self.record_size

    def allocate_record(self):
        for attempt in range(2):
            bitmap = self.read_attribute(0, BITMAP)
            for number in range(FIRST_FREE_RECORD, min(self.mft_records, len(bitmap) * 8)):
                if not bitmap[number // 8] & (1 << (number % 8)):
                    self.set_bits(0, BITMAP, number, 1, True)
                    return number
            if attempt == 0:
                self.grow_mft(min(16, len(bitmap) * 8 - self.mft_records))
        raise NtfsError("no free MFT record")

    # --- Names and indexes --------------------------------------------

    def upcased(self, units):
        return [self.upcase[unit] if unit < len(self.upcase) else unit for unit in units]

    def collate(self, first, second):
        """ntfs-3g's full file name collation: ignoring case, then exact."""
        a, b = self.upcased(first), self.upcased(second)
        if a != b:
            return -1 if a < b else 1
        if first != second:
            return -1 if first < second else 1
        return 0

    @staticmethod
    def units(name):
        data = name.encode("utf-16-le")
        return list(struct.unpack(f"<{len(data) // 2}H", data))

    @staticmethod
    def entries(block, header_offset):
        """[(offset, length, flags, key units or None, reference, child)]"""
        entries_offset, index_length = struct.unpack_from("<II", block, header_offset)
        offset = header_offset + entries_offset
        out = []
        while True:
            reference, length, key_length, flags = struct.unpack_from("<QHHH", block, offset)
            child = struct.unpack_from("<Q", block, offset + length - 8)[0] if flags & 1 else None
            key = None
            if not flags & 2:
                name_length = block[offset + 16 + 64]
                key = list(struct.unpack_from(f"<{name_length}H", block, offset + 16 + 66))
            out.append((offset, length, flags, key, reference, child))
            if flags & 2:
                return out
            offset += length

    def read_block(self, directory, vcn):
        record = self.read_record(directory)
        allocation = self.find(record, INDEX_ALLOCATION, I30)
        unit = self.cluster_size if self.index_block_size >= self.cluster_size else 512
        data = bytearray(self.read_runs(allocation.runs(), vcn * unit, self.index_block_size))
        return self.remove_fixups(data, INDEX_MAGIC)

    def write_block(self, directory, vcn, block):
        record = self.read_record(directory)
        allocation = self.find(record, INDEX_ALLOCATION, I30)
        unit = self.cluster_size if self.index_block_size >= self.cluster_size else 512
        self.write_runs(allocation.runs(), vcn * unit, self.apply_fixups(block))

    def lookup(self, directory, name):
        """The record a name in a folder names (ignoring case), or None."""
        wanted = self.upcased(self.units(name))
        record = self.read_record(directory)
        root = self.find(record, INDEX_ROOT, I30)
        node = (record, root.value_offset + 16)
        while True:
            block, header = node
            child = None
            for _offset, _length, flags, key, reference, entry_child in self.entries(block, header):
                if key is not None and self.upcased(key) == wanted:
                    return reference & 0xFFFFFFFFFFFF
                if key is None or self.upcased(key) > wanted:
                    child = entry_child
                    break
            if child is None:
                return None
            node = (self.read_block(directory, child), 24)

    def resolve(self, path):
        number = ROOT
        for part in [part for part in path.split("/") if part]:
            found = self.lookup(number, part)
            if found is None:
                raise NtfsError(f"{path}: not found")
            number = found
        return number

    def insert_entry(self, directory, key, reference):
        """Adds an index entry for key (a $FILE_NAME value) to the leaf
        where it belongs."""
        name_length = key[64]
        units = list(struct.unpack_from(f"<{name_length}H", key, 66))
        entry = bytearray(align8(16 + len(key)))
        struct.pack_into("<QHHH", entry, 0, reference, len(entry), len(key), 0)
        entry[16:16 + len(key)] = key
        record = self.read_record(directory)
        root = self.find(record, INDEX_ROOT, I30)
        vcn = None
        block, header = record, root.value_offset + 16
        while True:
            position = None
            child = None
            for offset, _length, flags, entry_key, _reference, entry_child in self.entries(block, header):
                if entry_key is None or self.collate(units, entry_key) < 0:
                    position, child = offset, entry_child
                    break
            if child is None:
                break
            vcn = child
            block, header = self.read_block(directory, vcn), 24
        entries_offset, index_length, allocated = struct.unpack_from("<III", block, header)
        if vcn is None:
            # The root grows in its record.
            value = bytearray(root.value())
            relative = position - root.value_offset
            value[relative:relative] = entry
            struct.pack_into("<II", value, 16 + 4, index_length + len(entry), allocated + len(entry))
            flags = record[root.offset + 21]
            new_attribute = bytearray(self.resident(INDEX_ROOT, bytes(value), I30))
            struct.pack_into("<H", new_attribute, 14, struct.unpack_from("<H", record, root.offset + 14)[0])
            new_attribute[21] = flags
            self.replace_attribute(record, root, bytes(new_attribute))
            self.write_record(directory, record)
        else:
            if index_length + len(entry) > allocated:
                raise NtfsError("index block full")
            end = header + index_length
            block[position:end + len(entry)] = entry + block[position:end]
            del block[self.index_block_size:]
            struct.pack_into("<I", block, header + 4, index_length + len(entry))
            self.write_block(directory, vcn, block)

    def update_entry(self, directory, name, change):
        """Calls change(block, key_offset) on the entry of name, then writes."""
        wanted = self.upcased(self.units(name))
        record = self.read_record(directory)
        root = self.find(record, INDEX_ROOT, I30)
        vcn, block, header = None, record, root.value_offset + 16
        while True:
            child = None
            for offset, _length, flags, key, _reference, entry_child in self.entries(block, header):
                if key is not None and self.upcased(key) == wanted:
                    change(block, offset + 16)
                    if vcn is None:
                        self.write_record(directory, block)
                    else:
                        self.write_block(directory, vcn, block)
                    return
                if key is None or self.upcased(key) > wanted:
                    child = entry_child
                    break
            if child is None:
                raise NtfsError(f"{name}: no index entry")
            vcn, block, header = child, self.read_block(directory, child), 24

    # --- Files and folders --------------------------------------------

    def file_name(self, parent, name, attributes, namespace, sizes=(0, 0)):
        parent_record = self.read_record(parent)
        sequence = struct.unpack_from("<H", parent_record, 16)[0]
        encoded = name.encode("utf-16-le")
        stamp = now_ntfs()
        value = struct.pack("<QQQQQQQIIBB", parent | (sequence << 48), stamp, stamp, stamp, stamp,
                            sizes[0], sizes[1], attributes, 0, len(encoded) // 2, namespace)
        return value + encoded

    def mkdir(self, path, dos_name=None, hidden=False):
        parent_path, _, name = path.rstrip("/").rpartition("/")
        parent = self.resolve(parent_path)
        if self.lookup(parent, name) is not None:
            raise NtfsError(f"{path}: exists")
        number = self.allocate_record()
        try:
            old = self.read_record(number)
            sequence = struct.unpack_from("<H", old, 16)[0] or 1
        except NtfsError:
            sequence = 1
        attributes = ATTRIBUTE_HIDDEN if hidden else 0
        record = bytearray(self.record_size)
        usa_count = self.record_size // 512 + 1
        first_attribute = align8(0x30 + 2 * usa_count)
        struct.pack_into("<4sHHQHHHHIIQHHI", record, 0, FILE_MAGIC, 0x30, usa_count, 0, sequence, 1,
                         first_attribute, 3, first_attribute + 8, self.record_size, 0, 0, 0, number)
        struct.pack_into("<H", record, 0x30, 1)
        struct.pack_into("<I", record, first_attribute, END)
        stamp = now_ntfs()
        standard = struct.pack("<QQQQIIIIIIQQ", stamp, stamp, stamp, stamp, attributes, 0, 0, 0, 0, 0, 0, 0)
        self.insert_attribute(record, self.resident(STANDARD_INFORMATION, standard))
        long_key = self.file_name(parent, name, attributes | ATTRIBUTE_DIRECTORY_INDEX, 1)
        self.insert_attribute(record, self.resident(FILE_NAME, long_key, indexed=True))
        dos_key = None
        if dos_name:
            dos_key = self.file_name(parent, dos_name, attributes | ATTRIBUTE_DIRECTORY_INDEX, 2)
            self.insert_attribute(record, self.resident(FILE_NAME, dos_key, indexed=True))
        self.insert_attribute(record, self.resident(SECURITY_DESCRIPTOR, EVERYONE_DESCRIPTOR))
        unit = self.index_block_size // self.cluster_size if self.index_block_size >= self.cluster_size \
            else self.index_block_size // 512
        root = struct.pack("<IIIB3x", FILE_NAME, 1, self.index_block_size, unit)
        root += struct.pack("<IIII", 16, 32, 32, 0) + struct.pack("<QHHHH", 0, 16, 0, 2, 0)
        self.insert_attribute(record, self.resident(INDEX_ROOT, root, I30))
        if dos_key:
            struct.pack_into("<H", record, 18, 2)
        self.write_record(number, record)
        reference = number | (sequence << 48)
        self.insert_entry(parent, long_key, reference)
        if dos_key:
            self.insert_entry(parent, dos_key, reference)
        return number

    def locate(self, path):
        parent_path, _, name = path.rstrip("/").rpartition("/")
        parent = self.resolve(parent_path)
        number = self.lookup(parent, name)
        if number is None:
            raise NtfsError(f"{path}: not found")
        return parent, name, number

    def change_attributes(self, path, add=0, remove=0, reparse_tag=None, sizes=None):
        """Changes $STANDARD_INFORMATION's attributes and the index copy."""
        parent, name, number = self.locate(path)
        record = self.read_record(number)
        standard = self.find(record, STANDARD_INFORMATION)
        offset = standard.value_offset + 32
        value = (struct.unpack_from("<I", record, offset)[0] | add) & ~remove
        struct.pack_into("<I", record, offset, value)
        self.write_record(number, record)

        def change(block, key):
            flags = struct.unpack_from("<I", block, key + 56)[0]
            struct.pack_into("<I", block, key + 56, (flags | add) & ~remove)
            if reparse_tag is not None:
                struct.pack_into("<I", block, key + 60, reparse_tag)
            if sizes is not None:
                struct.pack_into("<QQ", block, key + 40, *sizes)
        self.update_entry(parent, name, change)

    def data_attribute(self, number):
        record = self.read_record(number)
        data = self.find(record, DATA)
        if data is None or not data.non_resident:
            raise NtfsError("the file's data must be non-resident")
        return record, data

    def compress(self, path):
        _parent, _name, number = self.locate(path)
        record, data = self.data_attribute(number)
        _allocated, size, _initialized = data.sizes()
        if self.cluster_size != 4096:
            raise NtfsError("compression needs 4 KiB clusters")
        runs = data.runs()
        clusters = []
        for _vcn, lcn, length in runs:
            if lcn is None:
                raise NtfsError("already sparse")
            clusters += range(lcn, lcn + length)
        contents = self.read_runs(runs, 0, size)
        unit_clusters = 16
        unit_bytes = unit_clusters * self.cluster_size
        new_runs = []
        used = 0
        for unit_start in range(0, size, unit_bytes):
            chunk = contents[unit_start:unit_start + unit_bytes]
            packed = lznt1_compress(chunk)
            needed = (len(packed) + self.cluster_size - 1) // self.cluster_size
            if needed >= unit_clusters:
                raise NtfsError("data does not compress")
            vcn = unit_start // self.cluster_size
            target = clusters[vcn:vcn + needed]
            if len(target) < needed or target[-1] - target[0] != needed - 1:
                raise NtfsError("data not contiguous")
            padded = packed + bytes(needed * self.cluster_size - len(packed))
            self.write_bytes(target[0] * self.cluster_size, padded)
            new_runs.append((vcn, target[0], needed))
            new_runs.append((vcn + needed, None, unit_clusters - needed))
            used += needed
            for lcn in clusters[vcn + needed:vcn + unit_clusters]:
                self.free_clusters(lcn, 1)
        units = (size + unit_bytes - 1) // unit_bytes
        attribute = self.non_resident(DATA, merge_runs(new_runs), (units * unit_bytes, size, size),
                                      flags=0x0001, compression_unit=4, compressed_size=used * self.cluster_size)
        self.replace_attribute(record, data, attribute)
        self.write_record(number, record)
        self.change_attributes(path, add=ATTRIBUTE_COMPRESSED, sizes=(used * self.cluster_size, size))

    def sparsify(self, path, first, count):
        _parent, _name, number = self.locate(path)
        record, data = self.data_attribute(number)
        sizes = data.sizes()
        new_runs = []
        for vcn, lcn, length in data.runs():
            for index in range(length):
                cluster_vcn = vcn + index
                cluster_lcn = None if lcn is None else lcn + index
                if first <= cluster_vcn < first + count and cluster_lcn is not None:
                    if any(self.read_bytes(cluster_lcn * self.cluster_size, self.cluster_size)):
                        raise NtfsError("cluster to give back is not zero")
                    self.free_clusters(cluster_lcn, 1)
                    cluster_lcn = None
                new_runs.append((cluster_vcn, cluster_lcn, 1))
        runs = merge_runs(new_runs)
        real = sum(length for _vcn, lcn, length in runs if lcn is not None)
        attribute = self.non_resident(DATA, runs, sizes, flags=0x8000, compressed_size=real * self.cluster_size)
        self.replace_attribute(record, data, attribute)
        self.write_record(number, record)
        self.change_attributes(path, add=ATTRIBUTE_SPARSE)

    def link(self, path, target, kind):
        _parent, _name, number = self.locate(path)
        record = self.read_record(number)
        if kind == "lx":
            tag = 0xA000001D
            data = struct.pack("<I", 2) + target.encode("utf-8")
        else:
            windows = target.replace("/", "\\")
            if kind == "junction" or target.startswith("/"):
                substitute = ("\\??\\C:" + windows).encode("utf-16-le")
                printed = ("C:" + windows).encode("utf-16-le")
            else:
                substitute = printed = windows.encode("utf-16-le")
            header = struct.pack("<HHHH", 0, len(substitute), len(substitute), len(printed))
            if kind == "junction":
                tag = 0xA0000003
                data = header + substitute + printed
            else:
                tag = 0xA000000C
                relative = 0 if target.startswith("/") else 1
                data = header + struct.pack("<I", relative) + substitute + printed
        value = struct.pack("<IHH", tag, len(data), 0) + data
        self.insert_attribute(record, self.resident(REPARSE_POINT, value))
        self.write_record(number, record)
        self.change_attributes(path, add=ATTRIBUTE_REPARSE, reparse_tag=tag)

    def set_volume_flags(self, value):
        record = self.read_record(3)
        information = self.find(record, 0x70)
        struct.pack_into("<H", record, information.value_offset + 10, value)
        self.write_record(3, record)

    def write_log_restart(self, major, minor, unclean):
        page_size = 4096
        usa_count = page_size // 512 + 1
        page = bytearray(page_size)
        struct.pack_into("<4sHHQIIHhh", page, 0, b"RSTR", 0x1E, usa_count, 0, page_size, page_size, 0x30,
                         minor, major)
        struct.pack_into("<H", page, 0x1E, 1)
        in_use = 0 if unclean else 0xFFFF
        flags = 0 if unclean else 2
        struct.pack_into("<QHHHH", page, 0x30, 0x1000, 1, 0xFFFF, in_use, flags)
        log = self.read_record(2)
        runs = self.find(log, DATA).runs()
        fixed = self.apply_fixups(page)
        self.write_runs(runs, 0, fixed)
        self.write_runs(runs, page_size, fixed)

    def set_attributes(self, path, hidden, system, readonly, encrypted):
        add = (ATTRIBUTE_HIDDEN if hidden else 0) | (ATTRIBUTE_SYSTEM if system else 0) | \
            (ATTRIBUTE_READ_ONLY if readonly else 0) | (ATTRIBUTE_ENCRYPTED if encrypted else 0)
        if encrypted:
            _parent, _name, number = self.locate(path)
            record = self.read_record(number)
            data = self.find(record, DATA)
            struct.pack_into("<H", record, data.offset + 12, data.flags | 0x4000)
            self.write_record(number, record)
        self.change_attributes(path, add=add)


def lznt1_compress(data):
    """LZNT1 of data: 4 KiB chunks, each compressed (or stored when that
    is not shorter), ending with a zero chunk header when shorter than the
    unit."""
    out = bytearray()
    for start in range(0, len(data), 4096):
        chunk = data[start:start + 4096]
        packed = lznt1_chunk(chunk)
        if len(packed) < len(chunk):
            out += struct.pack("<H", 0xB000 | (len(packed) + 2 - 3)) + packed
        else:
            out += struct.pack("<H", 0x3000 | (len(chunk) + 2 - 3)) + chunk
    if len(out) + 2 <= 65536:
        out += b"\0\0"
    return bytes(out)


def lznt1_chunk(chunk):
    out = bytearray()
    position = 0
    while position < len(chunk):
        flag_offset = len(out)
        out.append(0)
        flags = 0
        for bit in range(8):
            if position >= len(chunk):
                break
            # The split between offset and length bits moves with the
            # position in the chunk.
            offset_bits = 4
            while (1 << offset_bits) < position:
                offset_bits += 1
            length_bits = 16 - offset_bits
            max_length = (1 << length_bits) + 2
            max_offset = 1 << offset_bits
            best_length, best_offset = 0, 0
            for candidate in range(max(0, position - max_offset), position):
                length = 0
                while (length < max_length and position + length < len(chunk)
                       and chunk[candidate + length] == chunk[position + length]):
                    length += 1
                if length > best_length:
                    best_length, best_offset = length, position - candidate
            if best_length >= 3:
                token = ((best_offset - 1) << length_bits) | (best_length - 3)
                out += struct.pack("<H", token)
                flags |= 1 << bit
                position += best_length
            else:
                out.append(chunk[position])
                position += 1
        out[flag_offset] = flags
    return bytes(out)


class Checker:
    def __init__(self, volume):
        self.volume = volume
        self.problems = []

    def problem(self, text):
        self.problems.append(text)

    def records(self):
        """{number: record} of every record in use."""
        found = {}
        for number in range(self.volume.mft_records):
            try:
                record = self.volume.read_record(number)
            except NtfsError:
                continue
            if struct.unpack_from("<H", record, 22)[0] & 1:
                found[number] = record
        return found

    def check_record_bitmap(self, records):
        bitmap = self.volume.read_attribute(0, BITMAP)
        for number in range(24, self.volume.mft_records):
            marked = bool(bitmap[number // 8] & (1 << (number % 8))) if number // 8 < len(bitmap) else False
            if marked != (number in records):
                self.problem(f"record {number}: {'marked in use but free' if marked else 'in use but not marked'}")

    def check_clusters(self, records, repair=False):
        owner = {}
        for number, record in records.items():
            for attribute in self.volume.attributes(record):
                if not attribute.non_resident:
                    continue
                try:
                    runs = attribute.runs()
                except Exception:
                    self.problem(f"record {number}: bad run list of attribute {attribute.type:#x}")
                    continue
                for _vcn, lcn, length in runs:
                    if lcn is None:
                        continue
                    for cluster in range(lcn, lcn + length):
                        if cluster in owner and not (number == 8):
                            self.problem(f"cluster {cluster}: used by records {owner[cluster]} and {number}")
                        owner[cluster] = number
        bitmap = self.volume.read_attribute(6, DATA)
        total = struct.unpack_from("<Q", self.volume.read_bytes(0, 512), 0x28)[0] * self.volume.sector_size \
            // self.volume.cluster_size
        for cluster in range(total):
            marked = bool(bitmap[cluster // 8] & (1 << (cluster % 8)))
            used = cluster in owner and owner[cluster] != 8
            if marked and not used:
                if repair:
                    self.volume.free_clusters(cluster, 1)
                else:
                    self.problem(f"cluster {cluster}: marked in use but nothing uses it")
            elif used and not marked:
                self.problem(f"cluster {cluster}: used by record {owner[cluster]} but marked free")

    @staticmethod
    def names(record):
        found = []
        volume_attributes = Volume.attributes(None, record)
        for attribute in volume_attributes:
            if attribute.type == FILE_NAME:
                value = attribute.value()
                length = value[64]
                name = list(struct.unpack_from(f"<{length}H", value, 66))
                found.append((struct.unpack_from("<Q", value, 0)[0] & 0xFFFFFFFFFFFF, name, value[65]))
        return found

    def walk_index(self, number, record, records, entries_seen):
        volume = self.volume
        root = volume.find(record, INDEX_ROOT, I30)
        if root is None:
            self.problem(f"folder {number}: no $INDEX_ROOT")
            return
        allocation = volume.find(record, INDEX_ALLOCATION, I30)
        block_bitmap = b""
        if allocation is not None:
            block_bitmap = volume.read_attribute(number, BITMAP, I30)
        used_blocks = set()
        leaf_depths = set()
        keys = []

        def visit(block, header, depth, vcn):
            entries = volume.entries(block, header)
            has_children = bool(struct.unpack_from("<B", block, header + 12)[0] & 1)
            if vcn is not None and len(entries) == 1 and not has_children:
                self.problem(f"folder {number}: empty leaf block at VCN {vcn}")
            for _offset, _length, flags, key, reference, child in entries:
                if bool(flags & 1) != has_children:
                    self.problem(f"folder {number}: an entry's child flag disagrees with its node's")
                if child is not None:
                    if child in used_blocks:
                        self.problem(f"folder {number}: block VCN {child} reached twice")
                        return
                    used_blocks.add(child)
                    try:
                        child_block = volume.read_block(number, child)
                    except NtfsError as error:
                        self.problem(f"folder {number}: block VCN {child}: {error}")
                        continue
                    if struct.unpack_from("<Q", child_block, 16)[0] != child:
                        self.problem(f"folder {number}: block at VCN {child} says it is elsewhere")
                    visit(child_block, 24, depth + 1, child)
                if key is not None:
                    keys.append(key)
                    entries_seen.append((number, key, reference, block, _offset))
            if not has_children:
                leaf_depths.add(depth)

        visit(record, root.value_offset + 16, 0, None)
        if len(leaf_depths) > 1:
            self.problem(f"folder {number}: leaves at depths {sorted(leaf_depths)}")
        for first, second in zip(keys, keys[1:]):
            if volume.collate(first, second) >= 0:
                self.problem(f"folder {number}: index out of order at {self.text(first)} / {self.text(second)}")
        if allocation is not None:
            unit = volume.cluster_size if volume.index_block_size >= volume.cluster_size else 512
            per_block = volume.index_block_size // unit
            for block in range(len(block_bitmap) * 8):
                marked = bool(block_bitmap[block // 8] & (1 << (block % 8)))
                if marked != (block * per_block in used_blocks):
                    self.problem(f"folder {number}: index block {block} "
                                 f"{'marked in use but unused' if marked else 'used but not marked'}")

    @staticmethod
    def text(units):
        return struct.pack(f"<{len(units)}H", *units).decode("utf-16-le", "replace")

    def check_names(self, records):
        entries = []
        for number, record in records.items():
            flags = struct.unpack_from("<H", record, 22)[0]
            base = struct.unpack_from("<Q", record, 32)[0] & 0xFFFFFFFFFFFF
            if flags & 2 and base == 0 and (number in (ROOT, 11) or number >= 16):
                self.walk_index(number, record, records, entries)
        indexed = {}
        for folder, key, reference, block, offset in entries:
            target = reference & 0xFFFFFFFFFFFF
            indexed.setdefault((folder, tuple(key)), []).append(target)
            if target not in records:
                self.problem(f"folder {folder}: entry {self.text(key)} names free record {target}")
                continue
            record = records[target]
            if (reference >> 48) and (reference >> 48) != struct.unpack_from("<H", record, 16)[0]:
                self.problem(f"folder {folder}: entry {self.text(key)} has a stale sequence number")
            if (folder, key) not in [(parent, name) for parent, name, _space in self.names(record)]:
                self.problem(f"folder {folder}: entry {self.text(key)} names record {target}, "
                             "which has no such name")
            data = self.volume.find(record, DATA)
            if data is not None and target >= 16 and not struct.unpack_from("<H", record, 22)[0] & 2:
                size = data.sizes()[1] if data.non_resident else data.value_length
                key_size = struct.unpack_from("<Q", block, offset + 16 + 48)[0]
                if key_size != size:
                    self.problem(f"folder {folder}: entry {self.text(key)} says {key_size} bytes, "
                                 f"the file has {size}")
        for number, record in records.items():
            base = struct.unpack_from("<Q", record, 32)[0] & 0xFFFFFFFFFFFF
            if number < 16 or base != 0:
                continue
            names = self.names(record)
            if not names:
                self.problem(f"record {number}: in use without a name")
            for parent, name, _space in names:
                if indexed.get((parent, tuple(name))) != [number]:
                    self.problem(f"record {number}: name {self.text(name)} is not in folder {parent}'s index")
            links = struct.unpack_from("<H", record, 18)[0]
            if links != len(names):
                self.problem(f"record {number}: link count {links}, {len(names)} names")

    def check_volume(self):
        value = self.volume.read_attribute(3, 0x70)
        if struct.unpack_from("<H", value, 10)[0] & 1:
            self.problem("the volume is left marked dirty")

    def run(self):
        records = self.records()
        self.check_record_bitmap(records)
        self.check_clusters(records)
        self.check_names(records)
        self.check_volume()
        return self.problems


def populate(image, source):
    volume = Volume(image)
    folders, files = [], []
    for directory, subdirectories, names in os.walk(source):
        subdirectories.sort()
        relative = os.path.relpath(directory, source)
        relative = "" if relative == "." else relative.replace(os.sep, "/")
        for name in subdirectories:
            folders.append(f"{relative}/{name}".lstrip("/"))
        for name in sorted(names):
            files.append(f"{relative}/{name}".lstrip("/"))
    links = [path for path in files if os.path.islink(os.path.join(source, path))]
    files = [path for path in files if path not in links]
    # A first file grows the MFT past the records folders are made in.
    if files:
        copy_in(image, source, files[0])
    for folder in folders:
        volume.mkdir(folder)
    volume.file.close()
    for path in files[1:]:
        copy_in(image, source, path)
    for path in links:
        # An empty file made by ntfscp becomes the link (opened afresh:
        # ntfscp may have grown the MFT).
        empty = os.path.join(os.path.dirname(os.path.abspath(image)), ".ntfs-tool-empty")
        open(empty, "wb").close()
        subprocess.run(["ntfscp", "-q", image, empty, path], check=True)
        os.unlink(empty)
        volume = Volume(image)
        volume.link(path, os.readlink(os.path.join(source, path)), "symlink")
        volume.file.close()


def copy_in(image, source, path):
    subprocess.run(["ntfscp", "-q", image, os.path.join(source, path), path], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("populate")
    command.add_argument("image")
    command.add_argument("source")
    command = commands.add_parser("mkdir")
    command.add_argument("image")
    command.add_argument("path")
    command.add_argument("--dos-name")
    command.add_argument("--hidden", action="store_true")
    command = commands.add_parser("compress")
    command.add_argument("image")
    command.add_argument("path")
    command = commands.add_parser("sparsify")
    command.add_argument("image")
    command.add_argument("path")
    command.add_argument("first", type=int)
    command.add_argument("count", type=int)
    command = commands.add_parser("link")
    command.add_argument("image")
    command.add_argument("path")
    command.add_argument("target")
    command.add_argument("--kind", choices=["symlink", "junction", "lx"], default="symlink")
    command = commands.add_parser("set-attributes")
    command.add_argument("image")
    command.add_argument("path")
    for flag in ("--hidden", "--system", "--readonly", "--encrypted"):
        command.add_argument(flag, action="store_true")
    command = commands.add_parser("volume-flags")
    command.add_argument("image")
    command.add_argument("value", type=lambda text: int(text, 0))
    command = commands.add_parser("log-restart")
    command.add_argument("image")
    command.add_argument("--version", default="1.1")
    command.add_argument("--unclean", action="store_true")
    command = commands.add_parser("free-leaked")
    command.add_argument("image")
    command = commands.add_parser("check")
    command.add_argument("image")
    arguments = parser.parse_args()
    try:
        if arguments.command == "populate":
            populate(arguments.image, arguments.source)
            return
        volume = Volume(arguments.image)
        if arguments.command == "free-leaked":
            checker = Checker(volume)
            checker.check_clusters(checker.records(), repair=True)
            return
        if arguments.command == "check":
            problems = Checker(volume).run()
            for problem in problems[:50]:
                print(f"ntfs-tool check: {problem}")
            if problems:
                sys.exit(f"ntfs-tool check: {len(problems)} problems")
            return
        if arguments.command == "mkdir":
            volume.mkdir(arguments.path, arguments.dos_name, arguments.hidden)
        elif arguments.command == "volume-flags":
            volume.set_volume_flags(arguments.value)
        elif arguments.command == "log-restart":
            major, minor = (int(part) for part in arguments.version.split("."))
            volume.write_log_restart(major, minor, arguments.unclean)
        elif arguments.command == "compress":
            volume.compress(arguments.path)
        elif arguments.command == "sparsify":
            volume.sparsify(arguments.path, arguments.first, arguments.count)
        elif arguments.command == "link":
            volume.link(arguments.path, arguments.target, arguments.kind)
        elif arguments.command == "set-attributes":
            volume.set_attributes(arguments.path, arguments.hidden, arguments.system, arguments.readonly,
                                  arguments.encrypted)
        volume.file.close()
    except NtfsError as error:
        sys.exit(f"ntfs-tool: {error}")


if __name__ == "__main__":
    main()
