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

"""APFS containers for the kernel's APFS driver tests, written from
Apple's "Apple File System Reference": one checkpoint, a space manager
with its internal pool, an object map, and one or more volumes, each
with a file-system tree built from a folder of the host.

    apfs-tool.py build IMAGE SIZE_MIB --volume label=NAME,source=DIR[,role=data][,case=sensitive]
                                               [,normalization=sensitive][,encrypted=1] [--volume ...]
                 [--compress KIND:PATH] [--sparse PATH] [--clone COPY=ORIGINAL]
                 [--xattr PATH:NAME:VALUE] [--fragment PATH]

The options after the volumes apply to the first volume's files (paths
relative to its folder). --sparse leaves every 4096-byte block of zeros
of the file unwritten (a hole), --clone adds COPY sharing ORIGINAL's
blocks, --fragment writes the file's blocks apart (one extent each),
--compress stores it the Mac's compressed ways (scripts/apple_compression.py).
A volume both case- and normalization-sensitive keeps its directory
entries without name hashes. An "encrypted" volume is only flagged so (its files are not encrypted):
for the driver's refusal. Files with several links (in the folder) become
hard links. Containers of up to 128 MiB (one chunk of the space manager).

The result passes apfsck (apfsprogs) where nothing is flagged encrypted.
"""

import argparse
import hashlib
import os
import stat
import struct
import sys
import time
import unicodedata

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import apple_compression  # noqa: E402

BLOCK = 4096
CHUNK_BLOCKS = BLOCK * 8

OBJ_VIRTUAL = 0
OBJ_EPHEMERAL = 0x80000000
OBJ_PHYSICAL = 0x40000000
TYPE_NX_SUPERBLOCK = 1
TYPE_BTREE = 2
TYPE_BTREE_NODE = 3
TYPE_SPACEMAN = 5
TYPE_SPACEMAN_CIB = 7
TYPE_FREE_QUEUE = 9
TYPE_OMAP = 0x0B
TYPE_CHECKPOINT_MAP = 0x0C
TYPE_FS = 0x0D
TYPE_FSTREE = 0x0E
TYPE_BLOCKREFTREE = 0x0F
TYPE_SNAPMETATREE = 0x10
TYPE_REAPER = 0x11

BTNODE_ROOT = 1
BTNODE_LEAF = 2
BTNODE_FIXED = 4
BTREE_ALLOW_GHOSTS = 4
BTREE_EPHEMERAL = 8
BTREE_PHYSICAL = 0x10
BTREE_KV_NONALIGNED = 0x40

APFS_TYPE_EXTENT = 2
APFS_TYPE_INODE = 3
APFS_TYPE_XATTR = 4
APFS_TYPE_SIBLING_LINK = 5
APFS_TYPE_DSTREAM_ID = 6
APFS_TYPE_FILE_EXTENT = 8
APFS_TYPE_DIR_REC = 9
APFS_TYPE_SIBLING_MAP = 12

INCOMPAT_CASE_INSENSITIVE = 1
INCOMPAT_NORMALIZATION_INSENSITIVE = 8
FEATURE_HARDLINK_MAP_RECORDS = 2
FS_UNENCRYPTED = 1
ROLES = {"none": 0, "system": 1, "user": 2, "recovery": 4, "vm": 8, "preboot": 0x10, "data": 0x40}

DREC_EXT_TYPE_SIBLING_ID = 1
INO_EXT_TYPE_NAME = 4
INO_EXT_TYPE_DSTREAM = 8
INO_EXT_TYPE_SPARSE_BYTES = 13
XF_DO_NOT_COPY = 2
XF_SYSTEM_FIELD = 0x20
XF_CHILDREN_INHERIT = 8
INODE_WAS_CLONED = 0x10
INODE_IS_SPARSE = 0x200
INODE_WAS_EVER_CLONED = 0x400
INODE_HAS_RSRC_FORK = 0x4000
INODE_NO_RSRC_FORK = 0x8000
XATTR_DATA_STREAM = 1
XATTR_DATA_EMBEDDED = 2
XATTR_FILE_SYSTEM_OWNED = 4
XATTR_MAX_EMBEDDED = 3804
DT = {"dir": 4, "file": 8, "link": 10, "fifo": 1, "socket": 12}
ROOT_INODE = 2
PRIVATE_INODE = 3
FIRST_INODE = 16
OWNER = 501
GROUP = 20

# The layout of the container's own objects (blocks).
DESC_BASE = 1
DESC_BLOCKS = 8
DATA_BASE = DESC_BASE + DESC_BLOCKS
DATA_BLOCKS = 160
OMAP_BLOCK = DATA_BASE + DATA_BLOCKS
OMAP_TREE_BLOCK = OMAP_BLOCK + 1
IP_BITMAP_BASE = OMAP_TREE_BLOCK + 1
IP_BITMAP_BLOCKS = 16
IP_BASE = IP_BITMAP_BASE + IP_BITMAP_BLOCKS
IP_BLOCKS = 6
FIRST_FREE = IP_BASE + IP_BLOCKS
XID = 1


