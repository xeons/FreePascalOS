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

"""Disk images for FileSystemImageTest: small valid ext2, ext4, FAT12,
FAT16, FAT32 and exFAT volumes (the bases the fuzzer damages), and copies
of them with one specific kind of damage each - the shapes of the bugs the
file system audit found.  Writes the images and MANIFEST into the output
folder.

Needs mke2fs, debugfs, mkfs.fat, mtools (mcopy, mmd), mkfs.exfat and
ntfs-3g's mkntfs and ntfscp, as scripts/make-test-disk.sh does; HFS+
images are made by scripts/hfsplus-tool.py alone.

    make-images.py OUTPUT_FOLDER
"""

import os
import random
import shutil
import struct
import subprocess
import sys
import tempfile

# The fscrypt reference (next to this script; -I leaves its folder off
# the path).
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fscrypt_reference  # noqa: E402
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts"))
import apple_compression  # noqa: E402

MANIFEST = []


def run(*command, stdin=None):
    return subprocess.run(command, check=True, capture_output=True, text=True, input=stdin).stdout


def expect(name, expectation, description):
    MANIFEST.append(f"{name} {expectation} {description}")


def read(path):
    with open(path, "rb") as file:
        return bytearray(file.read())


def write(path, data):
    with open(path, "wb") as file:
        file.write(data)


def variant(output, base, name, change):
    """A copy of image BASE named NAME, with CHANGE(data) applied."""
    data = read(os.path.join(output, base))
    change(data)
    write(os.path.join(output, name), data)


def put16(data, offset, value):
    struct.pack_into("<H", data, offset, value)


def put32(data, offset, value):
    struct.pack_into("<I", data, offset, value)


def get16(data, offset):
    return struct.unpack_from("<H", data, offset)[0]


def get32(data, offset):
    return struct.unpack_from("<I", data, offset)[0]


def make_staging(folder):
    os.makedirs(os.path.join(folder, "docs", "deeper"))
    with open(os.path.join(folder, "readme.txt"), "w") as file:
        file.write("hello from the image test\n")
    with open(os.path.join(folder, "docs", "notes.txt"), "w") as file:
        file.write("notes " * 400)
    with open(os.path.join(folder, "docs", "deeper", "leaf.txt"), "w") as file:
        file.write("leaf\n")
    # Larger files hold zeros, so that what is not zero in an image is
    # mostly metadata: what the fuzzer aims at.
    with open(os.path.join(folder, "victim"), "wb") as file:
        file.write(bytes(80 * 1024))
    with open(os.path.join(folder, "big.bin"), "wb") as file:
        file.write(bytes(300 * 1024))
    os.symlink("readme.txt", os.path.join(folder, "short-link"))
    os.symlink("docs/" + "x" * 90 + "/target", os.path.join(folder, "long-link"))


# --- ext ------------------------------------------------------------------

SUPERBLOCK = 1024


CRC32C_TABLE = []
for _byte in range(256):
    _value = _byte
    for _bit in range(8):
        _value = (_value >> 1) ^ 0x82F63B78 if _value & 1 else _value >> 1
    CRC32C_TABLE.append(_value)


def crc32c(seed, data):
    """CRC32C as ext4 uses it: no final inversion."""
    value = seed
    for byte in data:
        value = CRC32C_TABLE[(value ^ byte) & 0xFF] ^ (value >> 8)
    return value


def debugfs(image, request):
    return run("debugfs", "-R", request, image)


def inode_number(image, path):
    for line in debugfs(image, f"stat {path}").splitlines():
        if line.startswith("Inode:"):
            return int(line.split()[1])
    raise RuntimeError(f"no inode for {path}")


def first_block(image, path):
    return int(debugfs(image, f"bmap {path} 0").strip())


