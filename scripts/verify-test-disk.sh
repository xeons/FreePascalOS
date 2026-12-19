#!/usr/bin/env bash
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

#
# Checks a test disk after the kernel has written to it.
#
#   verify-test-disk.sh <disk-image>
#
# Every partition is extracted and checked with its file system's own
# tools: the consistency checker (fsck.fat, fsck.exfat, e2fsck, for NTFS
# scripts/ntfs-tool.py check, for HFS+ scripts/hfsplus-tool.py check and
# fsck_hfs where it is installed: FSCK_HFS or the PATH) must find no
# errors, and the files the kernel's write test leaves behind (see
# kernel/Kernel.FileSystemWriteTest.pas) must read back with the expected
# contents through an independent implementation (mtools, debugfs, the
# exFAT helper, ntfs-3g's ntfscat, the HFS+ helper).
#
# The kernel only reads APFS: its partition must be as make-test-disk.sh
# made it (test-disk-work/apfs.img next to the disk), and pass apfsck
# where it is installed (APFSCK or the PATH).
#
# The kernel leaves ext3 and ext4 in the state of a crash right after a
# committed transaction (a rename): the change must be in the journal
# only, and e2fsck must replay it - which checks the kernel's journal
# format against e2fsprogs. The journals the test disk came with must
# have been replayed by the kernel.

set -uo pipefail

disk_image="$1"
script_directory=$(cd "$(dirname "$0")" && pwd)
work_directory=$(dirname "$disk_image")/verify-work
rm -rf "$work_directory"
mkdir -p "$work_directory"

big_file_size=$((200 * 1024 + 123))
many_file_count=40
failures=0

report_failure() {
    echo "  FAILED: $1"
    failures=$((failures + 1))
}

# Prints the contents of a file stored on a partition image.
read_file() {
    local type="$1" image="$2" path="$3"
    case "$type" in
        fat*)  mtype -i "$image" "::/$path" 2>/dev/null ;;
        exfat) python3 -I "$script_directory/exfat-tool.py" cat "$image" "$path" 2>/dev/null ;;
        ext*)  debugfs -R "cat \"/$path\"" "$image" 2>/dev/null ;;
        ntfs)  ntfscat "$image" "$path" 2>/dev/null ;;
        hfsplus) python3 -I "$script_directory/hfsplus-tool.py" cat "$image" "/$path" 2>/dev/null ;;
    esac
}

# fsck_hfs (hfsprogs) where it is installed.
fsck_hfs_command() {
    if [[ -n "${FSCK_HFS:-}" ]]; then
        echo "$FSCK_HFS"
    else
        command -v fsck_hfs || command -v fsck.hfsplus || true
    fi
}

check_hfsplus() {
    local image="$1" checker
    python3 -I "$script_directory/hfsplus-tool.py" check "$image" 2>&1 || return 1
    checker=$(fsck_hfs_command)
    if [[ -n "$checker" ]]; then
        "$checker" -fn "$image" 2>&1 | grep -q "appears to be OK" || {
            "$checker" -fn "$image" 2>&1
            return 1
        }
    fi
}

check_consistency() {
    local type="$1" image="$2" output
    case "$type" in
        fat*)  output=$(fsck.fat -n "$image" 2>&1) ;;
        exfat) output=$(fsck.exfat -n "$image" 2>&1) ;;
        ext*)  output=$(e2fsck -fn "$image" 2>&1) ;;
        ntfs)  output=$(python3 -I "$script_directory/ntfs-tool.py" check "$image" 2>&1 &&
                   ntfsls -R -a "$image" 2>&1 > /dev/null) ;;
        hfsplus) output=$(check_hfsplus "$image") ;;
    esac
    local status=$?
    if (( status != 0 )); then
        report_failure "$type consistency check reported problems (exit $status)"
        echo "$output" | sed 's/^/    /' | head -30
    fi
}

check_contents() {
    local type="$1" image="$2" path="$3" expected="$4" actual
    actual=$(read_file "$type" "$image" "$path"; printf x)
    actual=${actual%x}
    if [[ "$actual" != "$expected" ]]; then
        report_failure "$type: $path does not contain the expected text"
    fi
}

check_big_file() {
    local type="$1" image="$2"
    read_file "$type" "$image" "written/big-written.bin" > "$work_directory/big.bin"
    if ! python3 -I - "$work_directory/big.bin" "$big_file_size" <<'EOF'
import sys
data = open(sys.argv[1], "rb").read()
expected_size = int(sys.argv[2])
if len(data) != expected_size:
    sys.exit(f"size {len(data)}, expected {expected_size}")
for position, value in enumerate(data):
    if value != (position * 7) % 253:
        sys.exit(f"wrong byte at {position}")
EOF
    then
        report_failure "$type: written/big-written.bin is wrong"
    fi
}

check_sparse_file() {
    local type="$1" image="$2"
    read_file "$type" "$image" "written/sparse-written.bin" > "$work_directory/sparse.bin"
    if ! python3 -I - "$work_directory/sparse.bin" <<'EOF'
import sys
data = open(sys.argv[1], "rb").read()
stride, region, final_size = 20000, 1000, 150000
if len(data) != final_size:
    sys.exit(f"size {len(data)}, expected {final_size}")
for position, value in enumerate(data):
    expected = ord("S") if position % stride < region else 0
    if value != expected:
        sys.exit(f"wrong byte at {position}")
EOF
    then
        report_failure "$type: written/sparse-written.bin is wrong"
    fi
}

