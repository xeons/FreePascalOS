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
HFS+ tool for building and checking test images without a Mac, root or
FUSE (written from Apple's TN1150; nothing of Apple's or Linux's code).

    hfsplus-tool.py format <image> <size-mib> [--hfsx] [--case-sensitive]
        [--journal] [--label NAME] [--block-size N] [--node-size N]
        Makes an empty volume, laid out as newfs_hfs lays one out.
    hfsplus-tool.py populate <image> <source-directory> [--owner UID:GID]
        [--compress KIND:PATH ...] [--fragment PATH ...]
        [--leaf-records N] [--in-journal]
        Copies a directory tree in: folders, files, symbolic links, hard
        links (files sharing an inode in the source). --compress stores
        a file the way the Mac compresses it (decmpfs: zlib-inline,
        zlib-rsrc, lzvn-inline, lzvn-rsrc, lzfse-rsrc, raw-inline,
        raw-rsrc); --fragment spreads a file over many extents (some in
        the extents overflow file); --leaf-records puts at most N records
        in a leaf node (deeper trees); --in-journal leaves what populate
        changed in the volume's metadata as a transaction in the journal
        only (the disk as before it), as a Mac that stopped would.
    hfsplus-tool.py ls <image>
        Lists every name: path, kind, size, mode, owner, links, target.
    hfsplus-tool.py cat <image> <path>
        Writes a file's data (zlib, LZVN and stored decmpfs decoded).
    hfsplus-tool.py set-attributes <image> <bits-to-set> <bits-to-clear>
        Changes the volume header's attributes (hexadecimal).
    hfsplus-tool.py check <image>
        Checks what a driver wrote, as fsck_hfs would where it is not
        there: each B-tree (keys in order, index keys the first keys of
        their children, heights, leaf chain, header counts, node map),
        threads against records, folder valences and counts, hard link
        chains and counts, the volume's file and folder counts and next
        ID, every extent against the allocation bitmap (nothing lost,
        nothing shared) and the free count, the journal empty and the
        volume marked unmounted. Exits 1 on any problem.

Names are decomposed with Python's unicodedata (the same as TN1150's
table for the names the tests use) and ordered by FastUnicodeCompare,
whose case table this reads from the kernel's Runtime.AppleUnicodeData.
"""

import argparse
import functools
import os
import re
import stat
import struct
import sys
import time
import unicodedata
import zlib

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import apple_compression  # noqa: E402

MAC_EPOCH = 2082844800
ROOT_PARENT_ID = 1
ROOT_ID = 2
EXTENTS_ID = 3
CATALOG_ID = 4
BAD_BLOCKS_ID = 5
ALLOCATION_ID = 6
STARTUP_ID = 7
ATTRIBUTES_ID = 8
FIRST_USER_ID = 16

FOLDER_RECORD = 1
FILE_RECORD = 2
FOLDER_THREAD = 3
FILE_THREAD = 4

FLAG_THREAD_EXISTS = 0x0002
FLAG_HAS_ATTRIBUTES = 0x0004
FLAG_HAS_FOLDER_COUNT = 0x0010
FLAG_HAS_LINK_CHAIN = 0x0020

UNMOUNTED_BIT = 1 << 8
INCONSISTENT_BIT = 1 << 11
JOURNALED_BIT = 1 << 13
UNUSED_NODES_ZEROED_BIT = 1 << 31

HEADER_OFFSET = 1024
FILE_LINK_FOLDER = "\0\0\0\0HFS+ Private Data"
DIRECTORY_LINK_FOLDER = ".HFS+ Private Directory Data\r"
JOURNAL_NAME = ".journal"
JOURNAL_INFO_NAME = ".journal_info_block"

S_IFMT = 0o170000


def now_mac():
    return int(time.time()) + MAC_EPOCH


# --- Names ---------------------------------------------------------------

def load_case_table():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "kernel", "runtime",
                        "Runtime.AppleUnicodeData.pas")
    with open(path, encoding="utf-8") as file:
        text = file.read()
    match = re.search(r"HfsLowerCaseTable: array\[0\.\.(\d+)\] of Word = \((.*?)\);", text, re.S)
    values = [int(value.strip().lstrip("$"), 16) for value in match.group(2).split(",")]
    assert len(values) == int(match.group(1)) + 1
    return values


CASE_TABLE = load_case_table()


def fold(unit):
    sub = CASE_TABLE[unit >> 8]
    return CASE_TABLE[sub + (unit & 0xFF)] if sub else unit


def compare_folded(first, second):
    i = j = 0
    while True:
        a = 0
        while i < len(first) and a == 0:
            a = fold(first[i])
            i += 1
        b = 0
        while j < len(second) and b == 0:
            b = fold(second[j])
            j += 1
        if a != b:
            return -1 if a < b else 1
        if a == 0:
            return 0


def compare_binary(first, second):
    for a, b in zip(first, second):
        if a != b:
            return -1 if a < b else 1
    return (len(first) > len(second)) - (len(first) < len(second))


def units_of(text):
    """HFS+ units of a name as the host shows it (':' stored as '/')."""
    text = unicodedata.normalize("NFD", text).replace(":", "/")
    data = text.encode("utf-16-be")
    return list(struct.unpack(">%dH" % (len(data) // 2), data))


def text_of(units):
    text = struct.pack(">%dH" % len(units), *units).decode("utf-16-be", "replace")
    return text.replace("/", ":")


# --- Keys and records ------------------------------------------------------

def catalog_key(parent, units):
    return struct.pack(">HIH", 6 + 2 * len(units), parent, len(units)) + struct.pack(">%dH" % len(units), *units)


def parse_catalog_key(key):
    length, parent, count = struct.unpack_from(">HIH", key)
    return parent, list(struct.unpack_from(">%dH" % count, key, 8))


def extent_key(fork_type, file_id, start):
    return struct.pack(">HBBII", 10, fork_type, 0, file_id, start)


def attribute_key(file_id, name, start=0):
    units = [ord(c) for c in name]
    return struct.pack(">HHIIH", 12 + 2 * len(units), 0, file_id, start, len(units)) + \
        struct.pack(">%dH" % len(units), *units)


def parse_attribute_key(key):
    length, pad, file_id, start, count = struct.unpack_from(">HHIIH", key)
    name = "".join(chr(u) for u in struct.unpack_from(">%dH" % count, key, 14))
    return file_id, name, start


def fork_bytes(size, clump, extents):
    total = sum(count for start, count in extents)
    data = struct.pack(">QII", size, clump, total)
    padded = list(extents[:8]) + [(0, 0)] * (8 - min(8, len(extents)))
    for start, count in padded:
        data += struct.pack(">II", start, count)
    return data


def parse_fork(data, offset=0):
    size, clump, total = struct.unpack_from(">QII", data, offset)
    extents = []
    for index in range(8):
        start, count = struct.unpack_from(">II", data, offset + 16 + 8 * index)
        if count:
            extents.append((start, count))
    return size, clump, total, extents


def bsd_bytes(owner, group, admin_flags, owner_flags, mode, special):
    return struct.pack(">IIBBHI", owner, group, admin_flags, owner_flags, mode, special)


def folder_record(folder_id, dates, owner, group, mode, valence=0, flags=0, finder_flags=0):
    record = struct.pack(">hHII", FOLDER_RECORD, flags, valence, folder_id)
    record += struct.pack(">IIIII", dates, dates, dates, dates, 0)
    record += bsd_bytes(owner, group, 0, 0, mode, 0)
    user_info = bytearray(16)
    struct.pack_into(">H", user_info, 8, finder_flags)
    record += bytes(user_info) + bytes(16) + struct.pack(">II", 0, 0)
    assert len(record) == 88
    return bytearray(record)


def file_record(file_id, dates, owner, group, mode, data_fork, resource_fork=None, flags=FLAG_THREAD_EXISTS,
                file_type=0, creator=0, finder_flags=0, owner_flags=0, special=0, reserved=0, create_date=None):
    record = struct.pack(">hHII", FILE_RECORD, flags, reserved, file_id)
    record += struct.pack(">IIIII", dates if create_date is None else create_date, dates, dates, dates, 0)
    record += bsd_bytes(owner, group, 0, owner_flags, mode, special)
    record += struct.pack(">IIHhhH", file_type, creator, finder_flags, 0, 0, 0)
    record += bytes(16) + struct.pack(">II", 0, 0)
    record += data_fork + (resource_fork or fork_bytes(0, 0, []))
    assert len(record) == 248
    return bytearray(record)


def thread_record(kind, parent, units):
    return struct.pack(">hhIH", kind, 0, parent, len(units)) + struct.pack(">%dH" % len(units), *units)


# --- B-trees ----------------------------------------------------------------

class Tree:
    """A B-tree file: its header and every leaf record (key, data)."""

    def __init__(self, kind, node_size, max_key, attributes, compare_type, total_nodes, clump):
        self.kind = kind
        self.node_size = node_size
        self.max_key = max_key
        self.attributes = attributes
        self.compare_type = compare_type
        self.total_nodes = total_nodes
        self.clump = clump
        self.records = []


def node_records(node, node_size):
    count = struct.unpack_from(">H", node, 10)[0]
    offsets = [struct.unpack_from(">H", node, node_size - 2 * (i + 1))[0] for i in range(count + 1)]
    return [bytes(node[offsets[i]:offsets[i + 1]]) for i in range(count)], offsets


def split_record(record, index_node, tree):
    if index_node and not tree.attributes & 4:
        key_size = tree.max_key + 2
    else:
        key_size = struct.unpack_from(">H", record)[0] + 2
    key_size += key_size & 1
    return record[:key_size], record[key_size:]


class Volume:
    def __init__(self, path, writable=False):
        self.path = path
        self.file = open(path, "r+b" if writable else "rb")
        self.file.seek(0, 2)
        self.device_size = self.file.tell()
        self.header = bytearray(self.read(HEADER_OFFSET, 512))
        signature, version = struct.unpack_from(">HH", self.header)
        if (signature, version) not in ((0x482B, 4), (0x4858, 5)):
            raise SystemExit("%s: not an HFS+ volume" % path)
        self.hfsx = signature == 0x4858
        self.block_size = self.h32(40)
        self.total_blocks = self.h32(44)
        self.extents_tree = None
        self.extents_tree = self.load_tree(EXTENTS_ID, 192)
        self.catalog = self.load_tree(CATALOG_ID, 272)
        self.case_sensitive = self.hfsx and self.catalog.compare_type == 0xBC
        self.attributes = self.load_tree(ATTRIBUTES_ID, 352) if self.h32(352 + 12) else None
        self.bitmap = bytearray(self.read_fork(ALLOCATION_ID, 0, parse_fork(self.header, 112)))

    def h32(self, offset):
        return struct.unpack_from(">I", self.header, offset)[0]

    def read(self, offset, length):
        self.file.seek(offset)
        return self.file.read(length)

    def write(self, offset, data):
        self.file.seek(offset)
        self.file.write(data)

    # Forks

    def overflow_extents(self, file_id, fork_type):
        found = []
        if self.extents_tree is None:
            return found
        for key, data in self.extents_tree.records:
            _, kind, _, owner, start = struct.unpack_from(">HBBII", key)
            if owner == file_id and kind == fork_type:
                for index in range(8):
                    first, count = struct.unpack_from(">II", data, 8 * index)
                    if count:
                        found.append((start, first, count))
        found.sort()
        return [(first, count) for start, first, count in found]

    def fork_extents(self, file_id, fork_type, fork):
        size, clump, total, extents = fork
        extents = list(extents)
        if sum(count for _, count in extents) < total:
            extents += self.overflow_extents(file_id, fork_type)
        return extents

    def read_fork(self, file_id, fork_type, fork, extents=None):
        size = fork[0]
        if extents is None:
            extents = self.fork_extents(file_id, fork_type, fork)
        data = bytearray()
        for start, count in extents:
            data += self.read(start * self.block_size, count * self.block_size)
        return bytes(data[:size])

    # Trees

    def load_tree(self, file_id, header_offset):
        fork = parse_fork(self.header, header_offset)
        data = self.read_fork(file_id, 0, fork)
        descriptor = struct.unpack_from(">IIbBHH", data)
        assert descriptor[2] == 1, "tree %d: node 0 is not a header node" % file_id
        (depth, root, leaf_records, first_leaf, last_leaf, node_size, max_key, total_nodes, free_nodes,
         _, clump, tree_type, compare_type, attributes) = struct.unpack_from(">HIIIIHHIIHIBBI", data, 14)
        tree = Tree(file_id, node_size, max_key, attributes, compare_type, total_nodes, clump)
        tree.depth = depth
        tree.root = root
        tree.header_leaf_records = leaf_records
        tree.first_leaf = first_leaf
        tree.last_leaf = last_leaf
        tree.free_nodes = free_nodes
        tree.raw = data
        node = first_leaf
        seen = set()
        while node and depth:
            if node in seen:
                raise SystemExit("tree %d: leaf chain loops" % file_id)
            seen.add(node)
            buffer = data[node * node_size:(node + 1) * node_size]
            for record in node_records(buffer, node_size)[0]:
                tree.records.append(split_record(record, False, tree))
            node = struct.unpack_from(">I", buffer)[0]
        return tree

    def compare_catalog(self, first, second):
        a_parent, a_units = parse_catalog_key(first)
        b_parent, b_units = parse_catalog_key(second)
        if a_parent != b_parent:
            return -1 if a_parent < b_parent else 1
        if self.case_sensitive:
            return compare_binary(a_units, b_units)
        return compare_folded(a_units, b_units)

    def compare_keys(self, tree, first, second):
        if tree.kind == CATALOG_ID:
            return self.compare_catalog(first, second)
        if tree.kind == EXTENTS_ID:
            a = struct.unpack_from(">HBBII", first)
            b = struct.unpack_from(">HBBII", second)
            a = (a[3], a[1], a[4])
            b = (b[3], b[1], b[4])
        else:
            a = parse_attribute_key(first)
            b = parse_attribute_key(second)
            a = (a[0], [ord(c) for c in a[1]], a[2])
            b = (b[0], [ord(c) for c in b[1]], b[2])
        return (a > b) - (a < b)

    def sort_tree(self, tree):
        tree.records.sort(key=functools.cmp_to_key(lambda x, y: self.compare_keys(tree, x[0], y[0])))

    # Allocation

    def block_used(self, block):
        return self.bitmap[block >> 3] & (0x80 >> (block & 7))

    def mark(self, start, count, used=True):
        for block in range(start, start + count):
            if used:
                self.bitmap[block >> 3] |= 0x80 >> (block & 7)
            else:
                self.bitmap[block >> 3] &= ~(0x80 >> (block & 7)) & 0xFF

    def allocate(self, count, contiguous=True, hint=None):
        """Extents for COUNT blocks: one run if CONTIGUOUS, else the first
        free blocks wherever they are."""
        if count == 0:
            return []
        extents = []
        block = hint if hint is not None else self.h32(52)
        if block >= self.total_blocks:
            block = 0
        scanned = 0
        run_start = None
        while count and scanned < 2 * self.total_blocks:
            if block >= self.total_blocks:
                block = 0
                run_start = None
            if not self.block_used(block):
                if run_start is None:
                    run_start = block
                if contiguous and block - run_start + 1 < count:
                    block += 1
                    scanned += 1
                    continue
                taken = block - run_start + 1
                if not contiguous or taken == count:
                    extents.append((run_start, taken))
                    self.mark(run_start, taken)
                    count -= taken
                    run_start = None
            else:
                run_start = None
            block += 1
            scanned += 1
        if count:
            raise SystemExit("volume full")
        merged = []
        for start, length in extents:
            if merged and merged[-1][0] + merged[-1][1] == start:
                merged[-1] = (merged[-1][0], merged[-1][1] + length)
            else:
                merged.append((start, length))
        return merged

    def allocate_scattered(self, count):
        """COUNT single blocks with a free block between each (many extents)."""
        extents = []
        block = self.h32(52)
        while len(extents) < count:
            if block + 1 >= self.total_blocks:
                block = 0
            if not self.block_used(block):
                self.mark(block, 1)
                extents.append((block, 1))
                block += 2
            else:
                block += 1
        return extents

    def write_extents(self, extents, data):
        position = 0
        for start, count in extents:
            piece = data[position:position + count * self.block_size]
            piece += bytes(count * self.block_size - len(piece))
            self.write(start * self.block_size, piece)
            position += count * self.block_size

    # Writing the trees back

    def tree_fork_offset(self, tree):
        return {EXTENTS_ID: 192, CATALOG_ID: 272, ATTRIBUTES_ID: 352}[tree.kind]

    def build_nodes(self, tree, leaf_limit=None):
        """Packs the records into nodes, level by level from the leaves:
        each level a list of nodes, each node a list of (key, data) where
        an index record's data is the position of its child in the level
        below."""
        size = tree.node_size

        def pack(items, limit):
            nodes, current, used = [], [], 14 + 2
            for key, data in items:
                length = len(key) + (4 if isinstance(data, int) else len(data))
                if current and (used + length + 2 > size or (limit and len(current) >= limit)):
                    nodes.append(current)
                    current, used = [], 14 + 2
                current.append((key, data))
                used += length + 2
            if current:
                nodes.append(current)
            return nodes

        levels = [pack(tree.records, leaf_limit)]
        while len(levels[-1]) > 1:
            items = []
            for position, node in enumerate(levels[-1]):
                key = node[0][0]
                if not tree.attributes & 4:
                    key = struct.pack(">H", tree.max_key) + key[2:] + bytes(tree.max_key + 2 - len(key))
                items.append((key, position))
            levels.append(pack(items, None))
        return levels

    def write_tree(self, tree, leaf_limit=None):
        self.sort_tree(tree)
        size = tree.node_size
        levels = self.build_nodes(tree, leaf_limit) if tree.records else []
        # Node numbers: 0 the header node, then leaves, then index levels.
        numbers = []
        next_number = 1
        for level in levels:
            numbers.append(list(range(next_number, next_number + len(level))))
            next_number += len(level)
        needed = next_number
        offset = self.tree_fork_offset(tree)
        fork = parse_fork(self.header, offset)
        extents = self.fork_extents(tree.kind, 0, fork)
        total_nodes = fork[0] // size
        if needed > total_nodes:
            grow = (needed - total_nodes) * size
            clump_blocks = max(1, fork[1] // self.block_size)
            blocks = -(-grow // self.block_size)
            blocks = -(-blocks // clump_blocks) * clump_blocks
            extents += self.allocate(blocks)
            merged = []
            for start, count in extents:
                if merged and merged[-1][0] + merged[-1][1] == start:
                    merged[-1] = (merged[-1][0], merged[-1][1] + count)
                else:
                    merged.append((start, count))
            extents = merged
            if len(extents) > 8:
                raise SystemExit("tree %d: more than eight extents" % tree.kind)
            new_size = sum(count for _, count in extents) * self.block_size
            self.header[offset:offset + 80] = fork_bytes(new_size, fork[1], extents)
            total_nodes = new_size // size
        map_bits = (size - 256) * 8
        if total_nodes > map_bits:
            raise SystemExit("tree %d: needs map nodes" % tree.kind)
        image = bytearray(total_nodes * size)
        for depth_index, level in enumerate(levels):
            for position, records in enumerate(level):
                number = numbers[depth_index][position]
                node = bytearray(size)
                forward = numbers[depth_index][position + 1] if position + 1 < len(level) else 0
                backward = numbers[depth_index][position - 1] if position > 0 else 0
                struct.pack_into(">IIbBHH", node, 0, forward, backward, -1 if depth_index == 0 else 0,
                                 depth_index + 1, len(records), 0)
                at = 14
                offsets = []
                for key, data in records:
                    if isinstance(data, int):
                        data = struct.pack(">I", numbers[depth_index - 1][data])
                    record = key + data
                    offsets.append(at)
                    node[at:at + len(record)] = record
                    at += len(record)
                offsets.append(at)
                for index, value in enumerate(offsets):
                    struct.pack_into(">H", node, size - 2 * (index + 1), value)
                image[number * size:(number + 1) * size] = node
        # The header node.
        depth = len(levels)
        root = numbers[-1][0] if levels else 0
        first_leaf = numbers[0][0] if levels else 0
        last_leaf = numbers[0][-1] if levels else 0
        node = bytearray(size)
        struct.pack_into(">IIbBHH", node, 0, 0, 0, 1, 0, 3, 0)
        struct.pack_into(">HIIIIHHIIHIBBI", node, 14, depth, root, len(tree.records), first_leaf, last_leaf, size,
                         tree.max_key, total_nodes, total_nodes - needed, 0, tree.clump, 0, tree.compare_type,
                         tree.attributes)
        for index in range(needed):
            node[248 + (index >> 3)] |= 0x80 >> (index & 7)
        for index, value in enumerate((14, 120, 248, size - 8)):
            struct.pack_into(">H", node, size - 2 * (index + 1), value)
        image[0:size] = node
        self.write_extents(extents, bytes(image))
        tree.total_nodes = total_nodes

    def save(self, leaf_limit=None):
        """Writes the trees, the bitmap and both volume headers."""
        # The extents file first: the others' growth may add records to it.
        if self.attributes is not None:
            self.write_tree(self.attributes, leaf_limit)
        self.write_tree(self.catalog, leaf_limit)
        self.write_tree(self.extents_tree, leaf_limit)
        free = sum(1 for block in range(self.total_blocks) if not self.block_used(block))
        struct.pack_into(">I", self.header, 48, free)
        fork = parse_fork(self.header, 112)
        self.write_extents(self.fork_extents(ALLOCATION_ID, 0, fork), bytes(self.bitmap))
        self.write_header()

    def write_header(self):
        self.write(HEADER_OFFSET, bytes(self.header))
        self.write(self.device_size - 1024, bytes(self.header))
        end = self.total_blocks * self.block_size
        if end != self.device_size:
            self.write(end - 1024, bytes(self.header))

    # Catalog lookups

    def index_key(self, parent, units):
        if self.case_sensitive:
            return parent, tuple(units)
        return parent, tuple(folded for folded in map(fold, units) if folded)

    def catalog_map(self):
        if getattr(self, "_catalog_map", None) is None:
            self._catalog_map = {}
            for key, data in self.catalog.records:
                self._catalog_map[self.index_key(*parse_catalog_key(key))] = (key, data)
        return self._catalog_map

    def add_record(self, key, data):
        self.catalog_map()[self.index_key(*parse_catalog_key(key))] = (key, bytes(data))
        self.catalog.records = list(self._catalog_map.values())

    def find_record(self, parent, units):
        return self.catalog_map().get(self.index_key(parent, units))

    def thread_of(self, cnid):
        record = self.find_record(cnid, [])
        if record is None:
            return None
        kind, _, parent, count = struct.unpack_from(">hhIH", record[1])
        return parent, list(struct.unpack_from(">%dH" % count, record[1], 10))

    def replace_record(self, key, data):
        self.add_record(key, data)

    def children(self, parent):
        result = []
        for key, data in self.catalog_map().values():
            key_parent, units = parse_catalog_key(key)
            if key_parent == parent and units:
                result.append((units, data))
        return result

    def next_id(self):
        value = self.h32(64)
        struct.pack_into(">I", self.header, 64, value + 1)
        return value


# --- format -------------------------------------------------------------------

def format_volume(image, size_mib, hfsx, case_sensitive, journal, label, block_size, node_size):
    size = size_mib * 1024 * 1024
    with open(image, "wb") as file:
        file.truncate(size)
    total = size // block_size
    bitmap_blocks = -(-(-(-total // 8)) // block_size)
    clump = 64 * 4096 // block_size * block_size if block_size <= 4096 else block_size
    tree_blocks = max(1, 262144 // block_size)
    header = bytearray(512)
    date = now_mac()
    signature, version = (0x4858, 5) if hfsx else (0x482B, 4)
    next_block = 1
    layout = {}
    layout["allocation"] = (next_block, bitmap_blocks)
    next_block += bitmap_blocks
    journal_info = journal_start = 0
    journal_size = 0
    if journal:
        journal_info = next_block
        next_block += 1
        journal_size = max(512 * 1024, min(8 * 1024 * 1024, size // 64))
        journal_size = -(-journal_size // block_size) * block_size
        journal_start = next_block
        next_block += journal_size // block_size
    layout["extents"] = (next_block, tree_blocks)
    next_block += tree_blocks
    layout["attributes"] = (next_block, tree_blocks)
    next_block += tree_blocks
    layout["catalog"] = (next_block, tree_blocks)
    next_block += tree_blocks
    attributes = UNMOUNTED_BIT | UNUSED_NODES_ZEROED_BIT | (JOURNALED_BIT if journal else 0)
    struct.pack_into(">HHI4sI", header, 0, signature, version, attributes, b"10.0", journal_info)
    struct.pack_into(">IIIIII", header, 16, date, date, 0, date, 0, 0)
    struct.pack_into(">IIIIIIII", header, 40, block_size, total, 0, next_block, 65536, 65536, FIRST_USER_ID, 0)
    struct.pack_into(">Q", header, 72, 1)
    header[112:192] = fork_bytes(bitmap_blocks * block_size, bitmap_blocks * block_size, [layout["allocation"]])
    header[192:272] = fork_bytes(tree_blocks * block_size, clump, [layout["extents"]])
    header[272:352] = fork_bytes(tree_blocks * block_size, clump, [layout["catalog"]])
    header[352:432] = fork_bytes(tree_blocks * block_size, clump, [layout["attributes"]])
    with open(image, "r+b") as file:
        file.seek(HEADER_OFFSET)
        file.write(header)
        bitmap = bytearray(bitmap_blocks * block_size)
        used = list(range(0, next_block)) + [total - 1]
        for block in used:
            bitmap[block >> 3] |= 0x80 >> (block & 7)
        # Bits past the last block are set.
        for block in range(total, bitmap_blocks * block_size * 8):
            bitmap[block >> 3] |= 0x80 >> (block & 7)
        file.seek(layout["allocation"][0] * block_size)
        file.write(bitmap)
        # Empty trees (header nodes only); populate writes them properly.
        for name, file_id, max_key, tree_attributes, compare in (
                ("extents", EXTENTS_ID, 10, 2, 0),
                ("catalog", CATALOG_ID, 516, 6, (0xBC if case_sensitive else 0xCF) if hfsx else 0xCF),
                ("attributes", ATTRIBUTES_ID, 266, 6, 0)):
            this_node = node_size if name != "attributes" else max(node_size, 8192 if block_size <= 4096 else node_size)
            total_nodes = tree_blocks * block_size // this_node
            node = bytearray(this_node)
            struct.pack_into(">IIbBHH", node, 0, 0, 0, 1, 0, 3, 0)
            struct.pack_into(">HIIIIHHIIHIBBI", node, 14, 0, 0, 0, 0, 0, this_node, max_key, total_nodes,
                             total_nodes - 1, 0, clump, 0, compare, tree_attributes)
            node[248] = 0x80
            for index, value in enumerate((14, 120, 248, this_node - 8)):
                struct.pack_into(">H", node, this_node - 2 * (index + 1), value)
            file.seek(layout[name][0] * block_size)
            file.write(node)
        if journal:
            info = bytearray(block_size)
            struct.pack_into(">I", info, 0, 1)
            struct.pack_into(">QQ", info, 36, journal_start * block_size, journal_size)
            file.seek(journal_info * block_size)
            file.write(info)
            jheader = bytearray(512)
            struct.pack_into("<IIQQQII", jheader, 0, 0x4A4E4C78, 0x12345678, 512, 512, journal_size, 4096, 0)
            struct.pack_into("<I", jheader, 40, 512)
            struct.pack_into("<I", jheader, 36, journal_checksum(jheader[:44]))
            file.seek(journal_start * block_size)
            file.write(jheader)
    volume = Volume(image, writable=True)
    owner_mode = stat.S_IFDIR | 0o755
    # fsck_hfs wants every folder of an HFSX volume to count its folders.
    root = folder_record(ROOT_ID, date, 0, 0, owner_mode, flags=FLAG_HAS_FOLDER_COUNT if hfsx else 0)
    label_units = units_of(label)
    volume.add_record(catalog_key(ROOT_PARENT_ID, label_units), root)
    volume.add_record(catalog_key(ROOT_ID, []), thread_record(FOLDER_THREAD, ROOT_PARENT_ID, label_units))
    if journal:
        for name, extent, length in ((JOURNAL_NAME, (journal_start, journal_size // block_size), journal_size),
                                     (JOURNAL_INFO_NAME, (journal_info, 1), block_size)):
            cnid = volume.next_id()
            record = file_record(cnid, date, 0, 0, stat.S_IFREG, fork_bytes(length, 0, [extent]),
                                 file_type=0x6A726E6C, creator=0x6866732B, finder_flags=0x5000,
                                 owner_flags=0x02)
            add_entry(volume, ROOT_ID, units_of(name), record, FILE_THREAD)
    volume.save()


def journal_checksum(data):
    total = 0
    for byte in data:
        total = ((total << 8) ^ (total + byte)) & 0xFFFFFFFF
    return (~total) & 0xFFFFFFFF


# --- populate -----------------------------------------------------------------

def add_entry(volume, parent, units, record, thread_kind):
    """Adds a file or folder record and its thread; counts it in its parent
    and the volume."""
    cnid = struct.unpack_from(">I", record, 8)[0]
    key = catalog_key(parent, units)
    if volume.find_record(parent, units) is not None:
        raise SystemExit("%s exists" % text_of(units))
    volume.add_record(key, record)
    volume.add_record(catalog_key(cnid, []), thread_record(thread_kind, parent, units))
    parent_thread = volume.thread_of(parent)
    parent_data = bytearray(volume.find_record(*parent_thread)[1])
    struct.pack_into(">I", parent_data, 4, struct.unpack_from(">I", parent_data, 4)[0] + 1)
    if thread_kind == FOLDER_THREAD and struct.unpack_from(">H", parent_data, 2)[0] & FLAG_HAS_FOLDER_COUNT:
        struct.pack_into(">I", parent_data, 84, struct.unpack_from(">I", parent_data, 84)[0] + 1)
    volume.replace_record(volume.find_record(*parent_thread)[0], parent_data)
    if thread_kind == FILE_THREAD:
        struct.pack_into(">I", volume.header, 32, volume.h32(32) + 1)
    else:
        struct.pack_into(">I", volume.header, 36, volume.h32(36) + 1)


def store_data(volume, data, scattered=False):
    blocks = -(-len(data) // volume.block_size)
    if scattered:
        extents = volume.allocate_scattered(blocks)
    else:
        extents = volume.allocate(blocks)
    volume.write_extents(extents, data)
    return extents


def fork_record_for(volume, file_id, fork_type, data, scattered=False):
    """The fork data of DATA written to the volume; extents past the
    first eight go to the extents overflow file."""
    extents = store_data(volume, data, scattered)
    group_start = sum(count for _, count in extents[:8])
    for index in range(8, len(extents), 8):
        group = extents[index:index + 8]
        record = b"".join(struct.pack(">II", start, count) for start, count in group)
        record += bytes(64 - len(record))
        volume.extents_tree.records.append((extent_key(fork_type, file_id, group_start), record))
        group_start += sum(count for _, count in group)
    return fork_bytes(len(data), 0, extents)


def add_attribute(volume, file_id, name, value):
    if len(value) <= 3802:
        record = struct.pack(">IIII", 0x10, 0, 0, len(value)) + value
        record += bytes(len(record) & 1)
    else:
        extents = store_data(volume, value)
        if len(extents) > 8:
            raise SystemExit("attribute too fragmented")
        record = struct.pack(">II", 0x20, 0) + fork_bytes(len(value), 0, extents)
    volume.attributes.records.append((attribute_key(file_id, name), record))


def private_folder(volume, name, date):
    units = units_of(name) if name != FILE_LINK_FOLDER else [0, 0, 0, 0] + units_of(name[4:])
    found = volume.find_record(ROOT_ID, units)
    if found:
        return struct.unpack_from(">I", found[1], 8)[0], struct.unpack_from(">I", found[1], 12)[0]
    cnid = volume.next_id()
    record = folder_record(cnid, date, 0, 0, stat.S_IFDIR, finder_flags=0x5000,
                           flags=FLAG_HAS_FOLDER_COUNT if volume.hfsx else 0)
    add_entry(volume, ROOT_ID, units, record, FOLDER_THREAD)
    return cnid, date


def populate(image, source, owner, compress, fragment, leaf_limit, in_journal):
    volume = Volume(image, writable=True)
    if volume.attributes is None:
        raise SystemExit("no attributes file")
    before = None
    if in_journal:
        before = metadata_snapshot(volume)
    uid, gid = owner
    inodes = {}
    pending_links = []
    for directory, folders, files in os.walk(source):
        folders.sort()
        relative = os.path.relpath(directory, source)
        parent = ROOT_ID if relative == "." else lookup(volume, relative)
        for name in sorted(folders) + sorted(files):
            path = os.path.join(directory, name)
            relative_path = os.path.normpath(os.path.join(relative, name))
            info = os.lstat(path)
            date = int(info.st_mtime) + MAC_EPOCH
            units = units_of(name)
            if stat.S_ISDIR(info.st_mode):
                cnid = volume.next_id()
                record = folder_record(cnid, date, uid, gid, stat.S_IFDIR | (info.st_mode & 0o7777),
                                       flags=FLAG_HAS_FOLDER_COUNT if volume.hfsx else 0)
                add_entry(volume, parent, units, record, FOLDER_THREAD)
            elif stat.S_ISLNK(info.st_mode):
                cnid = volume.next_id()
                target = os.readlink(path).encode()
                fork = fork_record_for(volume, cnid, 0, target)
                record = file_record(cnid, date, uid, gid, stat.S_IFLNK | 0o755, fork, file_type=0x736C6E6B,
                                     creator=0x72686170)
                add_entry(volume, parent, units, record, FILE_THREAD)
            elif info.st_nlink > 1:
                pending_links.append((parent, units, relative_path, info, path, date))
            else:
                with open(path, "rb") as file:
                    data = file.read()
                add_file(volume, parent, units, relative_path, data, info, date, uid, gid, compress, fragment)
    for parent, units, relative_path, info, path, date in pending_links:
        key = (info.st_dev, info.st_ino)
        if key not in inodes:
            folder_id, folder_date = private_folder(volume, FILE_LINK_FOLDER, date)
            cnid = volume.next_id()
            with open(path, "rb") as file:
                data = file.read()
            fork = fork_record_for(volume, cnid, 0, data)
            record = file_record(cnid, date, uid, gid, stat.S_IFREG | (info.st_mode & 0o7777), fork,
                                 flags=FLAG_THREAD_EXISTS | FLAG_HAS_LINK_CHAIN)
            add_entry(volume, folder_id, units_of("iNode%d" % cnid), record, FILE_THREAD)
            inodes[key] = (cnid, folder_id, folder_date, [])
        inode_id, folder_id, folder_date, links = inodes[key]
        link_id = volume.next_id()
        record = file_record(link_id, date, 0, 0, stat.S_IFREG, fork_bytes(0, 0, []),
                             flags=FLAG_THREAD_EXISTS | FLAG_HAS_LINK_CHAIN, file_type=0x686C6E6B,
                             creator=0x6866732B, special=inode_id, create_date=folder_date)
        add_entry(volume, parent, units, record, FILE_THREAD)
        links.append((parent, units, link_id))
    # Chains: the newest link first, as the Mac makes them.
    for inode_id, folder_id, folder_date, links in inodes.values():
        order = list(reversed(links))
        for index, (parent, units, link_id) in enumerate(order):
            key, data = volume.find_record(parent, units)
            data = bytearray(data)
            previous = order[index - 1][2] if index > 0 else 0
            following = order[index + 1][2] if index + 1 < len(order) else 0
            struct.pack_into(">II", data, 32, previous, following)
            volume.replace_record(key, data)
        key, data = volume.find_record(folder_id, units_of("iNode%d" % inode_id))
        data = bytearray(data)
        struct.pack_into(">I", data, 4, order[0][2])
        struct.pack_into(">I", data, 44, len(order))
        volume.replace_record(key, data)
    struct.pack_into(">I", volume.header, 20, now_mac())
    volume.save(leaf_limit)
    if in_journal:
        move_into_journal(volume, before)


def add_file(volume, parent, units, relative_path, data, info, date, uid, gid, compress, fragment):
    cnid = volume.next_id()
    mode = stat.S_IFREG | (info.st_mode & 0o7777)
    kind = compress.get(relative_path)
    if kind:
        value, resource = apple_compression.compress_file(kind, data)
        resource_fork = fork_record_for(volume, cnid, 0xFF, resource) if resource is not None else None
        record = file_record(cnid, date, uid, gid, mode, fork_bytes(0, 0, []), resource_fork,
                             flags=FLAG_THREAD_EXISTS | FLAG_HAS_ATTRIBUTES, owner_flags=0x20)
        add_attribute(volume, cnid, "com.apple.decmpfs", value)
    else:
        fork = fork_record_for(volume, cnid, 0, data, relative_path in fragment)
        record = file_record(cnid, date, uid, gid, mode, fork)
    add_entry(volume, parent, units, record, FILE_THREAD)


def lookup(volume, relative):
    cnid = ROOT_ID
    for part in relative.split(os.sep):
        found = volume.find_record(cnid, units_of(part))
        if found is None:
            raise SystemExit("%s: not found" % relative)
        kind = struct.unpack_from(">h", found[1])[0]
        cnid = struct.unpack_from(">I", found[1], 8)[0]
        if kind == FILE_RECORD:
            data = found[1]
            if struct.unpack_from(">I", data, 48)[0] == 0x686C6E6B:
                cnid = struct.unpack_from(">I", data, 44)[0]
    return cnid


# --- The journal ----------------------------------------------------------------

def metadata_ranges(volume):
    """Byte ranges of the metadata: the volume header's sector and the
    special files."""
    ranges = [(HEADER_OFFSET, 512)]
    for file_id, offset in ((ALLOCATION_ID, 112), (EXTENTS_ID, 192), (CATALOG_ID, 272), (ATTRIBUTES_ID, 352)):
        fork = parse_fork(volume.header, offset)
        for start, count in volume.fork_extents(file_id, 0, fork):
            ranges.append((start * volume.block_size, count * volume.block_size))
    return ranges


def metadata_snapshot(volume):
    return {start: volume.read(start, length) for start, length in metadata_ranges(volume)}


def move_into_journal(volume, before):
    """Puts the metadata changes since BEFORE into the journal as one
    transaction and puts the old metadata back on disk."""
    volume.file.flush()
    info_block = volume.h32(12)
    info = volume.read(info_block * volume.block_size, 52)
    journal_offset, journal_size = struct.unpack_from(">QQ", info, 36)
    jheader = bytearray(volume.read(journal_offset, 512))
    magic, endian, start, end, size, list_size, checksum, sector = struct.unpack_from("<IIQQQIII", jheader)
    changed = []
    for range_start, old in before.items():
        new = volume.read(range_start, len(old))
        for position in range(0, len(old), sector):
            if old[position:position + sector] != new[position:position + sector]:
                changed.append((range_start + position, new[position:position + sector]))
    # One block list (enough for what the tests change).
    per_list = (list_size - 16) // 16 - 1
    assert len(changed) <= per_list, "transaction too big for one block list"
    block_list = bytearray(list_size)
    used = list_size + sum(len(data) for _, data in changed)
    struct.pack_into("<HHIII", block_list, 0, per_list + 1, len(changed) + 1, used, 0, 0)
    for index, (offset, data) in enumerate(changed, 1):
        struct.pack_into("<QII", block_list, 16 + 16 * index, offset // sector, len(data), 0)
    struct.pack_into("<I", block_list, 8, journal_checksum(block_list[:32]))
    payload = bytes(block_list) + b"".join(data for _, data in changed)
    assert end + len(payload) < size, "journal too small"
    volume.write(journal_offset + end, payload)
    end += len(payload)
    struct.pack_into("<Q", jheader, 16, end)
    struct.pack_into("<I", jheader, 36, 0)
    struct.pack_into("<I", jheader, 36, journal_checksum(jheader[:44]))
    volume.write(journal_offset, bytes(jheader))
    # The disk as before, left as a Mac that stopped leaves it.
    for range_start, old in before.items():
        volume.write(range_start, old)
    header = bytearray(before[HEADER_OFFSET])
    attributes = struct.unpack_from(">I", header, 4)[0] & ~UNMOUNTED_BIT
    struct.pack_into(">I4s", header, 4, attributes, b"HFSJ")
    volume.write(HEADER_OFFSET, bytes(header))
    volume.file.flush()


# --- ls, cat --------------------------------------------------------------------

def walk(volume, folder=ROOT_ID, prefix=""):
    entries = sorted(volume.children(folder), key=lambda item: text_of(item[0]))
    for units, data in entries:
        name = text_of(units)
        if folder == ROOT_ID and (units[:1] == [0] or name in (DIRECTORY_LINK_FOLDER, JOURNAL_NAME,
                                                                JOURNAL_INFO_NAME)):
            continue
        path = prefix + "/" + name
        kind = struct.unpack_from(">h", data)[0]
        yield path, data
        if kind == FOLDER_RECORD:
            yield from walk(volume, struct.unpack_from(">I", data, 8)[0], path)


def resolve_link(volume, data):
    if struct.unpack_from(">h", data)[0] == FILE_RECORD and struct.unpack_from(">II", data, 48) == (
            0x686C6E6B, 0x6866732B):
        inode = struct.unpack_from(">I", data, 44)[0]
        parent, units = volume.thread_of(inode)
        return volume.find_record(parent, units)[1]
    return data


def file_data(volume, data):
    data = resolve_link(volume, data)
    cnid = struct.unpack_from(">I", data, 8)[0]
    owner_flags = data[41]
    if owner_flags & 0x20:
        for key, value in volume.attributes.records:
            file_id, name, _ = parse_attribute_key(key)
            if file_id == cnid and name == "com.apple.decmpfs":
                record_type = struct.unpack_from(">I", value)[0]
                if record_type == 0x10:
                    attribute = value[16:16 + struct.unpack_from(">I", value, 12)[0]]
                else:
                    fork = parse_fork(value, 8)
                    attribute = volume.read_fork(cnid, 0, fork, fork[3])
                resource = volume.read_fork(cnid, 0xFF, parse_fork(data, 168))
                return decompress(attribute, resource)
    return volume.read_fork(cnid, 0, parse_fork(data, 88))


def data_size(volume, data):
    """The size of a file (a compressed one's from its decmpfs header)."""
    cnid = struct.unpack_from(">I", data, 8)[0]
    if data[41] & 0x20:
        for key, value in volume.attributes.records:
            file_id, name, _ = parse_attribute_key(key)
            if file_id == cnid and name == "com.apple.decmpfs":
                if struct.unpack_from(">I", value)[0] == 0x10:
                    return struct.unpack_from("<Q", value, 16 + 8)[0]
                fork = parse_fork(value, 8)
                return struct.unpack_from("<Q", volume.read_fork(cnid, 0, fork, fork[3]), 8)[0]
    return parse_fork(data, 88)[0]


def lzvn_decode(data, size):
    out = bytearray()
    position = 0
    distance = 0
    while len(out) < size:
        opcode = data[position]
        if opcode == 0x06:
            break
        if opcode >= 0xE0 and opcode < 0xF0:
            count = data[position + 1] + 16 if opcode == 0xE0 else opcode & 15
            start = position + (2 if opcode == 0xE0 else 1)
            out += data[start:start + count]
            position = start + count
            continue
        if opcode >= 0xF0:
            count = data[position + 1] + 16 if opcode == 0xF0 else opcode & 15
            position += 2 if opcode == 0xF0 else 1
        elif opcode & 7 == 7:
            literal = opcode >> 6
            count = ((opcode >> 3) & 7) + 3
            distance = struct.unpack_from("<H", data, position + 1)[0]
            position += 3
            out += data[position:position + literal]
            position += literal
        else:
            raise SystemExit("LZVN opcode %#x not read by this tool" % opcode)
        for _ in range(count):
            out.append(out[-distance])
    return bytes(out[:size])


def decompress(attribute, resource):
    magic, kind, size = struct.unpack_from("<4sIQ", attribute)
    chunks = []
    if kind in (3, 7, 9):
        chunks = [attribute[16:]]
    elif kind in (4, 10):
        count = struct.unpack_from("<I", resource, 0x104)[0]
        for index in range(count):
            offset, length = struct.unpack_from("<II", resource, 0x108 + 8 * index)
            chunks.append(resource[0x104 + offset:0x104 + offset + length])
    else:
        count = -(-size // 65536)
        offsets = struct.unpack_from("<%dI" % (count + 1), resource)
        chunks = [resource[offsets[i]:offsets[i + 1]] for i in range(count)]
    out = bytearray()
    for chunk in chunks:
        expected = min(65536, size - len(out))
        if kind in (3, 4):
            out += chunk[1:] if chunk[0] & 15 == 15 else zlib.decompress(chunk)
        elif kind in (7, 8):
            out += chunk[1:] if chunk[0] == 6 else lzvn_decode(chunk, expected)
        elif kind in (9, 10):
            out += chunk[1:]
        else:
            raise SystemExit("decmpfs kind %d not read by this tool" % kind)
    return bytes(out[:size])


def list_volume(image):
    volume = Volume(image)
    for path, data in walk(volume):
        data = resolve_link(volume, data)
        kind = struct.unpack_from(">h", data)[0]
        owner, group, admin, owner_flags, mode, special = struct.unpack_from(">IIBBHI", data, 32)
        if kind == FOLDER_RECORD:
            print("%s dir %o %d:%d" % (path, mode & 0o7777, owner, group))
            continue
        links = special if struct.unpack_from(">H", data, 2)[0] & FLAG_HAS_LINK_CHAIN else 1
        size = data_size(volume, data)
        if mode & S_IFMT == stat.S_IFLNK:
            print("%s link %s" % (path, file_data(volume, data).decode("utf-8", "replace")))
        else:
            print("%s file %d %o %d:%d links=%d" % (path, size, mode & 0o7777, owner, group, links))


def cat(image, path):
    volume = Volume(image)
    for found, data in walk(volume):
        if found == path:
            sys.stdout.buffer.write(file_data(volume, data))
            return
    raise SystemExit("%s: not found" % path)


# --- check ------------------------------------------------------------------------

class Checker:
    def __init__(self, image):
        self.volume = Volume(image)
        self.problems = []

    def problem(self, text):
        self.problems.append(text)

    def check_tree(self, tree):
        volume = self.volume
        size = tree.node_size
        data = tree.raw
        name = {EXTENTS_ID: "extents", CATALOG_ID: "catalog", ATTRIBUTES_ID: "attributes"}[tree.kind]
        total = len(data) // size
        if tree.total_nodes != total:
            self.problem("%s: header says %d nodes, the file holds %d" % (name, tree.total_nodes, total))
        used = {0}
        leaves = []

        def visit(node, height, low_key):
            if node in used:
                self.problem("%s: node %d reached twice" % (name, node))
                return
            used.add(node)
            buffer = data[node * size:(node + 1) * size]
            forward, backward, kind, node_height, count, _ = struct.unpack_from(">IIbBHH", buffer)
            if node_height != height:
                self.problem("%s: node %d has height %d, expected %d" % (name, node, node_height, height))
            expected_kind = -1 if height == 1 else 0
            if kind != expected_kind:
                self.problem("%s: node %d has kind %d" % (name, node, kind))
                return
            records, offsets = node_records(buffer, size)
            if offsets[0] != 14 or offsets != sorted(offsets) or offsets[-1] > size - 2 * (count + 1):
                self.problem("%s: node %d has bad record offsets" % (name, node))
                return
            keys = []
            for record in records:
                key, rest = split_record(record, kind == 0, tree)
                keys.append((key, rest))
            for (a, _), (b, _) in zip(keys, keys[1:]):
                if volume.compare_keys(tree, a, b) >= 0:
                    self.problem("%s: node %d keys out of order" % (name, node))
            if keys and low_key is not None and volume.compare_keys(tree, keys[0][0], low_key) != 0:
                self.problem("%s: node %d's first key is not its index key" % (name, node))
            if height == 1:
                leaves.append(node)
                return
            for key, rest in keys:
                child = struct.unpack_from(">I", rest)[0]
                visit(child, height - 1, key[:2 + struct.unpack_from(">H", key)[0]] if tree.attributes & 4 else key)

        if tree.depth:
            visit(tree.root, tree.depth, None)
        if leaves:
            if leaves[0] != tree.first_leaf or leaves[-1] != tree.last_leaf:
                self.problem("%s: first or last leaf wrong in the header" % name)
            for index, node in enumerate(leaves):
                forward, backward = struct.unpack_from(">II", data, node * size)
                if forward != (leaves[index + 1] if index + 1 < len(leaves) else 0) or \
                        backward != (leaves[index - 1] if index > 0 else 0):
                    self.problem("%s: leaf %d's links are wrong" % (name, node))
        if len(tree.records) != tree.header_leaf_records:
            self.problem("%s: header says %d leaf records, there are %d" % (name, tree.header_leaf_records,
                                                                           len(tree.records)))
        header_node = data[:size]
        map_bits = header_node[248:size - 8]
        for node in range(total):
            marked = bool(map_bits[node >> 3] & (0x80 >> (node & 7))) if node < len(map_bits) * 8 else False
            if marked != (node in used):
                self.problem("%s: node %d is %s in the map" % (name, node, "marked" if marked else "unmarked"))
            if not marked and any(data[node * size:(node + 1) * size]):
                self.problem("%s: free node %d is not zeroed" % (name, node))
        if tree.free_nodes != total - len(used):
            self.problem("%s: header says %d free nodes, there are %d" % (name, tree.free_nodes, total - len(used)))

    def check_catalog(self):
        volume = self.volume
        records = {}
        threads = {}
        for key, data in volume.catalog.records:
            parent, units = parse_catalog_key(key)
            kind = struct.unpack_from(">h", data)[0]
            if kind in (FOLDER_THREAD, FILE_THREAD):
                if units:
                    self.problem("thread with a name: %d" % parent)
                _, _, thread_parent, count = struct.unpack_from(">hhIH", data)
                threads[parent] = (kind, thread_parent, list(struct.unpack_from(">%dH" % count, data, 10)))
            elif kind in (FOLDER_RECORD, FILE_RECORD):
                cnid = struct.unpack_from(">I", data, 8)[0]
                if cnid in records:
                    self.problem("ID %d used twice" % cnid)
                records[cnid] = (kind, parent, units, data)
            else:
                self.problem("record of unknown type %d" % kind)
        files = folders = 0
        valence = {}
        folder_count = {}
        highest = 0
        for cnid, (kind, parent, units, data) in records.items():
            highest = max(highest, cnid)
            thread = threads.get(cnid)
            expected = FOLDER_THREAD if kind == FOLDER_RECORD else FILE_THREAD
            if thread is None or thread[0] != expected or thread[1] != parent or thread[2] != units:
                self.problem("ID %d (%s): thread missing or wrong" % (cnid, text_of(units)))
            if kind == FILE_RECORD:
                files += 1
                if not struct.unpack_from(">H", data, 2)[0] & FLAG_THREAD_EXISTS:
                    self.problem("file %d lacks the thread flag" % cnid)
            elif cnid != ROOT_ID:
                folders += 1
                folder_count[parent] = folder_count.get(parent, 0) + 1
            if cnid != ROOT_ID:
                valence[parent] = valence.get(parent, 0) + 1
                if parent not in records or records[parent][0] != FOLDER_RECORD:
                    self.problem("ID %d's parent %d is not a folder" % (cnid, parent))
        for cnid in threads:
            if cnid not in records:
                self.problem("thread of missing ID %d" % cnid)
        for cnid, (kind, parent, units, data) in records.items():
            if kind != FOLDER_RECORD:
                continue
            stored = struct.unpack_from(">I", data, 4)[0]
            if stored != valence.get(cnid, 0):
                self.problem("folder %d (%s): valence %d, holds %d" % (cnid, text_of(units), stored,
                                                                      valence.get(cnid, 0)))
            if struct.unpack_from(">H", data, 2)[0] & FLAG_HAS_FOLDER_COUNT:
                stored = struct.unpack_from(">I", data, 84)[0]
                if stored != folder_count.get(cnid, 0):
                    self.problem("folder %d: folder count %d, holds %d" % (cnid, stored, folder_count.get(cnid, 0)))
        if volume.h32(32) != files:
            self.problem("volume header: %d files, the catalog holds %d" % (volume.h32(32), files))
        if volume.h32(36) != folders:
            self.problem("volume header: %d folders, the catalog holds %d" % (volume.h32(36), folders))
        if volume.h32(64) <= highest:
            self.problem("volume header: next ID %d, but %d is used" % (volume.h32(64), highest))
        self.records = records
        self.check_links(records)

    def check_links(self, records):
        volume = self.volume
        links = {}
        for cnid, (kind, parent, units, data) in records.items():
            if kind == FILE_RECORD and struct.unpack_from(">II", data, 48) == (0x686C6E6B, 0x6866732B):
                inode = struct.unpack_from(">I", data, 44)[0]
                links.setdefault(inode, []).append((cnid, data))
        file_link_folder = volume.find_record(ROOT_ID, [0, 0, 0, 0] + units_of(FILE_LINK_FOLDER[4:]))
        folder_id = struct.unpack_from(">I", file_link_folder[1], 8)[0] if file_link_folder else None
        for cnid, (kind, parent, units, data) in records.items():
            if kind != FILE_RECORD or parent != folder_id:
                continue
            name = text_of(units)
            if not name.startswith("iNode"):
                continue
            number = int(name[5:])
            found = links.pop(number, [])
            count = struct.unpack_from(">I", data, 44)[0]
            if count != len(found):
                self.problem("inode %s: link count %d, %d links" % (name, count, len(found)))
            if not found:
                continue
            if struct.unpack_from(">H", data, 2)[0] & FLAG_HAS_LINK_CHAIN:
                by_id = {link_id: link for link_id, link in found}
                first = struct.unpack_from(">I", data, 4)[0]
                seen = []
                current, previous = first, 0
                while current and current in by_id and len(seen) <= len(found):
                    link = by_id[current]
                    if struct.unpack_from(">I", link, 32)[0] != previous:
                        self.problem("link %d: wrong previous link" % current)
                    seen.append(current)
                    previous, current = current, struct.unpack_from(">I", link, 36)[0]
                if sorted(seen) != sorted(by_id) or current != 0:
                    self.problem("inode %s: link chain broken" % name)
        for inode in links:
            self.problem("links to missing inode %d" % inode)

    def check_attributes(self):
        if self.volume.attributes is None:
            return
        for key, data in self.volume.attributes.records:
            file_id, name, start = parse_attribute_key(key)
            if file_id not in self.records:
                self.problem("attribute %s of missing ID %d" % (name, file_id))

    def check_allocation(self):
        volume = self.volume
        owner = {}

        def claim(start, count, what):
            for block in range(start, start + count):
                if block >= volume.total_blocks:
                    self.problem("%s: block %d past the end" % (what, block))
                    return
                if block in owner:
                    self.problem("block %d used by %s and %s" % (block, owner[block], what))
                owner[block] = what

        claim(0, 1, "volume header")
        claim(volume.total_blocks - 1, 1, "alternate header")
        for file_id, offset in ((ALLOCATION_ID, 112), (EXTENTS_ID, 192), (CATALOG_ID, 272),
                                (ATTRIBUTES_ID, 352), (STARTUP_ID, 432)):
            fork = parse_fork(volume.header, offset)
            extents = volume.fork_extents(file_id, 0, fork)
            self.check_fork_extents("file %d" % file_id, fork, extents)
            for start, count in extents:
                claim(start, count, "file %d" % file_id)
        if volume.h32(12):
            claim(volume.h32(12), 1, "journal info block")
        for cnid, (kind, parent, units, data) in self.records.items():
            if kind != FILE_RECORD:
                continue
            for fork_type, offset in ((0, 88), (0xFF, 168)):
                fork = parse_fork(data, offset)
                extents = volume.fork_extents(cnid, fork_type, fork)
                self.check_fork_extents("file %d" % cnid, fork, extents)
                name = text_of(units)
                for start, count in extents:
                    if name == JOURNAL_NAME and parent == ROOT_ID:
                        continue
                    if name == JOURNAL_INFO_NAME and parent == ROOT_ID:
                        continue
                    claim(start, count, "file %d (%s)" % (cnid, name))
        if volume.h32(12):
            info = volume.read(volume.h32(12) * volume.block_size, 52)
            offset, size = struct.unpack_from(">QQ", info, 36)
            claim(offset // volume.block_size, size // volume.block_size, "journal")
        if volume.attributes is not None:
            for key, data in volume.attributes.records:
                record_type = struct.unpack_from(">I", data)[0]
                if record_type in (0x20, 0x30):
                    extents = parse_fork(data, 8)[3] if record_type == 0x20 else [
                        struct.unpack_from(">II", data, 8 + 8 * i) for i in range(8)]
                    for start, count in extents:
                        if count:
                            claim(start, count, "attribute of %d" % parse_attribute_key(key)[0])
        free = 0
        for block in range(volume.total_blocks):
            used = bool(volume.block_used(block))
            if used != (block in owner):
                self.problem("block %d is %s in the bitmap" % (block, "used" if used else "free"))
            free += not used
        if free != volume.h32(48):
            self.problem("volume header: %d free blocks, the bitmap has %d" % (volume.h32(48), free))
        for key, data in volume.extents_tree.records:
            _, fork_type, _, file_id, start = struct.unpack_from(">HBBII", key)
            if file_id >= FIRST_USER_ID and file_id not in self.records:
                self.problem("overflow extents of missing ID %d" % file_id)

    def check_fork_extents(self, what, fork, extents):
        size, clump, total, _ = fork
        mapped = sum(count for _, count in extents)
        if mapped != total:
            self.problem("%s: %d blocks mapped, %d recorded" % (what, mapped, total))
        if size > total * self.volume.block_size:
            self.problem("%s: size %d past its blocks" % (what, size))

    def check_volume(self):
        volume = self.volume
        attributes = volume.h32(4)
        if not attributes & UNMOUNTED_BIT:
            self.problem("volume not marked unmounted")
        if attributes & INCONSISTENT_BIT:
            self.problem("volume marked inconsistent")
        alternate = volume.read(volume.device_size - 1024, 512)
        if alternate[:2] not in (b"H+", b"HX"):
            self.problem("no alternate volume header")
        if attributes & JOURNALED_BIT and volume.h32(12):
            info = volume.read(volume.h32(12) * volume.block_size, 52)
            if not struct.unpack_from(">I", info)[0] & 4:
                offset = struct.unpack_from(">Q", info, 36)[0]
                jheader = volume.read(offset, 44)
                little = struct.unpack_from("<I", jheader)[0] == 0x4A4E4C78
                order = "<" if little else ">"
                magic, endian, start, end = struct.unpack_from(order + "IIQQ", jheader)
                if start != end:
                    self.problem("journal not empty")
                header = bytearray(jheader)
                stored = struct.unpack_from(order + "I", header, 36)[0]
                struct.pack_into(order + "I", header, 36, 0)
                if journal_checksum(header) != stored:
                    self.problem("journal header checksum wrong")

    def run(self):
        self.check_volume()
        for tree in (self.volume.extents_tree, self.volume.catalog, self.volume.attributes):
            if tree is not None:
                self.check_tree(tree)
        self.check_catalog()
        self.check_attributes()
        self.check_allocation()
        for text in self.problems[:50]:
            print("problem:", text)
        if self.problems:
            raise SystemExit(1)
        print("ok")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("format")
    command.add_argument("image")
    command.add_argument("size", type=int)
    command.add_argument("--hfsx", action="store_true")
    command.add_argument("--case-sensitive", action="store_true")
    command.add_argument("--journal", action="store_true")
    command.add_argument("--label", default="Untitled")
    command.add_argument("--block-size", type=int, default=4096)
    command.add_argument("--node-size", type=int, default=4096)
    command = commands.add_parser("populate")
    command.add_argument("image")
    command.add_argument("source")
    command.add_argument("--owner", default="501:20")
    command.add_argument("--compress", action="append", default=[])
    command.add_argument("--fragment", action="append", default=[])
    command.add_argument("--leaf-records", type=int)
    command.add_argument("--in-journal", action="store_true")
    command = commands.add_parser("ls")
    command.add_argument("image")
    command = commands.add_parser("cat")
    command.add_argument("image")
    command.add_argument("path")
    command = commands.add_parser("set-attributes")
    command.add_argument("image")
    command.add_argument("set")
    command.add_argument("clear")
    command = commands.add_parser("check")
    command.add_argument("image")
    arguments = parser.parse_args()
    if arguments.command == "format":
        format_volume(arguments.image, arguments.size, arguments.hfsx or arguments.case_sensitive,
                      arguments.case_sensitive, arguments.journal, arguments.label, arguments.block_size,
                      arguments.node_size)
    elif arguments.command == "populate":
        owner = tuple(int(part) for part in arguments.owner.split(":"))
        compress = {}
        for item in arguments.compress:
            kind, path = item.split(":", 1)
            compress[os.path.normpath(path)] = kind
        populate(arguments.image, arguments.source, owner, compress,
                 {os.path.normpath(path) for path in arguments.fragment}, arguments.leaf_records,
                 arguments.in_journal)
    elif arguments.command == "ls":
        list_volume(arguments.image)
    elif arguments.command == "cat":
        cat(arguments.image, arguments.path)
    elif arguments.command == "set-attributes":
        volume = Volume(arguments.image, writable=True)
        value = (volume.h32(4) | int(arguments.set, 16)) & ~int(arguments.clear, 16)
        struct.pack_into(">I", volume.header, 4, value)
        volume.write_header()
    elif arguments.command == "check":
        Checker(arguments.image).run()


if __name__ == "__main__":
    main()
