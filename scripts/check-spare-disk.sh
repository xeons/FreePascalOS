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
# Checks the spare disk the user mode tests (coretest) partitioned with
# the partition command:
#
#   check-spare-disk.sh <disk-image>
#
# The image must hold a GPT that sfdisk (and sgdisk, when installed)
# finds whole, with the partitions coretest left: 1, the EFI system
# partition "ESP" (16 MiB at 1 MiB), and 2, the Linux partition
# "FreePascalOS root" grown to the end of the disk. Without sfdisk it is
# not checked (said so). Run by scripts/test-qemu.sh and
# scripts/test-qemu-arm64-user.sh.

set -uo pipefail

image="$1"
expected="1 2048 32768 C12A7328-F81F-11D2-BA4B-00A0C93EC93B ESP
2 34816 96223 0FC63DAF-8483-4772-8E79-3D69D8477DE4 FreePascalOS root"

if ! command -v sfdisk > /dev/null; then
    echo "check-spare-disk: no sfdisk, the spare disk's table is not checked"
    exit 0
fi
if ! sfdisk --verify "$image" > /dev/null 2>&1; then
    sfdisk --verify "$image" 2>&1 | sed 's/^/    /' | head -10
    exit 1
fi
if command -v sgdisk > /dev/null && ! sgdisk -v "$image" | grep -q 'No problems found'; then
    sgdisk -v "$image" | sed 's/^/    /' | head -10
    exit 1
fi
dump=$(sfdisk --dump "$image")
found=$(sed -n 's/^[^ ]*[^0-9]\([0-9]\) : start= *\([0-9]*\), size= *\([0-9]*\), type=\([^,]*\), .*name="\(.*\)"$/\1 \2 \3 \4 \5/p' <<< "$dump")
if [[ "$(sed -n 's/^label: //p' <<< "$dump")" != gpt || "$found" != "$expected" ]]; then
    echo "    sfdisk --dump found:"
    sed 's/^/    /' <<< "$dump"
    exit 1
fi