def ext_inode_offset(data, number):
    block_size = 1024 << get32(data, SUPERBLOCK + 0x18)
    inodes_per_group = get32(data, SUPERBLOCK + 0x28)
    inode_size = get16(data, SUPERBLOCK + 0x58) if get32(data, SUPERBLOCK + 0x4C) else 128
    group = (number - 1) // inodes_per_group
    descriptor_size = 32
    if get32(data, SUPERBLOCK + 0x60) & 0x80:  # 64bit
        descriptor_size = max(32, get16(data, SUPERBLOCK + 0xFE))
    descriptor = (SUPERBLOCK // block_size + 1) * block_size + group * descriptor_size
    table = get32(data, descriptor + 8)
    return table * block_size + ((number - 1) % inodes_per_group) * inode_size


def make_ext(output, staging, name, *options, size_kib):
    image = os.path.join(output, name)
    if os.path.exists(image):
        os.remove(image)
    run("mke2fs", "-q", "-F", "-b", "1024", *options, "-d", staging, image, str(size_kib))
    return image


def make_many_staging(folder, count):
    os.makedirs(os.path.join(folder, "many"))
    for index in range(count):
        with open(os.path.join(folder, "many", f"file-{index:04d}"), "w") as file:
            file.write(str(index))


def indexed_ext(output, name, *options, size_kib):
    """An ext volume whose folder "many" (600 names) has an htree index:
    mke2fs -d writes folders linearly, e2fsck -D indexes them."""
    staging = tempfile.mkdtemp(prefix="fs-image-many-")
    try:
        make_many_staging(staging, 600)
        image = make_ext(output, staging, name, *options, size_kib=size_kib)
    finally:
        shutil.rmtree(staging)
    subprocess.run(["e2fsck", "-fyD", image], capture_output=True)
    run("e2fsck", "-fn", image)
    assert "Flags: 0x" in debugfs(image, "stat /many")
    return image


HASH_NAMES = ["a", "hello", "x" * 31, "y" * 32, "z" * 33, "name-past-thirty-two-bytes-of-length-for-md4",
              "abcdefghijklmnop", "abcdefghijklmnopq", "\u00e9t\u00e9", "\u00ff\u0080-high-bytes", "x" * 255]


# Names whose case folding has something to show: full foldings that
# lengthen, decompositions (precomposed and not, marks out of order),
# Hangul, an ignorable, a character newer than Unicode 12.1 (not folded).
CASEFOLD_NAMES = ["README.TXT", "readme.txt", "Stra\u00dfe", "STRASSE", "\u01c5emal", "\u0390", "\ufb03x",
                  "\u00c5ngstr\u00f6m", "A\u030angstro\u0308m", "a\u0323\u0301", "a\u0301\u0323",
                  "\ud55c\uae00", "a\u200bb", "a\U000e0002b", "\u2c2f", "\U0001e900", "\u0130stanbul",
                  "\u03a3\u03af\u03c3\u03c5\u03c6\u03bf\u03c2", "\u1e9e", "\u1e9b\u0323", "\u01f0",
                  "\U0001f600", "\uab70", "\u13a0", "\u00c6\u00d8\u00c5"]


def directory_hashes(output, image):
    """Known answers for the htree name hashes, from debugfs dx_hash:
    lines of "VERSION SEED-WORDS HASH MINOR NAME-HEX"."""
    seeds = ["00000000-0000-0000-0000-000000000000", "01234567-89ab-cdef-0011-223344556677"]
    lines = []
    for seed in seeds:
        words = struct.unpack("<4I", bytes.fromhex(seed.replace("-", "")))
        for name in HASH_NAMES:
            for version in range(6):
                text = debugfs(image, f"dx_hash -h {version} -s {seed} {name}")
                fields = text.split(" is ")[1].replace("(minor ", "").replace(")", "").split()
                lines.append("%d %s %s %s %s" % (version, " ".join("%08x" % word for word in words),
                                                 fields[0][2:], fields[1][2:], name.encode().hex()))
        # Case-insensitive folders hash the case folded name (utf8-12.1).
        for name in CASEFOLD_NAMES:
            for version in (1, 2):
                text = debugfs(image, f"dx_hash -c -e utf8 -h {version} -s {seed} {name}")
                fields = text.split(" is ")[-1].replace("(minor ", "").replace(")", "").split()
                lines.append("%d %s %s %s %s casefold" % (version, " ".join("%08x" % word for word in words),
                                                          fields[0][2:], fields[1][2:], name.encode().hex()))
    with open(os.path.join(output, "HASHES"), "w") as file:
        file.write("\n".join(lines) + "\n")


def feature_images(output, staging):
    """Volumes for the ext scenarios (ExtScenarios.pas): each is mounted,
    driven hard through one feature, and checked with e2fsck."""
    indexed_ext(output, "ext4-htree.img", "-t", "ext4", "-J", "size=1", "-N", "8192", size_kib=16384)
    expect("ext4-htree.img", "scenario-htree", "an indexed folder grows two index levels, names move and go")
    indexed_ext(output, "ext4-htree-plain.img", "-t", "ext4", "-J", "size=1", "-N", "8192", "-O",
                "^metadata_csum", size_kib=16384)
    expect("ext4-htree-plain.img", "scenario-htree", "the same without checksums")
    indexed_ext(output, "ext3-htree.img", "-t", "ext3", "-J", "size=1", "-N", "8192", size_kib=16384)
    expect("ext3-htree.img", "scenario-htree", "the same on ext3 (block maps)")
    make_ext(output, staging, "ext4-deep.img", "-t", "ext4", "-J", "size=1", size_kib=24576)
    expect("ext4-deep.img", "scenario-deep-extents", "files of 1500 extents: trees three levels deep")
    make_ext(output, staging, "ext4-deep-plain.img", "-t", "ext4", "-J", "size=1", "-O", "^metadata_csum",
             size_kib=24576)
    expect("ext4-deep-plain.img", "scenario-deep-extents", "the same without checksums")
    empty = tempfile.mkdtemp(prefix="fs-image-empty-")
    try:
        make_ext(output, empty, "ext4-failed-write.img", "-t", "ext4", "-J", "size=1", size_kib=4096)
        expect("ext4-failed-write.img", "scenario-failed-write", "a write running out of space past the end")
        make_ext(output, empty, "ext2-failed-write.img", "-t", "ext2", size_kib=2048)
        expect("ext2-failed-write.img", "scenario-failed-write", "the same with block maps")
        make_fat(output, empty, "fat12-failed-write.img", 12, 1024, "FAILED")
        expect("fat12-failed-write.img", "scenario-failed-write", "the same on FAT12")
    finally:
        shutil.rmtree(empty)
    exfat_failed_write = os.path.join(output, "exfat-failed-write.img")
    write(exfat_failed_write, bytes(4 * 1024 * 1024))
    run("mkfs.exfat", "-q", "-L", "FAILED", exfat_failed_write)
    expect("exfat-failed-write.img", "scenario-failed-write", "the same on exFAT")
    hostile_htree(output)
    hostile_extent_trees(output)
    inline_images(output)
    journal_images(output)
    fast_commit_images(output)
    external_journal_images(output)
    casefold_images(output)
    bigalloc_images(output, staging)
    quota_images(output, staging)
    encryption_images(output)
    make_ext(output, staging, "ext4-orphan-file.img", "-t", "ext4", "-J", "size=1", "-O", "orphan_file",
             size_kib=8192)
    assert "Orphan file inode" in run("dumpe2fs", "-h", os.path.join(output, "ext4-orphan-file.img"))
    expect("ext4-orphan-file.img", "scenario-orphans", "files removed while open, in the orphan file")
    expect("ext4-orphan-file.img", "remount-scenario-orphans", "the same, freed by a remount writable")
    hostile_orphan_file(output)
    make_ext(output, staging, "ext4-orphan-list.img", "-t", "ext4", "-J", "size=1", "-O", "^orphan_file",
             size_kib=8192)
    expect("ext4-orphan-list.img", "scenario-orphans", "files removed while open, on the classic list")
    make_ext(output, staging, "ext3-orphan-list.img", "-t", "ext3", "-J", "size=1", size_kib=8192)
    expect("ext3-orphan-list.img", "scenario-orphans", "the same on ext3")
    expect("ext3-orphan-list.img", "remount-scenario-orphans", "the same, freed by a remount writable")


def journal_images(output):
    """Volumes whose journal holds a transaction (debugfs wrote it,
    replacing /replayed's block): plain, with v1, v2 and v3 checksums, with
    32 and 64-bit block numbers, and with a fast commit area."""
    staging = tempfile.mkdtemp(prefix="fs-image-journal-")
    try:
        with open(os.path.join(staging, "replayed"), "w") as file:
            file.write("original contents of the replayed file\n")
        pattern = os.path.join(staging, "..", os.path.basename(staging) + "-pattern")
        with open(pattern, "wb") as file:
            file.write(b"REPLAYED-FROM-THE-JOURNAL\n" * 40)
        for name, options, journal_open, description in (
                ("plain", ["-O", "^metadata_csum"], "jo", "no checksums"),
                ("v1", ["-O", "^metadata_csum"], "jo -c", "version 1 checksums"),
                ("v1-32", ["-O", "^metadata_csum,^64bit"], "jo -c", "version 1 checksums, 32-bit blocks"),
                ("v2", [], "jo -c -v 2", "version 2 checksums"),
                ("v2-32", ["-O", "^64bit"], "jo -c -v 2", "version 2 checksums, 32-bit blocks"),
                ("v3", [], "jo -c -v 3", "version 3 checksums"),
                ("fast-commit", ["-O", "fast_commit"], "jo -c -v 3", "a fast commit area")):
            image_name = f"ext4-journal-{name}.img"
            image = make_ext(output, staging, image_name, "-t", "ext4", "-J", "size=1", *options, size_kib=8192)
            block = first_block(image, "/replayed")
            run("debugfs", "-w", "-f", "-", image, stdin=f"{journal_open}\njw -b {block} {pattern}\njc\n")
            assert "needs_recovery" in run("dumpe2fs", "-h", image)
            expect(image_name, "scenario-journal", f"a transaction to replay, {description}; then a crash")
            if name in ("plain", "v3", "fast-commit"):
                expect(image_name, "remount-scenario-journal",
                       f"the same mounted read-only: replayed by the remount, {description}")
        os.remove(pattern)
    finally:
        shutil.rmtree(staging)


FAST_COMMIT_ADD_RANGE, FAST_COMMIT_DELETE_RANGE, FAST_COMMIT_CREATE = 1, 2, 3
FAST_COMMIT_LINK, FAST_COMMIT_UNLINK, FAST_COMMIT_INODE = 4, 5, 6
FAST_COMMIT_PAD, FAST_COMMIT_TAIL, FAST_COMMIT_HEAD = 7, 8, 9


def fast_commit_tag(kind, body):
    return struct.pack("<HH", kind, len(body)) + body


def fast_commit_area(commits, sequence, block_size, corrupt_crc=False):
    """Lays out fast commits (lists of tags) as ext4 writes them: the head
    first, a pad tag where a tag does not fit its block, and a tail (the
    CRC32C, seeded with zero, of everything since the head or the last
    tail) ending each commit and filling its block."""
    area = bytearray()
    crc = 0

    def emit(tag):
        nonlocal crc
        area.extend(tag)
        crc = crc32c(crc, tag)

    def pad_if_needed(length):
        room = block_size - len(area) % block_size
        if length > room:
            emit(fast_commit_tag(FAST_COMMIT_PAD, bytes(room - 4)))

    for index, tags in enumerate(commits):
        if index == 0:
            tags = [fast_commit_tag(FAST_COMMIT_HEAD, struct.pack("<II", 0, sequence))] + tags
        for tag in tags:
            pad_if_needed(len(tag))
            emit(tag)
        pad_if_needed(12)
        room = block_size - len(area) % block_size
        start = struct.pack("<HHI", FAST_COMMIT_TAIL, room - 4, sequence)
        crc = crc32c(crc, start)
        area.extend(start + struct.pack("<I", crc ^ (1 if corrupt_crc else 0)) + bytes(room - 12))
        crc = 0
    return area


def journal_block_of(image, number):
    return int(debugfs(image, f"bmap <8> {number}").strip())


def put_fast_commits(image, area, sequence):
    """Puts AREA in the fast commit area of IMAGE's journal and makes the
    journal hold transaction SEQUENCE's fast commits (an empty log, the
    fast commit feature on, the volume marked as needing recovery)."""
    data = read(image)
    block_size = 1024 << get32(data, SUPERBLOCK + 0x18)
    journal = journal_block_of(image, 0) * block_size
    total = struct.unpack_from(">I", data, journal + 0x10)[0]
    fast_blocks = struct.unpack_from(">I", data, journal + 0x54)[0] or 256
    first = total - fast_blocks + 1
    assert len(area) <= (fast_blocks - 1) * block_size
    for index in range(len(area) // block_size):
        place = journal_block_of(image, first + index) * block_size
        data[place:place + block_size] = area[index * block_size:(index + 1) * block_size]
    incompatible = struct.unpack_from(">I", data, journal + 0x28)[0] | 0x20
    struct.pack_into(">I", data, journal + 0x28, incompatible)
    struct.pack_into(">I", data, journal + 0x18, sequence)
    struct.pack_into(">I", data, journal + 0x1C, struct.unpack_from(">I", data, journal + 0x14)[0])
    if incompatible & 0x18:
        struct.pack_into(">I", data, journal + 0xFC, 0)
        struct.pack_into(">I", data, journal + 0xFC, crc32c(0xFFFFFFFF, data[journal:journal + 1024]))
    put32(data, SUPERBLOCK + 0x60, get32(data, SUPERBLOCK + 0x60) | 0x4)
    if get32(data, SUPERBLOCK + 0x64) & 0x400:
        put32(data, SUPERBLOCK + 0x3FC, crc32c(0xFFFFFFFF, data[SUPERBLOCK:SUPERBLOCK + 0x3FC]))
    write(image, data)


def raw_inode(image, number, links=None, size=None, sectors=None, generation=None):
    data = read(image)
    inode_size = get16(data, SUPERBLOCK + 0x58)
    raw = bytearray(data[ext_inode_offset(data, number):][:inode_size])
    if links is not None:
        put16(raw, 26, links)
    if size is not None:
        put32(raw, 4, size & 0xFFFFFFFF)
        put32(raw, 108, size >> 32)
    if sectors is not None:
        put32(raw, 28, sectors)
    if generation is not None:
        put32(raw, 100, generation)
    return bytes(raw)


def free_blocks(image, count, goal):
    found = debugfs(image, f"ffb {count} {goal}").split(":")[-1].split()
    return [int(block) for block in found]


FAST_FILE_TEXT = b"created by a fast commit\n"


def fast_commit_tags(image):
    """Two fast commits doing what the fast-commits scenario expects."""
    root = 2
    a_file = inode_number(image, "/a.txt")
    gone = inode_number(image, "/gone.txt")
    big = inode_number(image, "/big.bin")
    folder = inode_number(image, "/folder")
    new_file = int(debugfs(image, "ffi").split()[-1])
    new_folder = new_file + 1
    assert "not in use" in debugfs(image, f"testi <{new_folder}>")
    file_block, folder_block = free_blocks(image, 2, 3000)
    # File data goes to the disk before the fast commit (ordered mode).
    data = read(image)
    data[file_block * 1024:file_block * 1024 + len(FAST_FILE_TEXT)] = FAST_FILE_TEXT
    write(image, data)

    def name(kind, parent, child, text):
        return fast_commit_tag(kind, struct.pack("<II", parent, child) + text)

    def add_range(inode, logical, count, physical):
        return fast_commit_tag(FAST_COMMIT_ADD_RANGE, struct.pack("<IIHHI", inode, logical, count,
                                                                    physical >> 32, physical & 0xFFFFFFFF))

    def inode(number, raw):
        return fast_commit_tag(FAST_COMMIT_INODE, struct.pack("<I", number) + raw)

    root_links = get16(read(image), ext_inode_offset(read(image), root) + 26)
    first = [
        name(FAST_COMMIT_LINK, root, a_file, b"a-link.txt"),
        name(FAST_COMMIT_UNLINK, root, gone, b"gone.txt"),
        inode(a_file, raw_inode(image, a_file, links=2)),
        inode(new_file, raw_inode(image, a_file, links=1, size=len(FAST_FILE_TEXT), sectors=2, generation=77)),
        add_range(new_file, 0, 1, file_block),
        name(FAST_COMMIT_CREATE, root, new_file, b"fast.txt"),
    ]
    second = [
        fast_commit_tag(FAST_COMMIT_DELETE_RANGE, struct.pack("<III", big, 4, 60)),
        inode(big, raw_inode(image, big, size=4096, sectors=8)),
        inode(new_folder, raw_inode(image, folder, links=2, size=1024, sectors=2, generation=78)),
        add_range(new_folder, 0, 1, folder_block),
        name(FAST_COMMIT_CREATE, root, new_folder, b"fast-folder"),
        inode(root, raw_inode(image, root, links=root_links + 1)),
    ]
    return [first, second]


def fast_commit_images(output):
    """ext4 volumes whose journal holds fast commits (synthesized: Linux
    writes them, mke2fs and debugfs do not). e2fsck replays them first, as
    the check that they are what Linux would write; the driver must replay
    them the same way."""
    staging = tempfile.mkdtemp(prefix="fs-image-fast-")
    try:
        with open(os.path.join(staging, "a.txt"), "w") as file:
            file.write("alpha\n")
        with open(os.path.join(staging, "gone.txt"), "w") as file:
            file.write("to be unlinked\n")
        with open(os.path.join(staging, "big.bin"), "wb") as file:
            file.write(bytes(range(256)) * 256)
        os.makedirs(os.path.join(staging, "folder"))
        with open(os.path.join(staging, "folder", "inner.txt"), "w") as file:
            file.write("inner\n")
        base = make_ext(output, staging, "ext4-fast-commit-base.img", "-t", "ext4", "-O", "fast_commit",
                        "-J", "size=1", size_kib=8192)
    finally:
        shutil.rmtree(staging)
    sequence = 7

    def fast_image(name, commits=None, corrupt_crc=False, area_sequence=sequence):
        image = os.path.join(output, name)
        shutil.copyfile(base, image)
        if commits is None:
            commits = fast_commit_tags(image)
        put_fast_commits(image, fast_commit_area(commits, area_sequence, 1024, corrupt_crc), sequence)
        return image

    image = fast_image("ext4-fast-commits.img")
    check = os.path.join(output, "fast-commits-e2fsck.img")
    shutil.copyfile(image, check)
    subprocess.run(["e2fsck", "-fy", check], capture_output=True)
    run("e2fsck", "-fn", check)
    listing = debugfs(check, "ls /")
    assert "a-link.txt" in listing and "fast.txt" in listing and "fast-folder" in listing, listing
    assert "gone.txt" not in listing, listing
    assert debugfs(check, "cat /fast.txt").encode() == FAST_FILE_TEXT
    assert "Size: 4096" in debugfs(check, "stat /big.bin")
    os.remove(check)
    expect("ext4-fast-commits.img", "scenario-fast-commits", "fast commits to replay: names, ranges, inodes")
    expect("ext4-fast-commits.img", "remount-scenario-fast-commits",
           "the same mounted read-only: replayed by the remount")

    # Fast commits that do not count: nothing of them is replayed.
    fast_image("ext4-fast-commits-crc.img", corrupt_crc=True)
    expect("ext4-fast-commits-crc.img", "clean", "fast commits whose tail checksum is wrong")
    fast_image("ext4-fast-commits-sequence.img", area_sequence=sequence + 1)
    expect("ext4-fast-commits-sequence.img", "clean", "fast commits of another transaction")

    # Fast commits damaged at random, their checksums right: whatever the
    # replay makes of them, nothing may fault.
    generator = random.Random(1)
    for index in range(8):
        image = os.path.join(output, f"ext4-fast-commits-mutated-{index}.img")
        shutil.copyfile(base, image)
        commits = fast_commit_tags(image)
        for _ in range(6):
            tags = commits[generator.randrange(len(commits))]
            which = generator.randrange(len(tags))
            tag = bytearray(tags[which])
            position = generator.randrange(4, len(tag))
            tag[position] = generator.choice((0, 0xFF, generator.randrange(256), tag[position] ^ 1))
            tags[which] = bytes(tag)
        put_fast_commits(image, fast_commit_area(commits, sequence, 1024), sequence)
        expect(os.path.basename(image), "survives", f"fast commits damaged at random (seed 1, {index})")
    os.remove(base)

    # Hostile fast commits, their checksums right.
    hostile = (
        ("range", [[fast_commit_tag(FAST_COMMIT_ADD_RANGE, struct.pack("<IIHHI", 12, 0, 8, 0, 8190))]],
         "a range past the end of the volume"),
        ("name", [[fast_commit_tag(FAST_COMMIT_CREATE, struct.pack("<II", 2, 12) + b"a/b")]],
         "a name with a slash"),
        ("parent", [[fast_commit_tag(FAST_COMMIT_LINK, struct.pack("<II", 12, 2) + b"loop")]],
         "a name in something that is not a folder"),
        ("inode-number", [[fast_commit_tag(FAST_COMMIT_INODE, struct.pack("<I", 0xFFFFFF) + bytes(256))]],
         "an inode number past the last inode"),
    )
    staging = tempfile.mkdtemp(prefix="fs-image-fast-")
    try:
        with open(os.path.join(staging, "a.txt"), "w") as file:
            file.write("alpha\n")
        base = make_ext(output, staging, "ext4-fast-commit-base.img", "-t", "ext4", "-O", "fast_commit",
                        "-J", "size=1", size_kib=8192)
    finally:
        shutil.rmtree(staging)
    for name, commits, description in hostile:
        fast_image(f"ext4-fast-commits-{name}.img", commits=commits)
        expect(f"ext4-fast-commits-{name}.img", "corrupted", description)
    os.remove(base)


def attach_journal_device(image, journal_device):
    """Makes JOURNAL_DEVICE (made by mke2fs -O journal_dev) the journal of
    IMAGE (made without one), as mke2fs -J device= does for block
    devices: the volume names the journal's UUID, the journal superblock
    names the volume as its user."""
    data = read(image)
    journal = read(journal_device)
    put32(data, SUPERBLOCK + 0x5C, get32(data, SUPERBLOCK + 0x5C) | 0x4)
    data[SUPERBLOCK + 0xD0:SUPERBLOCK + 0xE0] = journal[SUPERBLOCK + 0x68:SUPERBLOCK + 0x78]
    put32(data, SUPERBLOCK + 0xE0, 0)
    put32(data, SUPERBLOCK + 0xE4, 0x0701)
    if get32(data, SUPERBLOCK + 0x64) & 0x400:
        put32(data, SUPERBLOCK + 0x3FC, crc32c(0xFFFFFFFF, data[SUPERBLOCK:SUPERBLOCK + 0x3FC]))
    block_size = 1024 << get32(journal, SUPERBLOCK + 0x18)
    superblock = (1024 // block_size + 1) * block_size
    struct.pack_into(">I", journal, superblock + 0x40, 1)
    journal[superblock + 0x100:superblock + 0x110] = data[SUPERBLOCK + 0x68:SUPERBLOCK + 0x78]
    write(image, data)
    write(journal_device, journal)


def external_journal_images(output):
    """Volumes whose journal is on its own device (IMAGE.journal next to
    the image), holding a transaction debugfs wrote."""
    staging = tempfile.mkdtemp(prefix="fs-image-external-")
    try:
        with open(os.path.join(staging, "replayed"), "w") as file:
            file.write("original contents of the replayed file\n")
        pattern = os.path.join(staging, "..", os.path.basename(staging) + "-pattern")
        with open(pattern, "wb") as file:
            file.write(b"REPLAYED-FROM-THE-JOURNAL\n" * 40)
        for name, options, journal_open, description in (
                ("plain", ["-O", "^has_journal,^metadata_csum"], "jo", "no checksums"),
                ("v3", ["-O", "^has_journal"], "jo -c", "version 3 checksums")):
            image_name = f"ext4-external-journal-{name}.img"
            image = make_ext(output, staging, image_name, "-t", "ext4", *options, size_kib=8192)
            journal_device = image + ".journal"
            run("mke2fs", "-q", "-F", "-b", "1024", "-O", "journal_dev", journal_device, "2048")
            attach_journal_device(image, journal_device)
            block = first_block(image, "/replayed")
            run("debugfs", "-w", "-f", "-", image,
                stdin=f"{journal_open} -f {journal_device}\njw -b {block} {pattern}\njc\n")
            assert "needs_recovery" in run("dumpe2fs", "-h", image)
            expect(image_name, "scenario-journal", f"a journal on its own device, {description}: replay, crash")
        os.remove(pattern)
    finally:
        shutil.rmtree(staging)

    # Without its journal device the volume is not replayed, and stays
    # read-only; so it does with a journal device that names another
    # volume as its user.
    shutil.copyfile(os.path.join(output, "ext4-external-journal-plain.img"),
                    os.path.join(output, "ext4-external-journal-missing.img"))
    expect("ext4-external-journal-missing.img", "readonly", "its journal device is not there")
    shutil.copyfile(os.path.join(output, "ext4-external-journal-plain.img"),
                    os.path.join(output, "ext4-external-journal-stranger.img"))
    journal = read(os.path.join(output, "ext4-external-journal-plain.img.journal"))
    journal[2048 + 0x100] ^= 0xFF
    write(os.path.join(output, "ext4-external-journal-stranger.img.journal"), journal)
    expect("ext4-external-journal-stranger.img", "readonly", "its journal device names another volume")


def casefold_images(output):
    """A volume with case folding (utf8-12.1, strict): two folders with
    the casefold flag, one small, one indexed (e2fsck -D hashes the
    folded names)."""
    staging = tempfile.mkdtemp(prefix="fs-image-casefold-")
    try:
        os.makedirs(os.path.join(staging, "folded"))
        os.makedirs(os.path.join(staging, "folded-many"))
        os.makedirs(os.path.join(staging, "plain"))
        for name, text in (("ReadMe.TXT", "readme\n"), ("Stra\u00dfe.txt", "street\n"),
                           ("\u00c5ngstr\u00f6m", "unit\n")):
            with open(os.path.join(staging, "folded", name), "w") as file:
                file.write(text)
        for index in range(600):
            with open(os.path.join(staging, "folded-many", f"Name-{index:04d}.TXT"), "w") as file:
                file.write(str(index))
        with open(os.path.join(staging, "plain", "Case.txt"), "w") as file:
            file.write("case\n")
        image = make_ext(output, staging, "ext4-casefold.img", "-t", "ext4", "-O", "casefold",
                         "-E", "encoding=utf8,encoding_flags=strict", "-N", "4096", size_kib=16384)
    finally:
        shutil.rmtree(staging)
    for folder in ("/folded", "/folded-many"):
        flags = int(debugfs(image, f"stat {folder}").split("Flags: ")[1].split()[0], 16)
        run("debugfs", "-w", "-R", f"sif {folder} flags 0x{flags | 0x40000000:x}", image)
    subprocess.run(["e2fsck", "-fyD", image], capture_output=True)
    run("e2fsck", "-fn", image)
    assert "Flags: 0x" in debugfs(image, "stat /folded-many")
    expect("ext4-casefold.img", "scenario-casefold", "case-insensitive folders: lookups, names added and removed")


def bigalloc_images(output, staging):
    """Volumes with bigalloc: clusters of 16 blocks in one group, of 4
    blocks in several (mke2fs -g counts clusters there)."""
    make_ext(output, staging, "ext4-bigalloc.img", "-t", "ext4", "-O", "bigalloc", "-C", "16384", "-J", "size=1",
             size_kib=16384)
    expect("ext4-bigalloc.img", "clean", "bigalloc, clusters of 16 blocks")
    expect("ext4-bigalloc.img", "remount-clean", "the same mounted read-only, then remounted writable")
    make_ext(output, staging, "ext4-bigalloc-groups.img", "-t", "ext4", "-O", "bigalloc,^metadata_csum", "-C", "4096",
             "-g", "2048", "-J", "size=1", size_kib=32768)
    expect("ext4-bigalloc-groups.img", "clean", "bigalloc, clusters of 4 blocks in four groups, no checksums")
    make_ext(output, staging, "ext4-bigalloc-fill.img", "-t", "ext4", "-O", "bigalloc", "-C", "4096", "-g", "1024",
             "-J", "size=1", size_kib=12288)
    expect("ext4-bigalloc-fill.img", "fills", "bigalloc filled to the last cluster, uninitialized groups included")
    make_ext(output, staging, "ext4-bigalloc-scenario.img", "-t", "ext4", "-O", "bigalloc", "-C", "16384",
             "-J", "size=1", size_kib=16384)
    expect("ext4-bigalloc-scenario.img", "scenario-bigalloc",
           "files sharing clusters: blocks placed in their cluster, cut short in the middle of one, removed")

    def cluster_field(offset, value):
        def change(data):
            put32(data, SUPERBLOCK + offset, value)
            put32(data, SUPERBLOCK + 0x3FC, crc32c(0xFFFFFFFF, data[SUPERBLOCK:SUPERBLOCK + 0x3FC]))
        return change

    for name, offset, value, description in (
            ("clusters-per-group", 0x24, 4096, "clusters per group do not make up the group's blocks"),
            ("cluster-size", 0x1C, 30, "a cluster of 2^30 blocks"),
            ("cluster-small", 0x1C, 0, "clusters smaller than blocks")):
        image_name = f"ext4-bigalloc-{name}.img"
        variant(output, "ext4-bigalloc.img", image_name, cluster_field(offset, value))
        expect(image_name, "refuse", description)


QUOTA_INODES = {"user": 0x240, "group": 0x244, "project": 0x26C}
QUOTA_RECORD = struct.Struct("<II8Q")


def quota_record_offset(image, kind, quota_id):
    """Where the quota record of QUOTA_ID is in IMAGE: walks the quota
    file's tree (root at quota block 1, a byte of the id per level)."""
    data = read(image)
    number = get32(data, SUPERBLOCK + QUOTA_INODES[kind])
    scratch = tempfile.mkdtemp(prefix="fs-image-quota-")
    try:
        path = os.path.join(scratch, "quota")
        debugfs(image, f"dump <{number}> {path}")
        quota = read(path)
    finally:
        shutil.rmtree(scratch)
    block = 1
    for depth in range(4):
        block = get32(quota, block * 1024 + ((quota_id >> ((3 - depth) * 8)) & 0xFF) * 4)
        assert block, f"no quota record for {kind} {quota_id}"
    for slot in range(14):
        offset = block * 1024 + 16 + slot * QUOTA_RECORD.size
        if get32(quota, offset) == quota_id and any(quota[offset:offset + QUOTA_RECORD.size]):
            return number, offset
    raise RuntimeError(f"no quota record for {kind} {quota_id}")


def quota_file_offset(image, number, offset):
    block_size = 1024 << get32(read(image), SUPERBLOCK + 0x18)
    physical = int(debugfs(image, f"bmap <{number}> {offset // block_size}").strip())
    return physical * block_size + offset % block_size


def set_quota_limits(image, kind, quota_id, space_hard=0, space_soft=0, inode_hard=0, inode_soft=0):
    """Limits as setquota gives them: space in blocks of 1 KiB."""
    number, offset = quota_record_offset(image, kind, quota_id)
    where = quota_file_offset(image, number, offset)
    data = read(image)
    fields = list(QUOTA_RECORD.unpack_from(data, where))
    fields[2:4] = [inode_hard, inode_soft]
    fields[5:7] = [space_hard, space_soft]
    QUOTA_RECORD.pack_into(data, where, *fields)
    write(image, data)


def set_quota_grace(image, kind, space_grace, inode_grace):
    data = read(image)
    number = get32(data, SUPERBLOCK + QUOTA_INODES[kind])
    where = quota_file_offset(image, number, 8)
    put32(data, where, space_grace)
    put32(data, where + 4, inode_grace)
    write(image, data)


def quota_images(output, staging):
    """Volumes with user, group and project quotas (e2fsck counts the use
    mke2fs -d leaves out)."""
    options = ["-t", "ext4", "-O", "quota,project", "-E", "quotatype=usrquota:grpquota:prjquota", "-I", "256",
               "-J", "size=1"]
    image = make_ext(output, staging, "ext4-quota.img", *options, size_kib=16384)
    subprocess.run(["e2fsck", "-fy", image], capture_output=True)
    run("e2fsck", "-fn", image)
    expect("ext4-quota.img", "clean", "user, group and project quotas kept as files come and go")
    expect("ext4-quota.img", "remount-clean", "the same mounted read-only, then remounted writable")

    image = make_ext(output, staging, "ext4-quota-scenario.img", *options, size_kib=16384)
    run("debugfs", "-w", "-R", "mkdir /limited", image)
    run("debugfs", "-w", "-R", "sif /limited uid 2000", image)
    run("debugfs", "-w", "-R", "mkdir /project", image)
    flags = int(debugfs(image, "stat /project").split("Flags: ")[1].split()[0], 16)
    run("debugfs", "-w", "-R", f"sif /project flags 0x{flags | 0x20000000:x}", image)
    run("debugfs", "-w", "-R", "sif /project projid 7", image)
    subprocess.run(["e2fsck", "-fy", image], capture_output=True)
    run("e2fsck", "-fn", image)
    # User 2000 owns /limited (an inode and a block): 64 KiB and 8 inodes
    # at most, 32 KiB and 4 past their grace (100 seconds). Project 7:
    # 32 KiB.
    set_quota_limits(image, "user", 2000, space_hard=64, space_soft=32, inode_hard=8, inode_soft=4)
    set_quota_grace(image, "user", 100, 100)
    set_quota_limits(image, "project", 7, space_hard=32)
    run("e2fsck", "-fn", image)
    expect("ext4-quota-scenario.img", "scenario-quota",
           "hard and soft limits with grace times, owners changed, a project folder")
    expect("ext4-quota-scenario.img", "remount-scenario-quota", "the same after a remount writable")

    image_path = os.path.join(output, "ext4-quota.img")
    number = get32(read(image_path), SUPERBLOCK + QUOTA_INODES["user"])
    header = quota_file_offset(image_path, number, 0)

    def damaged_header(data):
        put32(data, header, 0x12345678)
    variant(output, "ext4-quota.img", "ext4-quota-header.img", damaged_header)
    expect("ext4-quota-header.img", "readonly", "the user quota file's header is damaged")
    root = quota_file_offset(image_path, number, 1024)

    def damaged_tree(data):
        for index in range(256):
            put32(data, root + index * 4, 0xFFFFFF00 + (index & 0xFF))
    variant(output, "ext4-quota.img", "ext4-quota-tree.img", damaged_tree)
    expect("ext4-quota-tree.img", "survives", "the user quota tree leads past the file")

    # Random damage inside the quota files (data blocks the fuzzer seldom
    # reaches): free chains, counts and references gone wrong.
    places = []
    for kind in ("user", "group", "project"):
        number = get32(read(image_path), SUPERBLOCK + QUOTA_INODES[kind])
        for quota_block in range(6):
            places.append(quota_file_offset(image_path, number, quota_block * 1024))
    for seed in range(8):
        def damaged_records(data, seed=seed):
            chance = random.Random(seed)
            for _ in range(24):
                where = chance.choice(places) + chance.randrange(0, 1024, 4)
                put32(data, where, chance.choice([0, 1, 2, 5, 6, 13, 0xFFFF, 0xFFFFFFFF, chance.getrandbits(32)]))
        name = f"ext4-quota-damaged-{seed}.img"
        variant(output, "ext4-quota.img", name, damaged_records)
        expect(name, "survives", "random damage inside the quota files")


# --- ext encryption (fscrypt) -------------------------------------------

# The master key the test program adds before it runs (ExtEncryptionScenarios).
ENCRYPTION_KEY = bytes(range(64))
# A key it never has: volumes encrypted with it are read without the key.
FOREIGN_KEY = bytes(range(64, 128))
ENCRYPTION_PADDING_FLAGS = 3  # names padded to 32 bytes

ENCRYPTED_LONG_NAME = "long-" + "n" * 145
ENCRYPTED_FAR_TARGET = "inner/" + "f" * 94


def encryption_staging(folder):
    """The plain text of the encrypted folder /secret (its contents the
    scenario knows), and plain folders beside it."""
    secret = os.path.join(folder, "secret")
    os.makedirs(os.path.join(secret, "inner"))
    os.makedirs(os.path.join(folder, "vault"))
    os.makedirs(os.path.join(folder, "open"))
    with open(os.path.join(folder, "plain.txt"), "w") as file:
        file.write("not encrypted\n")
    with open(os.path.join(folder, "open", "loose.txt"), "w") as file:
        file.write("loose\n")
    with open(os.path.join(secret, "notes.txt"), "wb") as file:
        file.write(bytes((index * 7 + 3) & 0xFF for index in range(5000)))
    with open(os.path.join(secret, "a"), "w") as file:
        file.write("tiny")
    with open(os.path.join(secret, ENCRYPTED_LONG_NAME), "w") as file:
        file.write("long")
    with open(os.path.join(secret, "inner", "deep.txt"), "wb") as file:
        file.write(bytes((index * 13 + 1) & 0xFF for index in range(2000)))
    os.symlink("notes.txt", os.path.join(secret, "link"))
    os.symlink(ENCRYPTED_FAR_TARGET, os.path.join(secret, "far"))


def block_list(image, path):
    """The physical blocks of PATH, in logical order (no holes here)."""
    return [int(word) for word in debugfs(image, f"blocks {path}").split()]


def encrypt_ext_folder(image, folder, master_key):
    """Encrypts FOLDER and everything below it in place, as Linux would
    have written it (a volume without metadata checksums: nothing to
    recompute)."""
    data = read(image)
    block_size = 1024 << get32(data, SUPERBLOCK + 0x18)
    nonces = {}

    def inode_at(path):
        number = inode_number(image, path)
        return number, ext_inode_offset(data, number)

    def give_context(path):
        number, offset = inode_at(path)
        nonce = bytes((number * 16 + index) & 0xFF for index in range(16))
        nonces[path] = nonce
        assert get16(data, offset + 0x80) == 32 and not any(data[offset + 160:offset + 256])
        put32(data, offset + 0x20, get32(data, offset + 0x20) | 0x800)
        put32(data, offset + 160, 0xEA020000)
        # Entry: name length 1, index 9, value at 52 from the first entry
        # (the last 40 bytes of the inode), 40 bytes, hash 0, name "c".
        struct.pack_into("<BBHIII", data, offset + 164, 1, 9, 52, 0, 40, 0)
        data[offset + 180:offset + 184] = b"c\0\0\0"
        data[offset + 216:offset + 256] = fscrypt_reference.context(master_key, nonce,
                                                                    ENCRYPTION_PADDING_FLAGS)
        return number, offset

    def keys_of(path):
        return fscrypt_reference.file_keys(master_key, nonces[path])

    def walk(path):
        give_context(path)
        names_key = keys_of(path)[1]
        (directory_block,) = block_list(image, path)
        start = directory_block * block_size
        old = data[start:start + block_size]
        entries = []
        position = 0
        while position < block_size:
            inode, record_length, name_length, file_type = struct.unpack_from("<IHBB", old, position)
            name = bytes(old[position + 8:position + 8 + name_length])
            if inode:
                entries.append((inode, file_type, name))
            position += record_length
        new = bytearray(block_size)
        position = 0
        for index, (inode, file_type, name) in enumerate(entries):
            child = path.rstrip("/") + "/" + name.decode()
            if name not in (b".", b".."):
                if file_type == 2:
                    walk(child)
                else:
                    encrypt_node(child, file_type)
                name = fscrypt_reference.encrypt_name(names_key, name, 4 << ENCRYPTION_PADDING_FLAGS)
            length = (8 + len(name) + 3) & ~3
            if index == len(entries) - 1:
                length = block_size - position
            struct.pack_into("<IHBB", new, position, inode, length, len(name), file_type)
            new[position + 8:position + 8 + len(name)] = name
            position += length
        data[start:start + block_size] = new

    def encrypt_node(path, file_type):
        number, offset = give_context(path)
        contents_key, names_key = keys_of(path)
        if file_type == 1:
            for logical, physical in enumerate(block_list(image, path)):
                start = physical * block_size
                data[start:start + block_size] = fscrypt_reference.encrypt_block(
                    contents_key, logical, bytes(data[start:start + block_size]))
        elif file_type == 7:
            target = debugfs(image, f"stat {path}")
            size = get32(data, offset + 4)
            if size < 60:
                plain = bytes(data[offset + 0x28:offset + 0x28 + size])
            else:
                (physical,) = block_list(image, path)
                plain = bytes(data[physical * block_size:physical * block_size + size])
            cipher = fscrypt_reference.encrypt_name(names_key, plain, 4 << ENCRYPTION_PADDING_FLAGS)
            stored = struct.pack("<H", len(cipher)) + cipher
            # A fast link stays fast only if the stored target still fits.
            assert (size < 60) == (len(stored) < 60), target
            if len(stored) < 60:
                data[offset + 0x28:offset + 0x28 + 60] = stored.ljust(60, b"\0")
            else:
                data[physical * block_size:(physical + 1) * block_size] = stored.ljust(block_size, b"\0")
            put32(data, offset + 4, len(stored))

    walk(folder)
    write(image, data)


def encryption_images(output):
    """Volumes with an encrypted folder: written on the host (Python's
    hashlib and hmac, AES from openssl) and read with the key, without
    it, and damaged."""
    staging = tempfile.mkdtemp(prefix="fs-image-encryption-")
    try:
        encryption_staging(staging)
        options = ["-t", "ext4", "-O", "encrypt,^metadata_csum,^orphan_file", "-I", "256", "-J", "size=1"]
        image = make_ext(output, staging, "ext4-encrypted.img", *options, size_kib=8192)
        # Where the damage goes, found while the names are still plain.
        notes_number = inode_number(image, "/secret/notes.txt")
        link_number = inode_number(image, "/secret/link")
        secret_block = block_list(image, "/secret")[0]
        encrypt_ext_folder(image, "/secret", ENCRYPTION_KEY)
        run("e2fsck", "-fn", image)
        expect("ext4-encrypted.img", "clean", "an encrypted folder written on the host, read with its key")
        image = make_ext(output, staging, "ext4-encrypted-foreign.img", *options, size_kib=8192)
        encrypt_ext_folder(image, "/secret", FOREIGN_KEY)
        run("e2fsck", "-fn", image)
        expect("ext4-encrypted-foreign.img", "survives", "an encrypted folder whose key is not there")
        # With metadata checksums (tune2fs computes them), for the scenario.
        image = make_ext(output, staging, "ext4-encrypted-scenario.img", *options, size_kib=8192)
        encrypt_ext_folder(image, "/secret", ENCRYPTION_KEY)
        run("tune2fs", "-O", "metadata_csum", image)
        run("e2fsck", "-fn", image)
        expect("ext4-encrypted-scenario.img", "scenario-encryption",
               "names and contents with and without the key, new files, policies, renames")
    finally:
        shutil.rmtree(staging)

    path = os.path.join(output, "ext4-encrypted.img")
    image_data = read(path)
    notes = ext_inode_offset(image_data, notes_number)
    link = ext_inode_offset(image_data, link_number)
    secret_start = secret_block * (1024 << get32(image_data, SUPERBLOCK + 0x18))

    def no_context(data):
        put32(data, notes + 160, 0)
    variant(output, "ext4-encrypted.img", "ext4-encrypted-no-context.img", no_context)
    expect("ext4-encrypted-no-context.img", "survives", "an encrypted file without its context")

    def strange_mode(data):
        data[notes + 216 + 1] = 9
    variant(output, "ext4-encrypted.img", "ext4-encrypted-mode.img", strange_mode)
    expect("ext4-encrypted-mode.img", "survives", "a context with a contents mode not supported")

    def version_one(data):
        data[notes + 216] = 1
    variant(output, "ext4-encrypted.img", "ext4-encrypted-version.img", version_one)
    expect("ext4-encrypted-version.img", "survives", "a version 1 context")

    def context_size(data):
        put32(data, notes + 164 + 8, 400)
    variant(output, "ext4-encrypted.img", "ext4-encrypted-context-size.img", context_size)
    expect("ext4-encrypted-context-size.img", "survives", "a context running past the inode")

    def short_name(data):
        # The third record (after "." and ".."): its name cut to 5 bytes.
        data[secret_start + 24 + 6] = 5
    variant(output, "ext4-encrypted.img", "ext4-encrypted-short-name.img", short_name)
    expect("ext4-encrypted-short-name.img", "survives", "an encrypted name shorter than a block")

    def link_length(data):
        put16(data, link + 0x28, 300)
    variant(output, "ext4-encrypted.img", "ext4-encrypted-link.img", link_length)
    expect("ext4-encrypted-link.img", "survives", "an encrypted link whose length runs past its target")


def hostile_orphan_file(output):
    """The orphan file names the journal (its checksum right), or its
    block is damaged: neither may free anything."""
    image = os.path.join(output, "ext4-orphan-file.img")
    orphan_inode = int(run("dumpe2fs", "-h", image).split("Orphan file inode:")[1].split()[0])
    block = first_block(image, f"<{orphan_inode}>")
    seed = int(run("dumpe2fs", "-h", image).split("Checksum seed:")[1].split()[0], 16)

    def name_slot(number):
        def change(data):
            start = block * 1024
            put32(data, start, number)
            generation = get32(data, ext_inode_offset(data, orphan_inode) + 100)
            checksum = crc32c(seed, struct.pack("<IIQ", orphan_inode, generation, block))
            put32(data, start + 1024 - 4, crc32c(checksum, data[start:start + 1024 - 8]))
            put32(data, SUPERBLOCK + 0x64, get32(data, SUPERBLOCK + 0x64) | 0x10000)
            put32(data, SUPERBLOCK + 0x3FC, crc32c(0xFFFFFFFF, data[SUPERBLOCK:SUPERBLOCK + 0x3FC]))
        return change

    def damage_tail(data):
        data[block * 1024 + 1024 - 8] ^= 0xFF

    variant(output, "ext4-orphan-file.img", "ext4-orphan-file-journal.img", name_slot(8))
    expect("ext4-orphan-file-journal.img", "clean-damaged", "the orphan file names the journal inode")
    variant(output, "ext4-orphan-file.img", "ext4-orphan-file-tail.img", damage_tail)
    expect("ext4-orphan-file-tail.img", "clean-damaged", "an orphan file block whose magic is wrong")


def inline_images(output):
    inline_image(output, "ext4-inline.img")
    expect("ext4-inline.img", "scenario-inline", "files and folders in their inodes, read and moved to blocks")
    inline_image(output, "ext4-inline-plain.img", "-O", "^metadata_csum")
    expect("ext4-inline-plain.img", "scenario-inline", "the same without checksums")
    image = os.path.join(output, "ext4-inline-plain.img")
    medium = inode_number(image, "/medium.txt")
    mixed = inode_number(image, "/mixed")
    sub = inode_number(image, "/sub")

    def attribute_entry(data, number):
        inode = ext_inode_offset(data, number)
        return inode + 128 + get16(data, inode + 128) + 4

    def value_past_end(data):
        put16(data, attribute_entry(data, medium) + 2, 500)

    def value_size(data):
        put32(data, attribute_entry(data, medium) + 8, 0xFFFFFFF0)

    def name_length(data):
        data[attribute_entry(data, medium)] = 0xFF

    def folder_size(data):
        put32(data, ext_inode_offset(data, mixed) + 4, 4000)

    def record_length(data):
        put16(data, ext_inode_offset(data, sub) + 40 + 4 + 4, 200)

    for name, change, expectation, description in (
            ("value-offset", value_past_end, "corrupted", "an inline data value past the end of its inode"),
            ("value-size", value_size, "corrupted", "an inline data value of 4 GiB"),
            ("name-length", name_length, "corrupted", "an attribute entry whose name runs past its inode"),
            ("folder-size", folder_size, "corrupted", "an inline folder larger than its inode holds"),
            ("record-length", record_length, "corrupted", "an inline folder record running past the block array")):
        image_name = f"ext4-inline-{name}.img"
        variant(output, "ext4-inline-plain.img", image_name, change)
        expect(image_name, expectation, description)


def inline_image(output, image_name, *options):
    """ext4 with inline data: files of 10 and 100 bytes (the second
    partly in the system.data attribute), small folders in their inodes,
    and one ("mixed") whose records go on into the attribute (mke2fs and
    debugfs move such folders to blocks, so it is put together here)."""
    staging = tempfile.mkdtemp(prefix="fs-image-inline-")
    try:
        with open(os.path.join(staging, "small.txt"), "w") as file:
            file.write("short file")
        with open(os.path.join(staging, "tiny.txt"), "w") as file:
            file.write("tiny")
        with open(os.path.join(staging, "medium.txt"), "w") as file:
            file.write("m" * 100)
        with open(os.path.join(staging, "one"), "w") as file:
            file.write("hi\n")
        for folder, names in (("sub", ["f1", "f2", "f3"]), ("keep", ["k"])):
            os.makedirs(os.path.join(staging, folder))
            for name in names:
                with open(os.path.join(staging, folder, name), "w") as file:
                    file.write("x\n")
        image = make_ext(output, staging, image_name, "-t", "ext4", "-J", "size=1", "-O", "inline_data",
                         "-I", "512", *options, size_kib=8192)
        commands = ["mkdir mixed", "cd mixed", f"write {staging}/one x1", "cd /"]
        commands += [f"write {staging}/one {name}" for name in ("y1", "y2", "y3")]
        run("debugfs", "-w", "-f", "-", image, stdin="\n".join(commands) + "\n")
        records = b""
        names = ["y1", "y2", "y3"]
        for index, name in enumerate(names):
            length = 12 if index < len(names) - 1 else 40 - len(records)
            records += struct.pack("<IHBB", inode_number(image, "/" + name), length, len(name), 1)
            records += name.encode() + bytes(length - 8 - len(name))
        value = os.path.join(staging, "value")
        with open(value, "wb") as file:
            file.write(records)
        # An attribute too large for the inode: tiny.txt gets a block.
        large = os.path.join(staging, "large")
        with open(large, "wb") as file:
            file.write(b"v" * 700)
        commands = [f"ea_set -f {value} /mixed system.data", "sif /mixed size 100",
                    f"ea_set -f {large} /tiny.txt user.large"]
        commands += [f"unlink /{name}" for name in names]
        run("debugfs", "-w", "-f", "-", image, stdin="\n".join(commands) + "\n")
    finally:
        shutil.rmtree(staging)
    run("e2fsck", "-fn", image)
    for path in ("/small.txt", "/medium.txt", "/sub", "/keep", "/mixed"):
        assert "Size of inline data" in debugfs(image, f"stat {path}"), path
    assert "File ACL: 0" not in debugfs(image, "stat /tiny.txt")


def hostile_htree(output):
    """Damaged htree indexes. Lookups fall back to reading the folder
    linearly, so these must only be survived (no hang, no crash)."""
    base = os.path.join(output, "ext4-htree-plain.img")
    block_size = 1024
    root = first_block(base, "/many") * block_size

    def root_byte(offset, value):
        def change(data):
            data[root + offset] = value
        return change

    def root_word(offset, value, width):
        def change(data):
            (put16 if width == 2 else put32)(data, root + offset, value)
        return change

    for name, change, description in (
            ("levels", root_byte(30, 7), "an htree root claiming 7 index levels"),
            ("info-length", root_byte(29, 200), "an htree root whose info length runs past the block"),
            ("count", root_word(34, 0xFFFF, 2), "an htree root counting 65535 entries"),
            ("limit", root_word(32, 0xFFFF, 2), "an htree root holding up to 65535 entries"),
            ("child-past-end", root_word(32 + 8 + 4, 0xFFFFFF, 4), "an htree entry naming a block past the folder"),
            ("child-self", root_word(32 + 8 + 4, 0, 4), "an htree entry naming the root itself")):
        image_name = f"ext4-htree-{name}.img"
        variant(output, "ext4-htree-plain.img", image_name, change)
        expect(image_name, "survives", description)


def hostile_extent_trees(output):
    """Damaged extent trees below the inode: each must be noticed as
    damage when the file is read."""
    staging = tempfile.mkdtemp(prefix="fs-image-sparse-")
    try:
        with open(os.path.join(staging, "deep.bin"), "wb") as file:
            for block in range(0, 3000, 2):
                file.seek(block * 1024)
                file.write(bytes([block % 251 + 1]) * 1024)
        make_ext(output, staging, "ext4-sparse.img", "-t", "ext4", "-J", "size=1", size_kib=8192)
        make_ext(output, staging, "ext4-sparse-plain.img", "-t", "ext4", "-J", "size=1", "-O", "^metadata_csum",
                 size_kib=8192)
    finally:
        shutil.rmtree(staging)
    assert "Level Entries" in debugfs(os.path.join(output, "ext4-sparse.img"), "ex /deep.bin")
    expect("ext4-sparse.img", "clean", "a file of 1500 extents, its tree two levels deep")

    def tree_change(base, edit):
        image = os.path.join(output, base)
        number = inode_number(image, "/deep.bin")

        def change(data):
            inode = ext_inode_offset(data, number)
            child = get32(data, inode + 40 + 12 + 4) | (get16(data, inode + 40 + 12 + 8) << 32)
            edit(data, inode, child * 1024)
        return change

    def leaf_depth(data, inode, leaf):
        put16(data, leaf + 6, 3)

    def leaf_entries(data, inode, leaf):
        put16(data, leaf + 2, get16(data, leaf + 4) + 1)

    def leaf_loop(data, inode, leaf):
        # The root claims two levels; the leaf, made an index, names itself.
        put16(data, inode + 40 + 6, 2)
        put16(data, leaf + 6, 1)
        put32(data, leaf + 12 + 4, leaf // 1024)
        put16(data, leaf + 12 + 8, 0)

    def leaf_extent_past_end(data, inode, leaf):
        put32(data, leaf + 12 + 8, 0x7FFFFFF0)

    def leaf_checksum(data, inode, leaf):
        data[leaf + 12 + 4] ^= 0x01

    for base, name, edit, description in (
            ("ext4-sparse-plain.img", "leaf-depth", leaf_depth, "an extent leaf claiming depth 3 under a depth-1 root"),
            ("ext4-sparse-plain.img", "leaf-entries", leaf_entries, "an extent leaf with more entries than it holds"),
            ("ext4-sparse-plain.img", "leaf-loop", leaf_loop, "an extent index block naming itself"),
            ("ext4-sparse-plain.img", "leaf-past-end", leaf_extent_past_end, "a tree entry naming a block past the end of the volume"),
            ("ext4-sparse.img", "leaf-checksum", leaf_checksum, "an extent leaf whose checksum does not match")):
        image_name = f"ext4-extent-{name}.img"
        variant(output, base, image_name, tree_change(base, edit))
        expect(image_name, "corrupted", description)


def checksum_images(output, image):
    """One byte of metadata changed under its checksum each (ext4.img has
    a single group, so a damaged bitmap or descriptor is noticed)."""
    victim = inode_number(image, "/victim")
    root_block = first_block(image, "/") * 1024
    descriptor = 2 * 1024

    def flip(offset_of):
        def change(data):
            data[offset_of(data)] ^= 0x10
        return change

    def bitmap(data, low, high):
        return (get32(data, descriptor + low) | (get32(data, descriptor + high) << 32)) * 1024

    for name, offset_of, expectation, description in (
            ("superblock", lambda data: SUPERBLOCK + 0x78, "refuse", "the superblock's checksum does not match"),
            ("descriptor", lambda data: descriptor + 0x0E, "corrupted", "a group descriptor's checksum does not match"),
            ("inode", lambda data: ext_inode_offset(data, victim) + 8, "corrupted",
             "an inode's checksum does not match"),
            ("block-bitmap", lambda data: bitmap(data, 0x00, 0x20) + 1000, "corrupted",
             "a block bitmap's checksum does not match"),
            ("inode-bitmap", lambda data: bitmap(data, 0x04, 0x24) + 200, "corrupted",
             "an inode bitmap's checksum does not match"),
            ("directory", lambda data: root_block + 12 + 8, "corrupted",
             "a folder block's checksum does not match")):
        image_name = f"ext4-checksum-{name}.img"
        variant(output, "ext4.img", image_name, flip(offset_of))
        expect(image_name, expectation, description)


def ext_images(output, staging):
    # ext2 without the file type feature: names may claim 16-bit lengths.
    ext2 = make_ext(output, staging, "ext2.img", "-t", "ext2", "-O", "^filetype,^dir_index",
                    size_kib=2048)
    expect("ext2.img", "clean", "ext2 without file types, undamaged")
    expect("ext2.img", "remount-clean", "the same mounted read-only, then remounted writable")
    root_block = first_block(ext2, "/")

    def long_name(data):
        # The last record of the root directory's first block claims a name
        # longer than any name can be (but within its record).
        block = root_block * 1024
        offset = 0
        while True:
            record_length = get16(data, block + offset + 4)
            if offset + record_length >= 1024:
                break
            offset += record_length
        record_length = get16(data, block + offset + 4)
        name_length = min(record_length - 8, 900)
        assert name_length > 255, "the last root record is too short"
        put16(data, block + offset + 6, name_length)
    variant(output, "ext2.img", "ext2-long-name.img", long_name)
    expect("ext2-long-name.img", "corrupted", "a directory record with a 16-bit name length past 255")

    # ext4 with extents, a journal and checksums: the fuzzer's base.
    ext4 = make_ext(output, staging, "ext4.img", "-t", "ext4", "-J", "size=1", size_kib=8192)
    expect("ext4.img", "clean", "ext4 with journal and metadata checksums, undamaged")
    expect("ext4.img", "remount-clean", "the same mounted read-only, then remounted writable")
    checksum_images(output, ext4)
    # Groups of 1024 blocks: mke2fs leaves the empty groups past the files
    # with block bitmaps never written (BLOCK_UNINIT), whose free blocks
    # count in the free space; a file must be able to use them all.
    make_ext(output, staging, "ext4-fill.img", "-t", "ext4", "-J", "size=1", "-g", "1024", size_kib=6144)
    expect("ext4-fill.img", "fills", "ext4 filled to the last block, uninitialized groups included")
    make_ext(output, staging, "ext2-fill.img", "-t", "ext2", size_kib=3072)
    expect("ext2-fill.img", "fills", "ext2 filled to the last block")
    # The same without checksums, for damage that is not hidden behind them.
    ext4 = make_ext(output, staging, "ext4-plain.img", "-t", "ext4", "-J", "size=1", "-O", "^metadata_csum",
                    size_kib=8192)
    expect("ext4-plain.img", "clean", "ext4 without checksums, undamaged")
    victim = inode_number(ext4, "/victim")
    journal_inode = 8

    def extent_entries(data):
        put16(data, ext_inode_offset(data, victim) + 40 + 2, 0xFFFF)
    variant(output, "ext4-plain.img", "ext4-extent-entries.img", extent_entries)
    expect("ext4-extent-entries.img", "corrupted", "an inode's extent root claims 65535 entries")

    def extent_depth(data):
        put16(data, ext_inode_offset(data, victim) + 40 + 6, 0xFFFF)
    variant(output, "ext4-plain.img", "ext4-extent-depth.img", extent_depth)
    expect("ext4-extent-depth.img", "corrupted", "an inode's extent tree claims depth 65535")

    def orphan_ring(data):
        put32(data, SUPERBLOCK + 0xE8, victim)
        put32(data, ext_inode_offset(data, victim) + 20, victim)
    variant(output, "ext4-plain.img", "ext4-orphan-ring.img", orphan_ring)
    expect("ext4-orphan-ring.img", "clean", "the orphan list comes back to its first inode")

    def orphan_journal(data):
        # Without names, as an orphan to be freed: settling it would free
        # the journal.
        put32(data, SUPERBLOCK + 0xE8, journal_inode)
        put16(data, ext_inode_offset(data, journal_inode) + 26, 0)
    variant(output, "ext4-plain.img", "ext4-orphan-journal.img", orphan_journal)
    expect("ext4-orphan-journal.img", "clean-damaged", "the orphan list names the journal inode, without links")

    def superblock_field(offset, value, width=4):
        def change(data):
            if width == 4:
                put32(data, SUPERBLOCK + offset, value)
            else:
                put16(data, SUPERBLOCK + offset, value)
        return change

    for name, offset, value, description in (
            ("blocks-per-group", 0x20, 1024 * 8 * 2, "more blocks per group than a bitmap block holds"),
            ("inodes-per-group-zero", 0x28, 0, "no inodes per group"),
            ("inodes-per-group-big", 0x28, 1024 * 8 + 8, "more inodes per group than a bitmap block holds"),
            ("log-block-size", 0x18, 30, "a block size of 2^40 bytes"),
            ("first-inode", 0x54, 2, "the first ordinary inode is the root"),
            ("inodes-count", 0x00, 0xFFFFFFFF, "more inodes than the groups have"),
            ("blocks-count", 0x04, 0xFFFFFFFF, "more blocks than the device")):
        image_name = f"ext4-{name}.img"
        variant(output, "ext4-plain.img", image_name, superblock_field(offset, value))
        expect(image_name, "refuse", description)


# --- FAT ------------------------------------------------------------------

def fat_geometry(data):
    bytes_per_sector = get16(data, 11)
    sectors_per_cluster = data[13]
    reserved = get16(data, 14)
    fats = data[16]
    root_entries = get16(data, 17)
    fat_size = get16(data, 22) or get32(data, 36)
    root_offset = (reserved + fats * fat_size) * bytes_per_sector
    data_offset = root_offset + root_entries * 32
    return dict(bytes_per_sector=bytes_per_sector, cluster=bytes_per_sector * sectors_per_cluster,
                fat_offset=reserved * bytes_per_sector, fat_size=fat_size * bytes_per_sector, fats=fats,
                root_offset=root_offset, root_entries=root_entries, data_offset=data_offset)


def make_fat(output, staging, name, bits, size_kib, label):
    image = os.path.join(output, name)
    if os.path.exists(image):
        os.remove(image)
    run("mkfs.fat", "-C", "-F", str(bits), "-n", label, image, str(size_kib))
    environment = dict(os.environ, MTOOLS_SKIP_CHECK="1")
    for entry in sorted(os.listdir(staging)):
        source = os.path.join(staging, entry)
        if os.path.islink(source):
            continue
        subprocess.run(["mcopy", "-s", "-i", image, source, "::/" + entry], check=True, env=environment)
    subprocess.run(["mmd", "-i", image, "::/A Long Folder Name"], check=True, env=environment)
    return image


def short_name_checksum(name):
    checksum = 0
    for byte in name:
        checksum = (((checksum & 1) << 7) + (checksum >> 1) + byte) & 0xFF
    return checksum


def long_name_part(ordinal_byte, checksum, text):
    units = [ord(character) for character in text] + [0]
    units += [0xFFFF] * (13 - len(units))
    record = bytearray(32)
    record[0] = ordinal_byte
    for index in range(5):
        put16(record, 1 + 2 * index, units[index])
    record[11] = 0x0F
    record[13] = checksum
    for index in range(6):
        put16(record, 14 + 2 * index, units[5 + index])
    for index in range(2):
        put16(record, 28 + 2 * index, units[11 + index])
    return record


def free_root_slot(data, geometry, count):
    for index in range(geometry["root_entries"] - count):
        offset = geometry["root_offset"] + index * 32
        if data[offset] == 0:
            return offset
    raise RuntimeError("no room in the root directory")


def fat_entry_offset(geometry, bits, cluster):
    if bits == 12:
        return geometry["fat_offset"] + cluster + cluster // 2
    return geometry["fat_offset"] + cluster * (bits // 8)


def set_fat_entry(data, geometry, bits, cluster, value):
    for copy in range(geometry["fats"]):
        offset = fat_entry_offset(geometry, bits, cluster) + copy * geometry["fat_size"]
        if bits == 12:
            pair = get16(data, offset)
            if cluster & 1:
                pair = (pair & 0x000F) | ((value & 0xFFF) << 4)
            else:
                pair = (pair & 0xF000) | (value & 0xFFF)
            put16(data, offset, pair)
        elif bits == 16:
            put16(data, offset, value)
        else:
            put32(data, offset, value)


def find_root_record(data, geometry, short_name):
    for index in range(geometry["root_entries"]):
        offset = geometry["root_offset"] + index * 32
        if bytes(data[offset:offset + 11]) == short_name:
            return offset
    raise RuntimeError(f"no record {short_name!r}")


def fat_images(output, staging):
    make_fat(output, staging, "fat12.img", 12, 1440, "FAT12")
    expect("fat12.img", "clean", "FAT12, undamaged")
    make_fat(output, staging, "fat16.img", 16, 16 * 1024, "FAT16")
    expect("fat16.img", "clean", "FAT16, undamaged")
    make_fat(output, staging, "fat32.img", 32, 40 * 1024, "FAT32")
    expect("fat32.img", "clean", "FAT32, undamaged")
    expect("fat32.img", "remount-clean", "the same mounted read-only, then remounted writable")

    def ordinal_zero(data):
        # A complete long name followed by one more part numbered 0 with
        # the same checksum, then the short record.
        geometry = fat_geometry(data)
        short_name = b"ZERO    TXT"
        checksum = short_name_checksum(short_name)
        offset = free_root_slot(data, geometry, 3)
        data[offset:offset + 32] = long_name_part(0x41, checksum, "zero.txt")
        data[offset + 32:offset + 64] = long_name_part(0x80, checksum, "overflow")
        short = bytearray(32)
        short[0:11] = short_name
        short[11] = 0x20
        data[offset + 64:offset + 96] = short
    variant(output, "fat12.img", "fat12-ordinal-zero.img", ordinal_zero)
    expect("fat12-ordinal-zero.img", "clean", "a long name part numbered 0 after a complete long name")

    def directory_ring(data):
        # The cluster chain of a folder comes back to itself and holds no
        # end marker.
        geometry = fat_geometry(data)
        record = find_root_record(data, geometry, b"DOCS       ")
        cluster = get16(data, record + 26)
        set_fat_entry(data, geometry, 12, cluster, cluster)
        start = geometry["data_offset"] + (cluster - 2) * geometry["cluster"]
        for offset in range(start + 64, start + geometry["cluster"], 32):
            data[offset] = 0xE5
            data[offset + 11] = 0x20
    variant(output, "fat12.img", "fat12-directory-ring.img", directory_ring)
    expect("fat12-directory-ring.img", "corrupted", "a folder's cluster chain loops with no end marker")

    def file_ring(data):
        geometry = fat_geometry(data)
        record = find_root_record(data, geometry, b"BIG     BIN")
        cluster = get16(data, record + 26)
        set_fat_entry(data, geometry, 12, cluster, cluster)
    variant(output, "fat12.img", "fat12-file-ring.img", file_ring)
    expect("fat12-file-ring.img", "survives", "a file's cluster chain loops")

    def small_fat(data):
        put16(data, 22, 1)
    variant(output, "fat16.img", "fat16-small-fat.img", small_fat)
    expect("fat16-small-fat.img", "refuse", "the FAT is too small for the clusters")

    # FAT32 keeps a copy of its boot sector (at sector 6): damage meant to
    # be refused goes into both.
    def both_boot_sectors(change):
        def apply(data):
            backup = get16(data, 50) * get16(data, 11)
            change(data, 0)
            change(data, backup)
        return apply

    def active_fat(data, base):
        put16(data, base + 40, 0x85)
    variant(output, "fat32.img", "fat32-active-fat.img", both_boot_sectors(active_fat))
    expect("fat32-active-fat.img", "refuse", "the active FAT is number 5 of 2")

    def many_clusters(data, base):
        put32(data, base + 32, 0xFFFFFFFF)
    variant(output, "fat32.img", "fat32-many-clusters.img", both_boot_sectors(many_clusters))
    expect("fat32-many-clusters.img", "refuse", "more clusters than FAT32 entries can name")

    def zero_sector(data, base):
        data[base:base + 512] = bytes(512)
    variant(output, "fat32.img", "fat32-zeroed-boot.img", lambda data: zero_sector(data, 0))
    expect("fat32-zeroed-boot.img", "backup", "the main boot sector zeroed: mounted from the copy at sector 6")
    expect("fat32-zeroed-boot.img", "remount-backup", "the same read-only first: repaired by the remount")
    variant(output, "fat32.img", "fat32-damaged-boot.img", lambda data: active_fat(data, 0))
    expect("fat32-damaged-boot.img", "backup", "the main boot sector names an active FAT that does not exist")
    variant(output, "fat32.img", "fat32-zeroed-boot-sectors.img", both_boot_sectors(zero_sector))
    expect("fat32-zeroed-boot-sectors.img", "refuse", "both boot sectors zeroed")
    variant(output, "fat16.img", "fat16-zeroed-boot.img", lambda data: zero_sector(data, 0))
    expect("fat16-zeroed-boot.img", "refuse", "FAT16 keeps no copy of a zeroed boot sector")

    def stale_copy_under_ext(data):
        # An ext superblock's magic number over a FAT32 whose boot sector
        # is gone: the stale copy must not be taken.
        zero_sector(data, 0)
        put16(data, 1080, 0xEF53)
    variant(output, "fat32.img", "fat32-stale-copy.img", stale_copy_under_ext)
    expect("fat32-stale-copy.img", "refuse", "a FAT32 copy on a device that carries an ext signature")


# --- exFAT ----------------------------------------------------------------

def exfat_geometry(data):
    sector = 1 << data[108]
    cluster = sector << data[109]
    return dict(sector=sector, cluster=cluster, fat_offset=get32(data, 80) * sector,
                heap_offset=get32(data, 88) * sector, cluster_count=get32(data, 92), root=get32(data, 96))


def exfat_fix_boot_checksum(data, base, sector):
    """Writes the checksum of the boot region at BASE into its sector 11."""
    checksum = 0
    for index in range(11 * sector):
        if index in (106, 107, 112):
            continue
        checksum = (((checksum & 1) << 31) | (checksum >> 1)) + data[base + index]
        checksum &= 0xFFFFFFFF
    for offset in range(base + 11 * sector, base + 12 * sector, 4):
        put32(data, offset, checksum)


def exfat_cluster_offset(geometry, cluster):
    return geometry["heap_offset"] + (cluster - 2) * geometry["cluster"]


def exfat_set_checksum(entries):
    checksum = 0
    for index, byte in enumerate(entries):
        if index in (2, 3):
            continue
        checksum = (((checksum & 1) << 15) + (checksum >> 1) + byte) & 0xFFFF
    return checksum


def exfat_name_hash(name):
    hash_value = 0
    for character in name.upper():
        unit = ord(character)
        for byte in (unit & 0xFF, unit >> 8):
            hash_value = (((hash_value & 1) << 15) + (hash_value >> 1) + byte) & 0xFFFF
    return hash_value


def exfat_entry_set(name, attributes, first_cluster, length, contiguous=True):
    file_entry = bytearray(32)
    file_entry[0] = 0x85
    name_entries = (len(name) + 14) // 15
    file_entry[1] = 1 + name_entries
    put16(file_entry, 4, attributes)
    stream = bytearray(32)
    stream[0] = 0xC0
    stream[1] = 0x01 | (0x02 if contiguous else 0)
    stream[3] = len(name)
    put16(stream, 4, exfat_name_hash(name))
    struct.pack_into("<Q", stream, 8, length)
    put32(stream, 20, first_cluster)
    struct.pack_into("<Q", stream, 24, length)
    entries = file_entry + stream
    for part in range(name_entries):
        entry = bytearray(32)
        entry[0] = 0xC1
        for index, character in enumerate(name[part * 15:part * 15 + 15]):
            put16(entry, 2 + 2 * index, ord(character))
        entries += entry
    put16(entries, 2, exfat_set_checksum(entries))
    return entries


class ExFatBuilder:
    """Adds files and folders to a freshly made exFAT image."""

    def __init__(self, data):
        self.data = data
        self.geometry = exfat_geometry(data)
        root = exfat_cluster_offset(self.geometry, self.geometry["root"])
        self.bitmap = None
        for offset in range(root, root + self.geometry["cluster"], 32):
            if data[offset] == 0x81:
                self.bitmap = exfat_cluster_offset(self.geometry, get32(data, offset + 20))
        assert self.bitmap is not None

    def take_clusters(self, count):
        """Marks COUNT free clusters in a row allocated; the first one."""
        run_start, run_length = None, 0
        for index in range(self.geometry["cluster_count"]):
            if self.data[self.bitmap + index // 8] & (1 << (index % 8)):
                run_start, run_length = None, 0
                continue
            if run_start is None:
                run_start = index
            run_length += 1
            if run_length == count:
                for taken in range(run_start, run_start + count):
                    self.data[self.bitmap + taken // 8] |= 1 << (taken % 8)
                return run_start + 2
        raise RuntimeError("the exFAT image is full")

    def place(self, directory_cluster, entries):
        start = exfat_cluster_offset(self.geometry, directory_cluster)
        for offset in range(start, start + self.geometry["cluster"] - len(entries), 32):
            if self.data[offset] == 0:
                self.data[offset:offset + len(entries)] = entries
                return offset
        raise RuntimeError("the exFAT folder is full")

    def add_file(self, directory_cluster, name, contents, chained=False):
        count = max(1, (len(contents) + self.geometry["cluster"] - 1) // self.geometry["cluster"])
        first = self.take_clusters(count)
        offset = exfat_cluster_offset(self.geometry, first)
        self.data[offset:offset + len(contents)] = contents
        if chained:
            for cluster in range(first, first + count):
                following = cluster + 1 if cluster + 1 < first + count else 0xFFFFFFFF
                put32(self.data, self.geometry["fat_offset"] + cluster * 4, following)
        return self.place(directory_cluster, exfat_entry_set(name, 0x20, first, len(contents),
                                                             contiguous=not chained))

    def add_folder(self, directory_cluster, name):
        first = self.take_clusters(1)
        offset = exfat_cluster_offset(self.geometry, first)
        self.data[offset:offset + self.geometry["cluster"]] = bytes(self.geometry["cluster"])
        self.place(directory_cluster, exfat_entry_set(name, 0x10, first, self.geometry["cluster"]))
        return first


def exfat_images(output):
    image = os.path.join(output, "exfat.img")
    write(image, bytes(8 * 1024 * 1024))
    run("mkfs.exfat", "-q", "-L", "EXFAT", image)
    data = read(image)
    builder = ExFatBuilder(data)
    root = builder.geometry["root"]
    builder.add_file(root, "readme.txt", b"hello from exFAT\n")
    builder.add_file(root, "chained.bin", bytes(40000), chained=True)
    folder = builder.add_folder(root, "A Long Folder Name")
    builder.add_file(folder, "inside.txt", b"inside\n" * 50)
    write(image, data)
    expect("exfat.img", "clean", "exFAT, undamaged")
    expect("exfat.img", "remount-clean", "the same mounted read-only, then remounted writable")

    def root_ring(data):
        geometry = exfat_geometry(data)
        root_offset = exfat_cluster_offset(geometry, geometry["root"])
        for offset in range(root_offset, root_offset + geometry["cluster"], 32):
            if data[offset] == 0:
                data[offset] = 0x05
        put32(data, geometry["fat_offset"] + geometry["root"] * 4, geometry["root"])
    variant(output, "exfat.img", "exfat-root-ring.img", root_ring)
    expect("exfat-root-ring.img", "corrupted", "the root folder's chain loops with no end marker")

    def file_ring(data):
        geometry = exfat_geometry(data)
        first = None
        root_offset = exfat_cluster_offset(geometry, geometry["root"])
        for offset in range(root_offset, root_offset + geometry["cluster"], 32):
            if data[offset] == 0xC0 and not data[offset + 1] & 0x02:
                first = get32(data, offset + 20)
        put32(data, geometry["fat_offset"] + first * 4, first)
    variant(output, "exfat.img", "exfat-file-ring.img", file_ring)
    expect("exfat-file-ring.img", "survives", "a file's cluster chain loops")

    def wrapping_file(data):
        geometry = exfat_geometry(data)
        root_offset = exfat_cluster_offset(geometry, geometry["root"])
        for offset in range(root_offset, root_offset + geometry["cluster"], 32):
            if data[offset] == 0xC0 and data[offset + 1] & 0x02:
                put32(data, offset + 20, 0xFFFFFFF0)
                break
        # The set checksum no longer matches: fix it.
        for offset in range(root_offset, root_offset + geometry["cluster"], 32):
            if data[offset] == 0x85:
                count = data[offset + 1] + 1
                entries = data[offset:offset + 32 * count]
                put16(data, offset + 2, exfat_set_checksum(entries))
    variant(output, "exfat.img", "exfat-wrapping-file.img", wrapping_file)
    expect("exfat-wrapping-file.img", "corrupted", "a contiguous file starting at cluster 0xFFFFFFF0")

    # The main boot region is sectors 0-11 and its backup 12-23; damage
    # meant to be refused goes into both, with their checksums put right
    # so that the damage itself is what is refused.
    def both_boot_regions(change):
        def apply(data):
            sector = 1 << data[108]
            for base in (0, 12 * sector):
                change(data, base)
                exfat_fix_boot_checksum(data, base, sector)
        return apply

    def many_clusters(data, base):
        put32(data, base + 92, 0xFFFFFFF0)
    variant(output, "exfat.img", "exfat-many-clusters.img", both_boot_regions(many_clusters))
    expect("exfat-many-clusters.img", "refuse", "more clusters than the device holds")

    def zero_boot_sector(data, base):
        data[base:base + 512] = bytes(512)

    def damage_extended_boot_sector(data, base):
        data[base + 512 + 100] ^= 0x5A

    variant(output, "exfat.img", "exfat-zeroed-boot.img", lambda data: zero_boot_sector(data, 0))
    expect("exfat-zeroed-boot.img", "backup", "the main boot sector zeroed: mounted from the backup region")
    expect("exfat-zeroed-boot.img", "remount-backup", "the same read-only first: repaired by the remount")
    variant(output, "exfat.img", "exfat-bad-boot-checksum.img", lambda data: damage_extended_boot_sector(data, 0))
    expect("exfat-bad-boot-checksum.img", "backup", "an extended boot sector damaged: the main checksum fails")

    def both_damaged(data):
        sector = 1 << data[108]
        damage_extended_boot_sector(data, 0)
        damage_extended_boot_sector(data, 12 * sector)
    variant(output, "exfat.img", "exfat-bad-boot-checksums.img", both_damaged)
    expect("exfat-bad-boot-checksums.img", "refuse", "neither boot region's checksum matches")

    def short_bitmap(data):
        geometry = exfat_geometry(data)
        root_offset = exfat_cluster_offset(geometry, geometry["root"])
        for offset in range(root_offset, root_offset + geometry["cluster"], 32):
            if data[offset] == 0x81:
                struct.pack_into("<Q", data, offset + 24, 1)
    variant(output, "exfat.img", "exfat-short-bitmap.img", short_bitmap)
    expect("exfat-short-bitmap.img", "refuse", "an allocation bitmap with fewer bits than clusters")


# --- NTFS -----------------------------------------------------------------

NTFS_TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "ntfs-tool.py")


def ntfs_tool(*arguments):
    run(sys.executable, "-I", NTFS_TOOL, *arguments)


def make_ntfs(output, staging, name, size_mib):
    image = os.path.join(output, name)
    write(image, bytes(size_mib * 1024 * 1024))
    run("mkntfs", "-q", "-F", "-L", "NTFSTEST", image)
    if staging:
        ntfs_tool("populate", image, staging)
    return image


def compressible_text(length):
    """The text NtfsScenarios.TextPattern makes."""
    out = bytearray()
    index = 0
    while index < length:
        line = f"line {index // 40} of a file that compresses well\n".encode()
        out += line
        index += len(line)
    return bytes(out[:length])


def ntfs_images(output, staging):
    make_ntfs(output, staging, "ntfs.img", 8)
    expect("ntfs.img", "clean", "NTFS made by mkntfs, files copied in by ntfscp, undamaged")
    expect("ntfs.img", "remount-clean", "the same mounted read-only, then remounted writable")
    make_ntfs(output, staging, "ntfs-index.img", 16)
    expect("ntfs-index.img", "scenario-ntfs-index", "hundreds of names added, renamed and removed")
    make_ntfs(output, staging, "ntfs-data.img", 8)
    expect("ntfs-data.img", "scenario-ntfs-data", "a file growing out of its record, cut short and lengthened")

    image = make_ntfs(output, staging, "ntfs-features.img", 8)
    extra = tempfile.mkdtemp(prefix="ntfs-features-")
    try:
        def put(name, data):
            path = os.path.join(extra, name)
            with open(path, "wb") as file:
                file.write(data)
            return path
        run("ntfscp", "-q", image, put("compressed.txt", compressible_text(200000)), "compressed.txt")
        ntfs_tool("compress", image, "compressed.txt")
        pattern = bytearray(16 * 4096)
        for index in range(len(pattern)):
            if (index // 4096) % 4 != 1:
                pattern[index] = 1 + index % 7
        run("ntfscp", "-q", image, put("sparse.bin", bytes(pattern)), "sparse.bin")
        for cluster in (1, 5, 9, 13):
            ntfs_tool("sparsify", image, "sparse.bin", str(cluster), "1")
        empty = put("empty", b"")
        for name, target, kind in (("link-relative", "hello.txt", "symlink"),
                                   ("link-absolute", "/docs/nested/deep.txt", "symlink"),
                                   ("link-wsl", "../hello.txt", "lx")):
            run("ntfscp", "-q", image, empty, name)
            ntfs_tool("link", image, name, target, "--kind", kind)
        ntfs_tool("mkdir", image, "junction")
        ntfs_tool("link", image, "junction", "/docs", "--kind", "junction")
        run("ntfscp", "-q", image, put("secret.txt", b"not really encrypted\n"), "secret.txt")
        ntfs_tool("set-attributes", image, "secret.txt", "--encrypted")
        ntfs_tool("mkdir", image, "Long folder name", "--dos-name", "LONGFO~1")
        run("ntfscp", "-q", image, put("streams.txt", b"main stream\n"), "streams.txt")
        for index in range(12):
            run("ntfscp", "-q", "-N", f"stream{index}", image, put("stream", bytes([65 + index]) * 300),
                "streams.txt")
        ntfs_tool("free-leaked", image)
        run("ntfscp", "-q", image, put("hidden.txt", b"hidden\n"), "hidden.txt")
        ntfs_tool("set-attributes", image, "hidden.txt", "--hidden", "--system")
    finally:
        shutil.rmtree(extra)
    expect("ntfs-features.img", "scenario-ntfs-features",
           "compressed, sparse, encrypted files, links, a DOS name, named streams")

    image = make_ntfs(output, staging, "ntfs-dirty.img", 8)
    ntfs_tool("volume-flags", image, "1")
    expect("ntfs-dirty.img", "readonly", "the volume is marked dirty: chkdsk is due")
    image = make_ntfs(output, staging, "ntfs-journal.img", 8)
    ntfs_tool("log-restart", image, "--unclean")
    expect("ntfs-journal.img", "readonly", "$LogFile holds changes to replay (Windows stopped)")
    image = make_ntfs(output, staging, "ntfs-logged-clean.img", 8)
    ntfs_tool("log-restart", image)
    expect("ntfs-logged-clean.img", "clean", "$LogFile as Windows leaves it after a clean shut down")
    image = make_ntfs(output, staging, "ntfs-fast-startup.img", 8)
    ntfs_tool("log-restart", image, "--version", "2.0")
    expect("ntfs-fast-startup.img", "readonly", "$LogFile as Windows 8 and later leave it with Fast Startup")
    image = make_ntfs(output, staging, "ntfs-hibernated.img", 8)
    hibernation = tempfile.mkdtemp(prefix="ntfs-hibernated-")
    try:
        path = os.path.join(hibernation, "hiberfil.sys")
        with open(path, "wb") as file:
            file.write(b"hibr" + bytes(8188))
        run("ntfscp", "-q", image, path, "hiberfil.sys")
    finally:
        shutil.rmtree(hibernation)
    expect("ntfs-hibernated.img", "readonly", "Windows hibernated on the volume")

    def record_magic(data):
        boot = data[:512]
        cluster = struct.unpack_from("<H", boot, 11)[0] * boot[13]
        mft = struct.unpack_from("<Q", boot, 0x30)[0] * cluster
        data[mft + 5 * 1024:mft + 5 * 1024 + 4] = b"XXXX"
    variant(output, "ntfs.img", "ntfs-root-record.img", record_magic)
    expect("ntfs-root-record.img", "corrupted", "the root folder's record is not a record")


# --- HFS+ -----------------------------------------------------------------

HFSPLUS_TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "hfsplus-tool.py")
HFSPLUS_COMPRESSED = (("zlib-inline", 30000), ("zlib-rsrc", 200000), ("lzvn-inline", 30000), ("lzvn-rsrc", 200000),
                      ("lzfse-rsrc", 200000), ("raw-inline", 30000), ("raw-rsrc", 200000))


def hfsplus_tool(*arguments):
    return run(sys.executable, "-I", HFSPLUS_TOOL, *arguments)


def hfsplus_staging(folder):
    """What HfsPlusScenarios.ReadFeatures expects to find."""
    def put(relative, data, mode=None):
        path = os.path.join(folder, relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as file:
            file.write(data)
        if mode is not None:
            os.chmod(path, mode)
        return path
    put("hello.txt", b"hello\n")
    for index in range(300):
        put(f"docs/file{index:03d}", f"file {index}\n".encode())
    put("docs/deep/deeper/note.txt", b"deep\n")
    for kind, size in HFSPLUS_COMPRESSED:
        put(f"compressed/{kind}.txt", compressible_text(size))
    put("compressed/sample.txt", apple_compression.lzfse_sample_text())
    put("frag.bin", bytes((index * 7) % 251 for index in range(20 * 4096 + 100)))
    os.symlink("hello.txt", os.path.join(folder, "link-to-hello"))
    os.symlink("/nowhere/x", os.path.join(folder, "dangling"))
    shared = put("hard1", b"shared\n")
    os.link(shared, os.path.join(folder, "docs", "hard2"))
    os.link(shared, os.path.join(folder, "hard3"))
    put("mode600.txt", b"secret\n", 0o600)
    put("caf\u00e9.txt", b"cafe\n")
    put("a:b.txt", b"colon\n")
    os.makedirs(os.path.join(folder, "empty"))
    put("big.bin", bytes(300 * 1024))
    put("victim", bytes(80 * 1024))


def make_hfsplus(output, staging, name, size_mib, *options, leaf_records=None):
    image = os.path.join(output, name)
    hfsplus_tool("format", image, str(size_mib), *options)
    if staging:
        arguments = ["populate", image, staging, "--fragment", "frag.bin"]
        for kind, _ in HFSPLUS_COMPRESSED:
            arguments += ["--compress", f"{kind}:compressed/{kind}.txt"]
        arguments += ["--compress", "lzfse-rsrc:compressed/sample.txt"]
        if leaf_records:
            arguments += ["--leaf-records", str(leaf_records)]
        hfsplus_tool(*arguments)
    return image


def hfsplus_header(data, change):
    """Applies CHANGE to the volume header (offset 1024) of DATA."""
    header = data[1024:1536]
    change(header)
    data[1024:1536] = header


def hfsplus_node(data, fork_offset, node):
    """Where node NODE of the special file whose fork is at FORK_OFFSET in
    the volume header lies (its first eight extents only)."""
    block_size = struct.unpack_from(">I", data, 1024 + 40)[0]
    first = struct.unpack_from(">I", data, 1024 + fork_offset + 16)[0] * block_size
    node_size = struct.unpack_from(">H", data, first + 14 + 18)[0]
    position = node * node_size
    for index in range(8):
        start, count = struct.unpack_from(">II", data, 1024 + fork_offset + 16 + 8 * index)
        if position < count * block_size:
            return start * block_size + position
        position -= count * block_size
    raise ValueError("node past the first extents")


def hfsplus_images(output):
    staging = tempfile.mkdtemp(prefix="hfsplus-staging-")
    try:
        hfsplus_staging(staging)
        make_hfsplus(output, staging, "hfsplus.img", 8, leaf_records=8)
        expect("hfsplus.img", "clean", "HFS+ made by hfsplus-tool.py, files copied in, undamaged")
        expect("hfsplus.img", "remount-clean", "the same mounted read-only, then remounted writable")
        expect("hfsplus.img", "scenario-hfsplus-features",
               "compressed files (zlib, LZVN, LZFSE, stored), many extents, hard links, symbolic links, names")
        expect("hfsplus.img", "scenario-hfsplus-links", "hard links made and removed, a file removed while open")
        make_hfsplus(output, staging, "hfsx-journaled.img", 8, "--hfsx", "--case-sensitive", "--journal")
        expect("hfsx-journaled.img", "clean", "case-sensitive HFSX with a journal, undamaged")
        expect("hfsx-journaled.img", "scenario-hfsplus-case-sensitive", "another case is another name")
        expect("hfsx-journaled.img", "scenario-hfsplus-links", "hard links on a journaled volume")
        make_hfsplus(output, staging, "hfsx-folded.img", 8, "--hfsx", "--journal")
        expect("hfsx-folded.img", "scenario-hfsplus-features", "case-insensitive HFSX with a journal")
        make_hfsplus(output, None, "hfsplus-tree.img", 16)
        expect("hfsplus-tree.img", "scenario-hfsplus-tree", "hundreds of names added and removed, files grown")
        make_hfsplus(output, None, "hfsx-tree.img", 16, "--hfsx", "--case-sensitive", "--journal")
        expect("hfsx-tree.img", "scenario-hfsplus-tree", "the same, journaled")
        make_hfsplus(output, None, "hfsplus-fills.img", 4)
        expect("hfsplus-fills.img", "fills", "a file takes all the free space")

        # The journal holds the last change: a Mac that stopped.
        image = make_hfsplus(output, staging, "hfsplus-replayed.img", 8, "--journal")
        crash = tempfile.mkdtemp(prefix="hfsplus-crash-")
        try:
            os.makedirs(os.path.join(crash, "replayed"))
            with open(os.path.join(crash, "replayed", "after-crash.txt"), "wb") as file:
                file.write(b"made before the crash\n")
            hfsplus_tool("populate", image, crash, "--in-journal")
        finally:
            shutil.rmtree(crash)
        expect("hfsplus-replayed.img", "scenario-hfsplus-replayed", "the journal is replayed by a writable mount")
        expect("hfsplus-replayed.img", "remount-scenario-hfsplus-replayed",
               "mounted read-only (replayed in memory), then remounted writable (replayed on disk)")
    finally:
        shutil.rmtree(staging)

    def unmounted_clear(header):
        struct.pack_into(">I", header, 4, struct.unpack_from(">I", header, 4)[0] & ~0x100)
    variant(output, "hfsplus.img", "hfsplus-dirty.img", lambda data: hfsplus_header(data, unmounted_clear))
    expect("hfsplus-dirty.img", "readonly", "not unmounted cleanly and no journal: fsck_hfs is due")

    def software_lock(header):
        struct.pack_into(">I", header, 4, struct.unpack_from(">I", header, 4)[0] | 0x8000)
    variant(output, "hfsplus.img", "hfsplus-locked.img", lambda data: hfsplus_header(data, software_lock))
    expect("hfsplus-locked.img", "readonly", "the volume is locked")

    def bad_journal(data):
        info = struct.unpack_from(">I", data, 1024 + 12)[0] * 4096
        journal = struct.unpack_from(">Q", data, info + 36)[0]
        data[journal + 32] ^= 0xFF
    variant(output, "hfsplus-replayed.img", "hfsplus-bad-journal.img", bad_journal)
    expect("hfsplus-bad-journal.img", "readonly", "the journal header's checksum is wrong")

    def bad_signature(data):
        data[1024:1026] = b"XY"
        data[-1024:-1022] = b"XY"
    variant(output, "hfsplus.img", "hfsplus-signature.img", bad_signature)
    expect("hfsplus-signature.img", "refuse", "no volume signature")

    def catalog_root(data):
        root = struct.unpack_from(">I", data, hfsplus_node(data, 272, 0) + 14 + 2)[0]
        data[hfsplus_node(data, 272, root) + 8] = 7
    variant(output, "hfsplus.img", "hfsplus-catalog-root.img", catalog_root)
    expect("hfsplus-catalog-root.img", "corrupted", "the catalog's root node is of no kind")

    def catalog_loop(data):
        first_leaf = struct.unpack_from(">I", data, hfsplus_node(data, 272, 0) + 14 + 10)[0]
        struct.pack_into(">I", data, hfsplus_node(data, 272, first_leaf), first_leaf)
    variant(output, "hfsplus.img", "hfsplus-leaf-loop.img", catalog_loop)
    expect("hfsplus-leaf-loop.img", "survives", "the first catalog leaf links to itself")

    def overflow_lost(data):
        root = struct.unpack_from(">I", data, hfsplus_node(data, 192, 0) + 14 + 2)[0]
        struct.pack_into(">H", data, hfsplus_node(data, 192, root) + 10, 0)
    variant(output, "hfsplus.img", "hfsplus-overflow-lost.img", overflow_lost)
    expect("hfsplus-overflow-lost.img", "survives", "the extents overflow file's root lists nothing")


APFS_TOOL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "apfs-tool.py")


def apfs_tool(*arguments):
    return run(sys.executable, "-I", APFS_TOOL, *arguments)


def apfs_staging(folder):
    """What ApfsScenarios expects: HFS+'s files, a sparse file and the
    original of a clone."""
    hfsplus_staging(folder)
    with open(os.path.join(folder, "sparse.bin"), "wb") as file:
        for block in range(16):
            file.write(bytes(4096) if block % 4 == 1 else bytes([1 + block % 7]) * 4096)
    with open(os.path.join(folder, "original.bin"), "wb") as file:
        file.write(bytes((index * 13) % 256 for index in range(50000)))


def apfs_fletcher64(block):
    """The checksum of an APFS object (its first eight bytes)."""
    first = second = 0
    for (word,) in struct.iter_unpack("<I", bytes(block[8:])):
        first = (first + word) % 0xFFFFFFFF
        second = (second + first) % 0xFFFFFFFF
    low = 0xFFFFFFFF - ((first + second) % 0xFFFFFFFF)
    high = 0xFFFFFFFF - ((first + low) % 0xFFFFFFFF)
    return (high << 32) | low


def apfs_block(data, number, change=None):
    """Applies CHANGE to block NUMBER of DATA and sets its checksum again
    (CHANGE None: the checksum is spoilt instead)."""
    block = data[number * 4096:(number + 1) * 4096]
    if change is None:
        block[0] ^= 0xFF
    else:
        change(block)
        struct.pack_into("<Q", block, 0, apfs_fletcher64(block))
    data[number * 4096:(number + 1) * 4096] = block


def apfs_map_lookup(data, omap_block, oid):
    """The block object map OMAP_BLOCK gives OID (its tree one leaf, as in
    the small images apfs-tool.py writes)."""
    tree = struct.unpack_from("<Q", data, omap_block * 4096 + 48)[0] * 4096
    count = struct.unpack_from("<I", data, tree + 36)[0]
    toc_offset, toc_length = struct.unpack_from("<HH", data, tree + 40)
    keys = tree + 56 + toc_offset + toc_length
    values = tree + 4096 - 40
    for index in range(count):
        key_offset, value_offset = struct.unpack_from("<HH", data, tree + 56 + toc_offset + 4 * index)
        if struct.unpack_from("<Q", data, keys + key_offset)[0] == oid:
            return struct.unpack_from("<Q", data, values - value_offset + 8)[0]
    raise ValueError(f"object {oid:#x} is not mapped")


def apfs_volume_blocks(data):
    """The first volume's superblock and file-system tree root blocks."""
    container_omap = struct.unpack_from("<Q", data, 160)[0]
    volume = apfs_map_lookup(data, container_omap, struct.unpack_from("<Q", data, 184)[0])
    volume_omap = struct.unpack_from("<Q", data, volume * 4096 + 128)[0]
    root = apfs_map_lookup(data, volume_omap, struct.unpack_from("<Q", data, volume * 4096 + 136)[0])
    return volume, root


def make_apfs(output, name, size_mib, *volumes, options=()):
    image = os.path.join(output, name)
    arguments = ["build", image, str(size_mib)]
    for volume in volumes:
        arguments += ["--volume", volume]
    apfs_tool(*arguments, *options)
    return image


def apfs_images(output):
    staging = tempfile.mkdtemp(prefix="apfs-staging-")
    small = tempfile.mkdtemp(prefix="apfs-small-")
    try:
        apfs_staging(staging)
        options = ["--fragment", "frag.bin", "--sparse", "sparse.bin", "--clone", "clone.bin=original.bin",
                   "--xattr", "hello.txt:user.note:a-note"]
        for kind, _ in HFSPLUS_COMPRESSED:
            options += ["--compress", f"{kind}:compressed/{kind}.txt"]
        options += ["--compress", "lzfse-rsrc:compressed/sample.txt"]
        make_apfs(output, "apfs.img", 32, f"label=Data,source={staging},role=data", options=options)
        expect("apfs.img", "read-scenario-apfs-features",
               "APFS made by apfs-tool.py: compressed, sparse, cloned and fragmented files, links, names")
        expect("apfs.img", "readonly", "a writable mount stays read-only (writing is not supported)")
        expect("apfs.img", "remount-readonly", "a writable remount is refused")
        make_apfs(output, "apfs-sensitive.img", 32, f"label=Data,source={staging},case=sensitive", options=options)
        expect("apfs-sensitive.img", "read-scenario-apfs-case-sensitive", "another case is another name")
        make_apfs(output, "apfs-unhashed.img", 32,
                  f"label=Data,source={staging},case=sensitive,normalization=sensitive", options=options)
        expect("apfs-unhashed.img", "read-scenario-apfs-unhashed",
               "names kept without hashes: another case or another normalization is another name")

        for folder, text in (("other", b"other\n"), ("data", b"data\n")):
            os.makedirs(os.path.join(small, folder))
            with open(os.path.join(small, folder, folder + ".txt"), "wb") as file:
                file.write(text)
        other = os.path.join(small, "other")
        data = os.path.join(small, "data")
        make_apfs(output, "apfs-volumes.img", 32, f"label=Locked,source={data},role=data,encrypted=1",
                  f"label=Other,source={other}", f"label=Data,source={data},role=data")
        expect("apfs-volumes.img", "read-scenario-apfs-volumes",
               "three volumes: an encrypted one passed over, the data volume mounted")
        make_apfs(output, "apfs-encrypted.img", 16, f"label=Locked,source={data},encrypted=1")
        expect("apfs-encrypted.img", "refuse", "the only volume is encrypted (FileVault)")
        make_apfs(output, "apfs-small.img", 16, f"label=Small,source={other}")
        expect("apfs-small.img", "readonly", "a small container, one volume")
    finally:
        shutil.rmtree(staging)
        shutil.rmtree(small)

    def bad_magic(data):
        data[32:36] = b"XXXX"
    variant(output, "apfs-small.img", "apfs-signature.img", bad_magic)
    expect("apfs-signature.img", "refuse", "no container superblock")

    def fusion(data):
        def set_fusion(block):
            struct.pack_into("<Q", block, 64, struct.unpack_from("<Q", block, 64)[0] | 0x100)
        apfs_block(data, 0, set_fusion)
        base, count = struct.unpack_from("<Q", data, 112)[0], struct.unpack_from("<I", data, 104)[0]
        for number in range(base, base + count):
            if data[number * 4096 + 32:number * 4096 + 36] == b"NXSB":
                apfs_block(data, number, set_fusion)
    variant(output, "apfs-small.img", "apfs-fusion.img", fusion)
    expect("apfs-fusion.img", "refuse", "a Fusion container (two devices)")

    def checkpoint_spoilt(data):
        base, count = struct.unpack_from("<Q", data, 112)[0], struct.unpack_from("<I", data, 104)[0]
        for number in range(base, base + count):
            if data[number * 4096 + 32:number * 4096 + 36] == b"NXSB":
                apfs_block(data, number)
    variant(output, "apfs-small.img", "apfs-checkpoint.img", checkpoint_spoilt)
    expect("apfs-checkpoint.img", "readonly", "the checkpoint's superblock is damaged: block 0's copy serves")

    def container_map(data):
        omap = struct.unpack_from("<Q", data, 160)[0]
        apfs_block(data, struct.unpack_from("<Q", data, omap * 4096 + 48)[0])
    variant(output, "apfs-small.img", "apfs-container-map.img", container_map)
    expect("apfs-container-map.img", "corrupted", "the container's object map tree is damaged")

    def tree_root(data):
        apfs_block(data, apfs_volume_blocks(data)[1])
    variant(output, "apfs-small.img", "apfs-tree-root.img", tree_root)
    expect("apfs-tree-root.img", "corrupted", "the volume's file-system tree root is damaged")

    def tree_level(data):
        def deepen(block):
            struct.pack_into("<H", block, 34, 9)
        apfs_block(data, apfs_volume_blocks(data)[1], deepen)
    variant(output, "apfs-small.img", "apfs-tree-level.img", tree_level)
    expect("apfs-tree-level.img", "corrupted", "the file-system tree's root leaf says it is level 9")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    output = sys.argv[1]
    os.makedirs(output, exist_ok=True)
    staging = tempfile.mkdtemp(prefix="fs-image-staging-")
    try:
        make_staging(staging)
        ext_images(output, staging)
        feature_images(output, staging)
        directory_hashes(output, os.path.join(output, "ext4.img"))
        fat_images(output, staging)
        exfat_images(output)
        ntfs_images(output, staging)
        hfsplus_images(output)
        apfs_images(output)
    finally:
        shutil.rmtree(staging)
    with open(os.path.join(output, "MANIFEST"), "w") as file:
        file.write("# Made by tools/FileSystemImageTest/make-images.py\n")
        file.write("\n".join(MANIFEST) + "\n")


if __name__ == "__main__":
    main()