def fletcher64(data):
    """The checksum of an object (Fletcher-64 over 32-bit words; the
    first eight bytes, the checksum itself, left out)."""
    total1 = total2 = 0
    for (word,) in struct.iter_unpack("<I", data[8:]):
        total1 = (total1 + word) % 0xFFFFFFFF
        total2 = (total2 + total1) % 0xFFFFFFFF
    check1 = 0xFFFFFFFF - ((total1 + total2) % 0xFFFFFFFF)
    check2 = 0xFFFFFFFF - ((total1 + check1) % 0xFFFFFFFF)
    return struct.pack("<II", check1, check2)


def finish_object(block, oid, kind, subtype=0, xid=XID):
    block = bytearray(block)
    struct.pack_into("<QQII", block, 8, oid, xid, kind, subtype)
    block[0:8] = fletcher64(block)
    return bytes(block)


def stable_uuid(text):
    return hashlib.sha256(text.encode()).digest()[:16]


# --- Names ------------------------------------------------------------------

CRC32C = []
for _byte in range(256):
    _value = _byte
    for _bit in range(8):
        _value = (_value >> 1) ^ 0x82F63B78 if _value & 1 else _value >> 1
    CRC32C.append(_value)


def name_hash(name, case_insensitive):
    """The directory record hash: CRC-32C (no final complement) of the
    name's UTF-32 code points after NFD (and case folding)."""
    text = unicodedata.normalize("NFD", name)
    if case_insensitive:
        text = unicodedata.normalize("NFD", text.casefold())
    crc = 0xFFFFFFFF
    for byte in text.encode("utf-32-le"):
        crc = (crc >> 8) ^ CRC32C[(crc ^ byte) & 0xFF]
    return crc & 0x3FFFFF


# --- B-trees ------------------------------------------------------------------

def node_bytes(entries, level, is_root, fixed, info, total_keys=0, total_nodes=1, longest=None):
    """A B-tree node holding ENTRIES (key, value) in order. FIXED is
    (key size, value size) for fixed-size trees (omaps); INFO the tree's
    btree_info_fixed values when the node is the root."""
    node = bytearray(BLOCK)
    flags = (BTNODE_ROOT if is_root else 0) | (BTNODE_LEAF if level == 0 else 0) | (BTNODE_FIXED if fixed else 0)
    end = BLOCK - (40 if is_root else 0)
    entry_size = 4 if fixed else 8
    if fixed:
        # Trees of fixed-size records hold a table for every record a
        # node could take (index values are object ids).
        key_size, value_size = fixed if level == 0 else (fixed[0], 8)
        toc_length = (BLOCK - 56) // (key_size + value_size + 4) * 4
    else:
        toc_length = (max(len(entries), 1) * entry_size + 63) // 64 * 64
    key_start = 56 + toc_length
    key_offset = 0
    value_offset = 0
    for index, (key, value) in enumerate(entries):
        node[key_start + key_offset:key_start + key_offset + len(key)] = key
        value_offset += len(value)
        node[end - value_offset:end - value_offset + len(value)] = value
        if fixed:
            struct.pack_into("<HH", node, 56 + 4 * index, key_offset, value_offset)
        else:
            struct.pack_into("<HHHH", node, 56 + 8 * index, key_offset, len(key), value_offset, len(value))
        key_offset += len(key)
    free_start = key_offset
    free_length = end - value_offset - key_start - key_offset
    assert free_length >= 0, "node overflow"
    struct.pack_into("<HHIHHHHHHHH", node, 32, flags, level, len(entries), 0, toc_length, free_start,
                     free_length, 0xFFFF, 0, 0xFFFF, 0)
    if is_root:
        tree_flags, key_size, value_size = info
        if longest is None:
            longest = (max((len(key) for key, _ in entries), default=0),
                       max((len(value) for _, value in entries), default=0))
        longest_key, longest_value = (info[1], info[2]) if fixed else longest
        struct.pack_into("<IIIIIIQQ", node, BLOCK - 40, tree_flags, BLOCK, key_size, value_size, longest_key,
                         longest_value, total_keys, total_nodes)
    return node


def node_room(fixed, root):
    return BLOCK - 56 - (40 if root else 0)


def entry_cost(key, value, fixed):
    return len(key) + len(value) + (4 if fixed else 8)


def split_entries(entries, fixed, root_possible):
    """Groups of entries, each filling a node."""
    groups, current, used = [], [], 64
    limit = node_room(fixed, False) - 64
    for entry in entries:
        cost = entry_cost(*entry, fixed)
        if current and used + cost > limit:
            groups.append(current)
            current, used = [], 64
        current.append(entry)
        used += cost
    groups.append(current)
    return groups


