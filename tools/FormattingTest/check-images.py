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

"""Checks libformatting on the host: images of several sizes per format
made by FormattingTest, each checked by the other systems' own tools,
without mounting anything.

    check-images.py <FormattingTest> <work directory>

ext4    e2fsck -fn; dumpe2fs's features and label; debugfs lists
        lost+found, writes a file (through the journal's checks) and
        e2fsck still finds nothing; resize2fs shrinks a filled volume to
        the minimum Formatting.Ext4Bounds gave and grows it to the in
        place maximum
FAT     fsck.fat -n; fatlabel; mtools copies a file in and back
exFAT   fsck.exfat -n; exfatlabel
A tool that is missing skips its checks (named). Images are sparse and
removed once checked. Prints what fails and exits with 1 if anything
did.
"""

import os
import shutil
import subprocess
import sys

MiB = 1024 * 1024
GiB = 1024 * MiB

# (kind, size, label, options)
CASES = [
    ("ext4", 8 * MiB, "tiny", []),
    ("ext4", 8 * MiB, "", ["cluster=1024"]),
    ("ext4", 64 * MiB, "two-k", ["cluster=2048"]),
    ("ext4", 32 * MiB, "garbage", ["garbage"]),
    ("ext4", 100 * MiB, "nojournal", ["nojournal"]),
    ("ext4", 300 * MiB, "zeroed", ["zero"]),
    ("ext4", 1 * GiB, "system", []),
    ("ext4", 20 * GiB, "", []),
    ("ext4", 200 * GiB, "big", []),
    ("fat", 1474560, "FLOPPY", []),
    ("fat12", 4 * MiB, "", []),
    ("fat", 10 * MiB, "SMALL", []),
    ("fat", 100 * MiB, "SIXTEEN", []),
    ("fat16", 1 * GiB, "", []),
    ("fat32", 100 * MiB, "EFI", []),
    ("fat32", 64 * MiB, "GARBAGE", ["garbage"]),
    ("fat", 2 * GiB, "BOOT", []),
    ("fat32", 32 * GiB, "LARGE", []),
    ("exfat", 8 * MiB, "tiny", []),
    ("exfat", 32 * MiB, "garbage", ["garbage"]),
    ("exfat", 100 * MiB, "Données", []),
    ("exfat", 1 * GiB, "", []),
    ("exfat", 64 * GiB, "Archive", []),
]

failures = []
skipped = set()
checked = 0


def tool(name):
    path = shutil.which(name) or (os.path.exists("/usr/sbin/" + name) and "/usr/sbin/" + name)
    if not path:
        skipped.add(name)
    return path


def run(arguments, stdin=None):
    result = subprocess.run(arguments, input=stdin, capture_output=True, text=True,
                            errors="replace")
    return result.returncode, result.stdout + result.stderr


def fail(case, message):
    failures.append(case + ": " + message)


def make(formatter, path, kind, size, label, options):
    arguments = [formatter, "make", kind, str(size), path] + options
    if label:
        arguments.append("label=" + label)
    code, output = run(arguments)
    return code == 0, output.strip()


def bounds(formatter, path):
    code, output = run([formatter, "bounds", path])
    if code != 0:
        return None
    return dict(field.split("=", 1) for field in output.split() if "=" in field)