path_exists() {
    local image="$1" path="$2"
    debugfs -R "stat \"/$path\"" "$image" 2>&1 | grep -q '^Inode:'
}

# Whether a file or folder is there (FAT, ext, NTFS; exFAT never says yes).
name_exists() {
    local type="$1" image="$2" path="$3"
    case "$type" in
        fat*) mdir -b -i "$image" "::/$path" > /dev/null 2>&1 ;;
        ext*) path_exists "$image" "$path" ;;
        ntfs) ntfsls -p "/$path" "$image" > /dev/null 2>&1 ;;
        hfsplus) python3 -I "$script_directory/hfsplus-tool.py" ls "$image" 2>/dev/null |
                     grep -q "^/$path "  ;;
        *)    return 1 ;;
    esac
}

# Replays the journal left by the kernel's simulated crash.
check_crash_recovery() {
    local type="$1" image="$2" output status
    if ! dumpe2fs -h "$image" 2>/dev/null | grep -q needs_recovery; then
        report_failure "$type: not left needing recovery by the simulated crash"
        return
    fi
    if path_exists "$image" "written/journal-committed.txt" ||
        ! path_exists "$image" "written/journal-pending.txt"; then
        report_failure "$type: the crashed rename was written in place"
    fi
    output=$(e2fsck -fy "$image" 2>&1)
    status=$?
    if (( status != 0 )); then
        report_failure "$type: replaying the journal reported problems (exit $status)"
        echo "$output" | sed 's/^/    /' | head -30
    fi
    # The file removed while open, left open across the crash, was on
    # the orphan list.
    if ! grep -q "Clearing orphaned inode" <<< "$output"; then
        report_failure "$type: no orphan to clear after the crash"
    fi
    if path_exists "$image" "written/journal-pending.txt"; then
        report_failure "$type: written/journal-pending.txt is still there after the replay"
    fi
    check_contents "$type" "$image" "written/journal-committed.txt" $'committed\n'
}

# The APFS partition, which the kernel only reads, is unchanged.
check_untouched_apfs() {
    local image="$1" original checker output
    original="$(dirname "$disk_image")/test-disk-work/apfs.img"
    if [[ -f "$original" ]] && ! cmp -s "$image" "$original"; then
        report_failure "apfs: the partition was changed (the kernel only reads APFS)"
    fi
    checker=${APFSCK:-$(command -v apfsck || true)}
    if [[ -n "$checker" ]] && ! output=$("$checker" "$image" 2>&1); then
        report_failure "apfs: apfsck reported problems"
        echo "$output" | sed 's/^/    /' | head -30
    fi
}

check_partition() {
    local type="$1" image="$2"
    echo "Checking $type"
    if [[ "$type" == apfs ]]; then
        check_untouched_apfs "$image"
        return
    fi
    case "$type" in
        ext3|ext4)
            check_crash_recovery "$type" "$image"
            # The journals the disk came with, replayed by the kernel.
            check_contents "$type" "$image" "journal-replay.txt" $'journal: was replayed\n'
            check_contents "$type" "$image" "journal-revoked.txt" $'revoked: untouched\n'
            ;;
    esac
    check_consistency "$type" "$image"
    check_contents "$type" "$image" "written/final.txt" $'Final contents.\n'
    check_contents "$type" "$image" "written/append.txt" "one two"
    check_contents "$type" "$image" "written/Mixed Case Long Name.txt" $'mixed\n'
    check_contents "$type" "$image" "written/lower.txt" $'lower\n'
    check_contents "$type" "$image" "written/moved/inner.txt" $'inner\n'
    check_big_file "$type" "$image"
    check_sparse_file "$type" "$image"
    case "$type" in
        ext*)
            if ! debugfs -R "stat /written/short-link" "$image" 2>/dev/null |
                grep -q 'Fast link dest: "final.txt"'; then
                report_failure "$type: written/short-link does not point at final.txt"
            fi
            ;;
    esac
    local index name
    for (( index = 0; index < many_file_count; index++ )); do
        printf -v name '%02d' "$index"
        check_contents "$type" "$image" "written/many/file-$name.txt" "file $name"$'\n'
    done
    # The original files must be untouched.
    check_contents "$type" "$image" "hello.txt" $'Hello from FreePascalOS!\n'
    # The mount test (Kernel.MountWriteTest) removes its mount point once
    # the memory volume mounted there is gone, and coretest (FAT16TEST
    # mounted at a folder with owner options) leaves no file behind.
    if name_exists "$type" "$image" "mount-point"; then
        report_failure "$type: the mount test left mount-point behind"
    fi
    if name_exists "$type" "$image" "mine" || name_exists "$type" "$image" "ro.txt"; then
        report_failure "$type: the coretest mount checks left a file behind"
    fi
}

# Extract each GPT partition, named after its file system type.
while read -r start size name; do
    image="$work_directory/$name.img"
    dd if="$disk_image" of="$image" bs=512 skip="$start" count="$size" status=none
    check_partition "$name" "$image"
done < <(sfdisk --json "$disk_image" | python3 -I -c '
import json, sys
for partition in json.load(sys.stdin)["partitiontable"]["partitions"]:
    print(partition["start"], partition["size"], partition["name"])
')

if (( failures > 0 )); then
    echo "Host side verification: $failures problem(s)"
    exit 1
fi
echo "Host side verification: all partitions consistent"