class Allocator:
    def __init__(self, block_count):
        self.block_count = block_count
        self.used = set(range(0, FIRST_FREE))
        self.next = FIRST_FREE

    def take(self, count=1, spread=False):
        """COUNT blocks in a row (or apart: one block, one gap)."""
        if spread:
            blocks = []
            for _ in range(count):
                blocks.append(self.take(1)[0])
                self.next += 1
            return blocks
        start = self.next
        assert start + count <= self.block_count - 1, "container full"
        self.next += count
        blocks = list(range(start, start + count))
        self.used.update(blocks)
        return blocks


def write_tree(image, allocator, entries, fixed, info, kind_subtype, virtual=None, owner_count=None):
    """Writes a B-tree of ENTRIES (sorted). VIRTUAL, if given, is a function
    that names each node (virtual object id) and maps it; else nodes are
    physical. Returns the root's object id."""
    tree_flags = info[0]
    subtype = kind_subtype
    levels = [split_entries(entries, fixed, True)]
    # Index levels until one node holds them.
    node_ids = []
    level_nodes = []
    current = levels[0]
    level = 0
    total_nodes = 0
    while True:
        names = []
        is_root = len(current) == 1
        built = []
        for group in current:
            block = allocator.take()[0]
            if owner_count is not None:
                owner_count[0] += 1
            oid = virtual(block) if virtual else block
            names.append((group[0][0] if group else b"", oid, block, group))
        level_nodes.append((level, names))
        total_nodes += len(names)
        if is_root:
            break
        index_entries = [(first_key, struct.pack("<Q", oid)) for first_key, oid, _, _ in names]
        current = split_entries(index_entries, fixed and False, False)
        level += 1
    for level, names in level_nodes:
        is_root = level == len(level_nodes) - 1
        for first_key, oid, block, group in names:
            index_fixed = fixed if level == 0 else fixed
            longest = (max((len(key) for key, _ in entries), default=0),
                       max((len(value) for _, value in entries), default=0))
            node = node_bytes(group, level, is_root, index_fixed, info, len(entries), total_nodes, longest)
            storage = OBJ_VIRTUAL if virtual else OBJ_PHYSICAL
            kind = (TYPE_BTREE if is_root else TYPE_BTREE_NODE) | storage
            image.put(block, finish_object(node, oid, kind, subtype))
    return level_nodes[-1][1][0][1]


# --- The file system tree --------------------------------------------------------

def j_key(object_id, kind):
    return struct.pack("<Q", (kind << 60) | object_id)


def xfields(fields):
    """An xf_blob of (type, flags, data) fields."""
    if not fields:
        return b""
    header = struct.pack("<HH", len(fields), 0)
    descriptors = b"".join(struct.pack("<BBH", kind, flags, len(data)) for kind, flags, data in fields)
    payload = b"".join(data + bytes(-len(data) % 8) for _, _, data in fields)
    return struct.pack("<HH", len(fields), len(payload)) + descriptors + payload


def dstream_bytes(size, allocated):
    return struct.pack("<QQQQQ", size, allocated, 0, size, 0)