def check_ext4(case, path, label, options, formatter, work):
    e2fsck, dumpe2fs, debugfs, resize2fs = (tool("e2fsck"), tool("dumpe2fs"), tool("debugfs"),
                                            tool("resize2fs"))
    if not e2fsck:
        return
    code, output = run([e2fsck, "-fn", path])
    if code != 0:
        fail(case, "e2fsck -fn exits with %d:\n%s" % (code, output))
        return
    if dumpe2fs:
        code, output = run([dumpe2fs, "-h", path])
        features = ""
        volume_name = None
        for line in output.splitlines():
            if line.startswith("Filesystem features:"):
                features = line.split(":", 1)[1].split()
            if line.startswith("Filesystem volume name:"):
                volume_name = line.split(":", 1)[1].strip()
        wanted = ["extent", "64bit", "flex_bg", "metadata_csum", "dir_index", "filetype",
                  "sparse_super", "huge_file", "dir_nlink", "extra_isize"]
        if "nojournal" not in options:
            wanted.append("has_journal")
        missing = [name for name in wanted if name not in features]
        if missing:
            fail(case, "features missing: " + " ".join(missing))
        if "nojournal" in options and "has_journal" in features:
            fail(case, "a journal although none was asked for")
        if volume_name != (label or "<none>"):
            fail(case, "label %r, not %r" % (volume_name, label))
    if debugfs:
        code, output = run([debugfs, "-R", "ls -l /", path])
        if "lost+found" not in output:
            fail(case, "no lost+found in the root:\n" + output)
        sample = os.path.join(work, "sample.bin")
        with open(sample, "wb") as handle:
            handle.write(os.urandom(256 * 1024))
        run([debugfs, "-w", "-R", "write %s sample.bin" % sample, path])
        code, output = run([debugfs, "-R", "dump sample.bin %s.back" % sample, path])
        with open(sample, "rb") as first, open(sample + ".back", "rb") as second:
            if first.read() != second.read():
                fail(case, "a file written by debugfs does not read back")
        os.remove(sample)
        os.remove(sample + ".back")
        code, output = run([e2fsck, "-fn", path])
        if code != 0:
            fail(case, "e2fsck -fn after debugfs wrote a file exits with %d:\n%s" % (code, output))


def fill_ext4(path, debugfs, work, megabytes):
    """Writes megabytes of files into the volume with debugfs."""
    blob = os.path.join(work, "blob.bin")
    with open(blob, "wb") as handle:
        handle.write(os.urandom(MiB))
    commands = "".join("write %s blob%d\n" % (blob, index) for index in range(megabytes))
    run([debugfs, "-w", "-f", "-", path], stdin=commands)
    os.remove(blob)