class VolumeBuilder:
    def __init__(self, image, allocator, settings, index, options):
        self.image = image
        self.allocator = allocator
        self.settings = settings
        self.index = index
        self.options = options
        self.case_insensitive = settings.get("case", "insensitive") != "sensitive"
        # Names hashed in directory entries: all volumes but the
        # case- and normalization-sensitive ones.
        self.hashed = self.case_insensitive or settings.get("normalization", "insensitive") != "sensitive"
        self.records = []
        self.next_id = FIRST_INODE
        self.counts = {"files": 0, "dirs": 0, "links": 0, "other": 0}
        self.extents = []          # (physical block, count, owner dstream, references)
        self.blocks_used = [0]
        self.now = int(time.time()) * 1000000000

    def new_id(self):
        value = self.next_id
        self.next_id += 1
        return value

    def add(self, key, value):
        self.records.append((key, value))

    def inode(self, inode_id, parent, name, mode, children_or_links, fields=(), private_id=None, flags=INODE_NO_RSRC_FORK,
              bsd_flags=0, uncompressed=0, owner=OWNER, group=GROUP, times=None):
        when = times or self.now
        value = struct.pack("<QQQQQQQiIIIIIHHQ", parent, private_id or inode_id, when, when, when, when, flags,
                            children_or_links, 0, 0, bsd_flags, owner, group, mode, 0, uncompressed)
        name_field = (INO_EXT_TYPE_NAME, XF_DO_NOT_COPY, name.encode() + b"\0")
        value += xfields(sorted([name_field] + list(fields), key=lambda field: field[0]))
        self.add(j_key(inode_id, APFS_TYPE_INODE), value)

    def drec(self, parent, name, target, kind, sibling=None):
        encoded = name.encode() + b"\0"
        if self.hashed:
            field = (name_hash(name, self.case_insensitive) << 10) | len(encoded)
            key = j_key(parent, APFS_TYPE_DIR_REC) + struct.pack("<I", field) + encoded
        else:
            key = j_key(parent, APFS_TYPE_DIR_REC) + struct.pack("<H", len(encoded)) + encoded
        value = struct.pack("<QQH", target, self.now, DT[kind])
        if sibling is not None:
            # A hard link's entry names its sibling link.
            value += xfields([(DREC_EXT_TYPE_SIBLING_ID, 0, struct.pack("<Q", sibling))])
        self.add(key, value)

    def xattr(self, inode_id, name, value, flags=0, stream=False):
        """An extended attribute: embedded when small, unless STREAM (a
        resource fork is always a stream)."""
        encoded = name.encode() + b"\0"
        key = j_key(inode_id, APFS_TYPE_XATTR) + struct.pack("<H", len(encoded)) + encoded
        if len(value) <= XATTR_MAX_EMBEDDED and not stream:
            self.add(key, struct.pack("<HH", XATTR_DATA_EMBEDDED | flags, len(value)) + value)
            return False
        stream_id = self.new_id()
        allocated = self.store(stream_id, value, for_xattr=True)
        record = struct.pack("<Q", stream_id) + dstream_bytes(len(value), allocated)
        self.add(key, struct.pack("<HH", XATTR_DATA_STREAM | flags, len(record)) + record)
        return True

    def store(self, stream_id, data, sparse=False, spread=False, share=None, for_xattr=False):
        """Writes DATA as the stream STREAM_ID's extents; the bytes its
        extents cover (holes too). SHARE: the extents of another stream
        to reuse (a clone)."""
        if not for_xattr:
            # (A stream of an extended attribute has no record of its own.)
            self.add(j_key(stream_id, APFS_TYPE_DSTREAM_ID), struct.pack("<I", 1))
        if share is not None:
            for logical, length, physical, extent in share:
                self.add(j_key(stream_id, APFS_TYPE_FILE_EXTENT) + struct.pack("<Q", logical),
                         struct.pack("<QQQ", length, physical, 0))
                if extent is not None:
                    extent[3] += 1
            return sum(length for _, length, _, _ in share)
        blocks = (len(data) + BLOCK - 1) // BLOCK
        layout = []
        index = 0
        while index < blocks:
            piece = data[index * BLOCK:(index + 1) * BLOCK]
            if sparse and piece.count(0) == len(piece):
                start = index
                while index < blocks and data[index * BLOCK:(index + 1) * BLOCK].count(0) == len(
                        data[index * BLOCK:(index + 1) * BLOCK]):
                    index += 1
                layout.append((start, index - start, None))
                continue
            start = index
            if spread:
                index += 1
            else:
                while index < blocks and not (sparse and data[index * BLOCK:(index + 1) * BLOCK].count(0) == len(
                        data[index * BLOCK:(index + 1) * BLOCK])):
                    index += 1
            layout.append((start, index - start, True))
        allocated = 0
        stored = []
        for start, count, written in layout:
            allocated += count * BLOCK
            if not written:
                stored.append((start * BLOCK, count * BLOCK, 0, None))
                continue
            physical = self.allocator.take(count)
            self.blocks_used[0] += count
            for offset, block in enumerate(physical):
                chunk = data[(start + offset) * BLOCK:(start + offset + 1) * BLOCK]
                self.image.put(block, chunk + bytes(BLOCK - len(chunk)))
            extent = [physical[0], count, stream_id, 1]
            self.extents.append(extent)
            stored.append((start * BLOCK, count * BLOCK, physical[0], extent))
        # Holes are extents too (at block zero).
        for logical, length, physical, _ in stored:
            self.add(j_key(stream_id, APFS_TYPE_FILE_EXTENT) + struct.pack("<Q", logical),
                     struct.pack("<QQQ", length, physical, 0))
        self.streams[stream_id] = stored
        return allocated

    def populate(self, source):
        self.streams = {}
        self.files = {}
        self.pending_dirs = []
        self.inode(PRIVATE_INODE, 1, "private-dir", stat.S_IFDIR | 0o755, 0)
        self.drec(1, "root", ROOT_INODE, "dir")
        self.drec(1, "private-dir", PRIVATE_INODE, "dir")
        children = {ROOT_INODE: 0, PRIVATE_INODE: 0}
        folders = {".": ROOT_INODE}
        links = {}
        by_path = {}
        clones = dict(item.split("=", 1) for item in self.options.get("clone", []))
        if source:
            for directory, subfolders, files in os.walk(source):
                subfolders.sort()
                relative = os.path.relpath(directory, source)
                parent = folders[relative]
                for name in sorted(subfolders) + sorted(files):
                    path = os.path.join(directory, name)
                    relative_path = os.path.normpath(os.path.join(relative, name))
                    info = os.lstat(path)
                    children[parent] += 1
                    if stat.S_ISDIR(info.st_mode):
                        inode_id = self.new_id()
                        folders[relative_path] = inode_id
                        children[inode_id] = 0
                        self.pending_dirs.append((inode_id, parent, name, info))
                        self.drec(parent, name, inode_id, "dir")
                        self.counts["dirs"] += 1
                    elif stat.S_ISLNK(info.st_mode):
                        inode_id = self.new_id()
                        self.inode(inode_id, parent, name, stat.S_IFLNK | 0o755, 1)
                        self.xattr(inode_id, "com.apple.fs.symlink", os.readlink(path).encode() + b"\0",
                                   XATTR_FILE_SYSTEM_OWNED)
                        self.drec(parent, name, inode_id, "link")
                        self.counts["links"] += 1
                    elif info.st_nlink > 1:
                        key = (info.st_dev, info.st_ino)
                        if key not in links:
                            links[key] = (self.new_id(), path, relative_path, [], info)
                            self.counts["files"] += 1
                        inode_id = links[key][0]
                        sibling = self.new_id()
                        links[key][3].append((sibling, parent, name))
                        self.drec(parent, name, inode_id, "file", sibling)
                    else:
                        inode_id = self.new_id()
                        with open(path, "rb") as file:
                            data = file.read()
                        by_path[relative_path] = inode_id
                        self.add_file(inode_id, parent, name, relative_path, data, info)
                        self.drec(parent, name, inode_id, "file")
                        self.counts["files"] += 1
            for copy, original in clones.items():
                parent_path = os.path.dirname(copy) or "."
                parent = folders[parent_path]
                original_id = by_path[os.path.normpath(original)]
                inode_id = self.new_id()
                children[parent] += 1
                size, stored = self.files[original_id]
                self.add_clone(inode_id, parent, os.path.basename(copy), size, stored, original_id)
                self.drec(parent, os.path.basename(copy), inode_id, "file")
                self.counts["files"] += 1
        for inode_id, parent, name, info in self.pending_dirs:
            self.inode(inode_id, parent, name, stat.S_IFDIR | (info.st_mode & 0o7777), children[inode_id])
        self.inode_children = children
        for inode_id, path, relative_path, siblings, info in links.values():
            with open(path, "rb") as file:
                data = file.read()
            first_parent, first_name = siblings[0][1], siblings[0][2]
            self.add_file(inode_id, first_parent, first_name, relative_path, data, info, link_count=len(siblings))
            for sibling, parent, name in siblings:
                encoded = name.encode() + b"\0"
                self.add(j_key(inode_id, APFS_TYPE_SIBLING_LINK) + struct.pack("<Q", sibling),
                         struct.pack("<QH", parent, len(encoded)) + encoded)
                self.add(j_key(sibling, APFS_TYPE_SIBLING_MAP), struct.pack("<Q", inode_id))
        self.inode(ROOT_INODE, 1, "root", stat.S_IFDIR | 0o755, children[ROOT_INODE])

    def add_file(self, inode_id, parent, name, relative_path, data, info, link_count=1):
        compress = self.options.get("compress", {}).get(relative_path)
        mode = stat.S_IFREG | (info.st_mode & 0o7777)
        flags = INODE_NO_RSRC_FORK
        fields = []
        bsd_flags = 0
        uncompressed = 0
        if compress:
            value, resource = apple_compression.compress_file(compress, data)
            bsd_flags = 0x20
            if resource is not None:
                flags = INODE_HAS_RSRC_FORK
            self.xattr(inode_id, "com.apple.decmpfs", value)
            if resource is not None:
                self.xattr(inode_id, "com.apple.ResourceFork", resource, stream=True)
            self.files[inode_id] = (0, [])
        elif data:
            sparse = relative_path in self.options.get("sparse", ())
            spread = relative_path in self.options.get("fragment", ())
            stream_id = inode_id
            allocated = self.store(stream_id, data, sparse=sparse, spread=spread)
            fields.append((INO_EXT_TYPE_DSTREAM, XF_SYSTEM_FIELD, dstream_bytes(len(data), allocated)))
            if sparse:
                flags |= INODE_IS_SPARSE
                holes = sum(length for _, length, physical, _ in self.streams[stream_id] if not physical)
                fields.append((INO_EXT_TYPE_SPARSE_BYTES, XF_SYSTEM_FIELD | XF_CHILDREN_INHERIT, struct.pack("<Q", holes)))
            self.files[inode_id] = (len(data), self.streams[stream_id])
        else:
            self.files[inode_id] = (0, [])
        for xattr in self.options.get("xattr", []):
            path, attribute, text = xattr.split(":", 2)
            if os.path.normpath(path) == relative_path:
                self.xattr(inode_id, attribute, text.encode())
        self.inode(inode_id, parent, name, mode, link_count, fields, flags=flags, bsd_flags=bsd_flags,
                   uncompressed=uncompressed)

    def add_clone(self, inode_id, parent, name, size, stored, original_id):
        allocated = self.store(inode_id, b"", share=stored)
        fields = [(INO_EXT_TYPE_DSTREAM, XF_SYSTEM_FIELD, dstream_bytes(size, allocated))]
        self.inode(inode_id, parent, name, stat.S_IFREG | 0o644, 1, fields,
                   flags=INODE_NO_RSRC_FORK | INODE_WAS_CLONED | INODE_WAS_EVER_CLONED)
        # The original was cloned too.
        for index, (key, value) in enumerate(self.records):
            if key == j_key(original_id, APFS_TYPE_INODE):
                value = bytearray(value)
                internal = struct.unpack_from("<Q", value, 48)[0] | INODE_WAS_EVER_CLONED
                struct.pack_into("<Q", value, 48, internal)
                self.records[index] = (key, bytes(value))

    def sort_key(self, record):
        key = record[0]
        header = struct.unpack_from("<Q", key)[0]
        object_id, kind = header & ((1 << 60) - 1), header >> 60
        rest = key[8:]
        if kind == APFS_TYPE_DIR_REC and not self.hashed:
            secondary = (0, rest[2:])
        elif kind == APFS_TYPE_DIR_REC:
            field = struct.unpack_from("<I", rest)[0]
            secondary = (field >> 10, rest[4:])
        elif kind == APFS_TYPE_XATTR:
            secondary = (0, rest[2:])
        elif kind in (APFS_TYPE_FILE_EXTENT, APFS_TYPE_SIBLING_LINK):
            secondary = (struct.unpack_from("<Q", rest)[0], b"")
        else:
            secondary = (0, b"")
        return (object_id, kind) + secondary

    def write(self, container):
        self.populate(self.settings.get("source"))
        self.records.sort(key=self.sort_key)
        mapping = []

        def virtual(block):
            oid = container.new_oid()
            mapping.append((oid, block))
            return oid

        fs_root = write_tree(self.image, self.allocator, self.records, False,
                             (BTREE_KV_NONALIGNED, 0, 0), TYPE_FSTREE, virtual, self.blocks_used)
        extent_records = [(j_key(start, APFS_TYPE_EXTENT), struct.pack("<QQi", count | (1 << 60), owner, references))
                          for start, count, owner, references in sorted(self.extents)]
        extentref_root = write_tree(self.image, self.allocator, extent_records, False,
                                    (BTREE_PHYSICAL | BTREE_KV_NONALIGNED, 0, 0), TYPE_BLOCKREFTREE,
                                    None, self.blocks_used)
        snap_root = write_tree(self.image, self.allocator, [], False,
                               (BTREE_PHYSICAL | BTREE_KV_NONALIGNED, 0, 0), TYPE_SNAPMETATREE, None,
                               self.blocks_used)
        omap_entries = [(struct.pack("<QQ", oid, XID), struct.pack("<IIQ", 0, BLOCK, block))
                        for oid, block in sorted(mapping)]
        omap_tree = write_tree(self.image, self.allocator, omap_entries, (16, 16), (BTREE_PHYSICAL, 16, 16),
                               TYPE_OMAP, None, self.blocks_used)
        omap_block = self.allocator.take()[0]
        self.blocks_used[0] += 1
        omap = bytearray(BLOCK)
        struct.pack_into("<IIIIQQQQQ", omap, 32, 0, 0, OBJ_PHYSICAL | TYPE_BTREE, OBJ_PHYSICAL | TYPE_BTREE,
                         omap_tree, 0, 0, 0, 0)
        self.image.put(omap_block, finish_object(omap, omap_block, OBJ_PHYSICAL | TYPE_OMAP))
        superblock_block = self.allocator.take()[0]
        volume_oid = container.new_oid()
        container.map(volume_oid, superblock_block)
        incompat = 0
        if self.case_insensitive:
            incompat = INCOMPAT_CASE_INSENSITIVE
        elif self.hashed:
            incompat = INCOMPAT_NORMALIZATION_INSENSITIVE
        encrypted = self.settings.get("encrypted") == "1"
        sb = bytearray(BLOCK)
        struct.pack_into("<4sIQQQQQQQ", sb, 32, b"APSB", self.index, FEATURE_HARDLINK_MAP_RECORDS, 0, incompat,
                         0, 0, 0, self.blocks_used[0])
        struct.pack_into("<HHIIIHH", sb, 96, 5, 0, 0, 6, 0, 1, 0)
        struct.pack_into("<III", sb, 116, OBJ_VIRTUAL | TYPE_BTREE, OBJ_PHYSICAL | TYPE_BTREE,
                         OBJ_PHYSICAL | TYPE_BTREE)
        struct.pack_into("<QQQQQQQ", sb, 128, omap_block, fs_root, extentref_root, snap_root, 0, 0, self.next_id)
        struct.pack_into("<QQQQQQQ", sb, 184, self.counts["files"], self.counts["dirs"], self.counts["links"],
                         self.counts["other"], 0, 0, 0)
        label = self.settings.get("label", "Untitled")
        sb[240:256] = stable_uuid("volume " + label + str(self.index))
        struct.pack_into("<QQ", sb, 256, self.now, 0 if encrypted else FS_UNENCRYPTED)
        formatted = b"apfs-tool.py (FreePascalOS)"
        sb[272:272 + len(formatted)] = formatted
        struct.pack_into("<QQ", sb, 304, self.now, XID)
        name = label.encode()[:255]
        sb[704:704 + len(name)] = name
        struct.pack_into("<IH", sb, 960, 3, ROLES[self.settings.get("role", "none")])
        self.image.put(superblock_block, finish_object(sb, volume_oid, OBJ_VIRTUAL | TYPE_FS))
        return volume_oid