def check_ext4_bounds(formatter, work):
    """A 1 GiB volume holding 120 MiB: resize2fs must manage to shrink it
    to the minimum the bounds give, and to grow it in place to the
    maximum."""
    e2fsck, debugfs, resize2fs = tool("e2fsck"), tool("debugfs"), tool("resize2fs")
    if not (e2fsck and debugfs and resize2fs):
        return
    global checked
    case = "ext4 bounds"
    path = os.path.join(work, "bounds.img")
    made, output = make(formatter, path, "ext4", 1 * GiB, "", [])
    if not made:
        fail(case, output)
        return
    fill_ext4(path, debugfs, work, 120)
    facts = bounds(formatter, path)
    if facts is None:
        fail(case, "no bounds")
        return
    used, minimum = int(facts["used"]), int(facts["minimum"])
    in_place, maximum_in_place = int(facts["minimum-in-place"]), int(facts["maximum-in-place"])
    # The minimum may be below what is used now: fewer groups have
    # fewer inode tables.
    if not (minimum <= in_place <= int(facts["current"]) <= maximum_in_place) or minimum * 2 < used:
        fail(case, "bounds out of order: %s" % facts)
    run([e2fsck, "-fy", path])
    code, output = run([resize2fs, path, "%dK" % (minimum // 1024)])
    if code != 0:
        fail(case, "resize2fs cannot shrink to the minimum %d:\n%s" % (minimum, output))
    else:
        code, output = run([e2fsck, "-fn", path])
        if code != 0:
            fail(case, "e2fsck after shrinking to the minimum:\n" + output)
    os.truncate(path, maximum_in_place)
    run([e2fsck, "-fy", path])
    code, output = run([resize2fs, path, "%dK" % (maximum_in_place // 1024)])
    if code != 0:
        fail(case, "resize2fs cannot grow to the in place maximum %d:\n%s" % (maximum_in_place, output))
    os.remove(path)
    checked += 1


def check_fat(case, path, label, options, work):
    fsck_fat, fatlabel, mcopy = tool("fsck.fat"), tool("fatlabel"), tool("mcopy")
    if not fsck_fat:
        return
    code, output = run([fsck_fat, "-n", path])
    if code != 0:
        fail(case, "fsck.fat -n exits with %d:\n%s" % (code, output))
        return
    if fatlabel:
        code, output = run([fatlabel, path])
        found = output.strip()
        if found not in ([label.upper()] if label else ["", "NO NAME"]):
            fail(case, "label %r, not %r" % (found, label))
    if mcopy:
        sample = os.path.join(work, "sample.bin")
        with open(sample, "wb") as handle:
            handle.write(os.urandom(300 * 1024))
        environment = dict(os.environ, MTOOLS_SKIP_CHECK="1")
        subprocess.run([mcopy, "-i", path, sample, "::SAMPLE.BIN"], env=environment,
                       capture_output=True)
        subprocess.run([mcopy, "-n", "-i", path, "::SAMPLE.BIN", sample + ".back"], env=environment,
                       capture_output=True)
        if not os.path.exists(sample + ".back"):
            fail(case, "mtools cannot copy a file in and back")
        else:
            with open(sample, "rb") as first, open(sample + ".back", "rb") as second:
                if first.read() != second.read():
                    fail(case, "a file copied in by mtools does not read back")
            os.remove(sample + ".back")
        os.remove(sample)
        code, output = run([fsck_fat, "-n", path])
        if code != 0:
            fail(case, "fsck.fat -n after mtools wrote a file exits with %d:\n%s" % (code, output))


def check_exfat(case, path, label, options):
    fsck_exfat, exfatlabel = tool("fsck.exfat"), tool("exfatlabel")
    if not fsck_exfat:
        return
    code, output = run([fsck_exfat, "-n", path])
    if code != 0:
        fail(case, "fsck.exfat -n exits with %d:\n%s" % (code, output))
        return
    if exfatlabel:
        code, output = run([exfatlabel, path])
        found = ""
        for line in output.splitlines():
            if line.lower().startswith("label:"):
                found = line.split(":", 1)[1].strip()
        if found != label:
            fail(case, "label %r, not %r" % (found, label))


def main():
    global checked
    if len(sys.argv) != 3:
        print(__doc__.strip())
        return 2
    formatter, work = sys.argv[1], sys.argv[2]
    os.makedirs(work, exist_ok=True)
    for kind, size, label, options in CASES:
        case = "%s %d %s" % (kind, size, " ".join(options))
        path = os.path.join(work, "image.img")
        made, output = make(formatter, path, kind, size, label, options)
        if not made:
            fail(case, "FormattingTest: " + output)
            continue
        if kind == "ext4":
            check_ext4(case, path, label, options, formatter, work)
        elif kind == "exfat":
            check_exfat(case, path, label, options)
        else:
            check_fat(case, path, label, options, work)
        if bounds(formatter, path) is None:
            fail(case, "no bounds for the new volume")
        os.remove(path)
        checked += 1
    # A FAT32 volume too small for FAT32 must be refused, not made.
    path = os.path.join(work, "image.img")
    made, output = make(formatter, path, "fat32", 32 * MiB, "", [])
    if made:
        fail("fat32 32 MiB", "made, but 32 MiB has too few clusters for FAT32")
    if os.path.exists(path):
        os.remove(path)
    check_ext4_bounds(formatter, work)
    for message in failures:
        print("FAIL " + message)
    if skipped:
        print("skipped (not installed): " + " ".join(sorted(skipped)))
    if failures:
        return 1
    print("%d images checked" % checked)
    return 0


if __name__ == "__main__":
    sys.exit(main())