# --- The container ---------------------------------------------------------------------

class Image:
    def __init__(self, path, size):
        self.path = path
        self.size = size
        self.blocks = {}

    def put(self, block, data):
        assert len(data) == BLOCK
        self.blocks[block] = data

    def save(self):
        with open(self.path, "wb") as file:
            file.truncate(self.size)
            for block, data in sorted(self.blocks.items()):
                file.seek(block * BLOCK)
                file.write(data)


class Container:
    def __init__(self, image, block_count):
        self.image = image
        self.block_count = block_count
        self.next_oid = 0x406
        self.omap = []

    def new_oid(self):
        oid = self.next_oid
        self.next_oid += 1
        return oid

    def map(self, oid, block):
        self.omap.append((oid, block))


def free_queue_node_limit(block_count):
    """The main free queue's node limit, as the Mac sets it for a
    container smaller than 1 GiB (it is checked against the size)."""
    limit = 1 + (block_count - 1) // 4544
    return 3 if limit == 2 else limit


def build(arguments):
    size = arguments.size * 1024 * 1024
    block_count = size // BLOCK
    assert block_count <= CHUNK_BLOCKS, "at most 128 MiB"
    image = Image(arguments.image, size)
    allocator = Allocator(block_count)
    container = Container(image, block_count)
    options = {"compress": {}, "sparse": set(), "fragment": set(), "clone": arguments.clone,
               "xattr": arguments.xattr}
    for item in arguments.compress:
        kind, path = item.split(":", 1)
        options["compress"][os.path.normpath(path)] = kind
    options["sparse"] = {os.path.normpath(path) for path in arguments.sparse}
    options["fragment"] = {os.path.normpath(path) for path in arguments.fragment}
    volume_oids = []
    for index, text in enumerate(arguments.volume):
        settings = dict(part.split("=", 1) for part in text.split(","))
        builder = VolumeBuilder(image, allocator, settings, index, options if index == 0 else {})
        volume_oids.append(builder.write(container))

    # The container's object map: the volumes.
    omap_entries = [(struct.pack("<QQ", oid, XID), struct.pack("<IIQ", 0, BLOCK, block))
                    for oid, block in sorted(container.omap)]
    tree = node_bytes(omap_entries, 0, True, (16, 16), (BTREE_PHYSICAL, 16, 16), len(omap_entries), 1)
    image.put(OMAP_TREE_BLOCK, finish_object(tree, OMAP_TREE_BLOCK, OBJ_PHYSICAL | TYPE_BTREE, TYPE_OMAP))
    omap = bytearray(BLOCK)
    struct.pack_into("<IIIIQQQQQ", omap, 32, 1, 0, OBJ_PHYSICAL | TYPE_BTREE, OBJ_PHYSICAL | TYPE_BTREE,
                     OMAP_TREE_BLOCK, 0, 0, 0, 0)
    image.put(OMAP_BLOCK, finish_object(omap, OMAP_BLOCK, OBJ_PHYSICAL | TYPE_OMAP))

    # Ephemeral objects in the checkpoint data area.
    spaceman_oid, reaper_oid, queue_oids = 0x400, 0x401, (0x404, 0x405)
    reaper = bytearray(BLOCK)
    struct.pack_into("<QQQQIIIIQQQII", reaper, 32, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, BLOCK - 112)
    image.put(DATA_BASE, finish_object(reaper, reaper_oid, OBJ_EPHEMERAL | TYPE_REAPER))
    for offset, oid in enumerate(queue_oids):
        queue = node_bytes([], 0, True, (16, 8), (BTREE_ALLOW_GHOSTS | BTREE_EPHEMERAL, 16, 8), 0, 1)
        image.put(DATA_BASE + 2 + offset, finish_object(queue, oid, OBJ_EPHEMERAL | TYPE_BTREE, TYPE_FREE_QUEUE))

    # The space manager: its bitmap (in the internal pool) marks every
    # block used.
    bitmap_block, cib_block = IP_BASE, IP_BASE + 1
    used = set(allocator.used)
    used.update(range(IP_BITMAP_BASE, IP_BASE + IP_BLOCKS))
    bitmap = bytearray(BLOCK)
    for block in used:
        bitmap[block >> 3] |= 1 << (block & 7)
    image.put(bitmap_block, bytes(bitmap))
    free = block_count - len(used)
    cib = bytearray(BLOCK)
    struct.pack_into("<IIQQIIQ", cib, 32, 0, 1, XID, 0, block_count, free, bitmap_block)
    image.put(cib_block, finish_object(cib, cib_block, OBJ_PHYSICAL | TYPE_SPACEMAN_CIB))
    ip_bitmap = bytearray(BLOCK)
    ip_bitmap[0] = 0x03
    image.put(IP_BITMAP_BASE, bytes(ip_bitmap))
    spaceman = bytearray(BLOCK)
    struct.pack_into("<IIII", spaceman, 32, BLOCK, CHUNK_BLOCKS, (BLOCK - 40) // 32, (BLOCK - 40) // 8)
    struct.pack_into("<QQIIQIIQ", spaceman, 48, block_count, 1, 1, 0, free, 384, 0, 0)
    struct.pack_into("<QQIIQIIQ", spaceman, 96, 0, 0, 0, 0, 0, 392, 0, 0)
    struct.pack_into("<IIQIIQQQQ", spaceman, 144, 0, 16, IP_BLOCKS, 1, IP_BITMAP_BLOCKS, IP_BITMAP_BASE, IP_BASE,
                     0, 0)
    struct.pack_into("<QQQHHIQ", spaceman, 200, 0, queue_oids[0], 0, 1, 0, 0, 0)
    struct.pack_into("<QQQHHIQ", spaceman, 240, 0, queue_oids[1], 0, free_queue_node_limit(block_count), 0, 0, 0)
    struct.pack_into("<HHIIIII", spaceman, 320, 1, IP_BITMAP_BLOCKS - 1, 336, 344, 352, 1, 0)
    struct.pack_into("<Q", spaceman, 336, 0)
    struct.pack_into("<H", spaceman, 344, 0)
    next_free = [0xFFFF] + list(range(2, IP_BITMAP_BLOCKS)) + [0xFFFF]
    struct.pack_into("<%dH" % IP_BITMAP_BLOCKS, spaceman, 352, *next_free)
    struct.pack_into("<Q", spaceman, 384, cib_block)
    image.put(DATA_BASE + 1, finish_object(spaceman, spaceman_oid, OBJ_EPHEMERAL | TYPE_SPACEMAN))

    # The checkpoint: its map of the ephemeral objects, then the superblock.
    checkpoint_map = bytearray(BLOCK)
    entries = [(OBJ_EPHEMERAL | TYPE_REAPER, 0, reaper_oid, DATA_BASE),
               (OBJ_EPHEMERAL | TYPE_SPACEMAN, 0, spaceman_oid, DATA_BASE + 1),
               (OBJ_EPHEMERAL | TYPE_BTREE, TYPE_FREE_QUEUE, queue_oids[0], DATA_BASE + 2),
               (OBJ_EPHEMERAL | TYPE_BTREE, TYPE_FREE_QUEUE, queue_oids[1], DATA_BASE + 3)]
    struct.pack_into("<II", checkpoint_map, 32, 1, len(entries))
    for index, (kind, subtype, oid, paddr) in enumerate(entries):
        struct.pack_into("<IIIIQQQ", checkpoint_map, 40 + 40 * index, kind, subtype, BLOCK, 0, 0, oid, paddr)
    image.put(DESC_BASE, finish_object(checkpoint_map, DESC_BASE, OBJ_PHYSICAL | TYPE_CHECKPOINT_MAP))
    nx = bytearray(BLOCK)
    struct.pack_into("<4sIQQQQ", nx, 32, b"NXSB", BLOCK, block_count, 0, 0, 2)
    nx[72:88] = stable_uuid("container " + arguments.image)
    struct.pack_into("<QQIIQQIIIIIIQQQII", nx, 88, max(container.next_oid, 0x406), XID + 1, DESC_BLOCKS, DATA_BLOCKS,
                     DESC_BASE, DATA_BASE, 2, 4, 0, 2, 0, 4, spaceman_oid, OMAP_BLOCK, reaper_oid, 0,
                     max(1, len(volume_oids)))
    for index, oid in enumerate(volume_oids):
        struct.pack_into("<Q", nx, 184 + 8 * index, oid)
    struct.pack_into("<Q", nx, 1312, (free_queue_node_limit(block_count) << 32) | (4 << 16) | 1)
    superblock = finish_object(nx, 1, OBJ_EPHEMERAL | TYPE_NX_SUPERBLOCK)
    image.put(DESC_BASE + 1, superblock)
    image.put(0, superblock)
    image.save()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    command = commands.add_parser("build")
    command.add_argument("image")
    command.add_argument("size", type=int)
    command.add_argument("--volume", action="append", required=True)
    command.add_argument("--compress", action="append", default=[])
    command.add_argument("--sparse", action="append", default=[])
    command.add_argument("--fragment", action="append", default=[])
    command.add_argument("--clone", action="append", default=[])
    command.add_argument("--xattr", action="append", default=[])
    arguments = parser.parse_args()
    if arguments.command == "build":
        build(arguments)


if __name__ == "__main__":
    main()
