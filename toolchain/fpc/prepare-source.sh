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
# Makes the FreePascalOS version of the Free Pascal 3.2.2 sources: a copy
# of the parts of the source tree that are changed or built here, with
# the project's new files laid over it and its patches applied.
#
#   prepare-source.sh <output-directory>
#
# The sources are taken from $FPC_SOURCE (default /usr/lib/fpc/src, the
# fpc-src package, or the official fpc-3.2.2.source tarball unpacked;
# Debian and Ubuntu's fpc-source puts them in /usr/share/fpcsrc/3.2.2).
#
#   toolchain/fpc/compiler/...   new files (the FreePascalOS target units)
#   toolchain/fpc/patches/*.patch  changes to existing files, applied in
#                                  order with patch -p1 at the root
#
# The output is made again from scratch each time.
#
# Debian's 3.2.2 sources differ from the release in two ways that matter
# here:
#   - its own patches change some of the compiler's files: one of them
#     (ppc64el-toc-fixes) adds systems_ppc_toc to compiler/systems.pas
#     between two lines 0001-freepascalos-target.patch changes, so that
#     patch changes them in hunks of their own with two lines of context,
#     which apply to both trees (with fuzz on Debian's);
#   - its fpc-source package is cleaned, so the message tables the
#     compiler includes (compiler/msgtxt.inc and msgidx.inc, made from
#     compiler/msg/errore.msg) are missing: they are made again with the
#     compiler's msg2inc, built with $HOST_FPC (default fpc). Its
#     version.pas takes the full version from version.inc, which the
#     package has; if that is missing too, the release's is written.

set -euo pipefail

if [ $# -ne 1 ]; then
    echo "usage: $0 <output-directory>" >&2
    exit 2
fi

output_directory=$1
toolchain_directory=$(cd "$(dirname "$0")" && pwd)
fpc_source=${FPC_SOURCE:-/usr/lib/fpc/src}
host_fpc=${HOST_FPC:-fpc}

# The parts of the source tree that are copied. The runtime library and
# the packages are compiled straight from $FPC_SOURCE, with the
# FreePascalOS files (rtl/fpc, toolchain/fpc/packages) in front of
# them, so only the compiler is needed.
source_parts="compiler"

if [ ! -f "$fpc_source/compiler/pp.pas" ]; then
    echo "$0: no compiler sources in $fpc_source (install fpc-src or set FPC_SOURCE)" >&2
    exit 1
fi

rm -rf "$output_directory"
mkdir -p "$output_directory"
for part in $source_parts; do
    mkdir -p "$output_directory/$(dirname "$part")"
    cp -r "$fpc_source/$part" "$output_directory/$part"
done

# New files: every file below toolchain/fpc/<part>.
for part in $source_parts; do
    if [ -d "$toolchain_directory/$part" ]; then
        cp -r "$toolchain_directory/$part/." "$output_directory/$part/"
    fi
done

for patch_file in "$toolchain_directory"/patches/*.patch; do
    if ! patch --quiet --forward -p1 -d "$output_directory" < "$patch_file"; then
        echo "$0: $(basename "$patch_file") does not apply to the sources in $fpc_source" >&2
        exit 1
    fi
done

# The message tables, when the sources come without them.
compiler_directory=$output_directory/compiler
if [ ! -f "$compiler_directory/msgtxt.inc" ] || [ ! -f "$compiler_directory/msgidx.inc" ]; then
    message_tool_directory=$output_directory/msg2inc
    mkdir -p "$message_tool_directory"
    "$host_fpc" -O1 -FE"$message_tool_directory" -FU"$message_tool_directory" \
        "$compiler_directory/utils/msg2inc.pp" > "$message_tool_directory/build.log" 2>&1 || {
        cat "$message_tool_directory/build.log" >&2
        echo "$0: could not build msg2inc with $host_fpc" >&2
        exit 1
    }
    (cd "$compiler_directory" && "$message_tool_directory/msg2inc" msg/errore.msg msg msg > /dev/null)
    rm -rf "$message_tool_directory"
fi

# Debian's full version string, when its version.pas wants one.
if grep -qi 'include version.inc' "$compiler_directory/version.pas" && [ ! -f "$compiler_directory/version.inc" ]; then
    sed -nE "s/^[[:space:]]*(version|release|patch)_nr[[:space:]]*=[[:space:]]*'([0-9]+)'.*/\\2/p" \
        "$compiler_directory/version.pas" | paste -sd. | sed "s/.*/'&'/" > "$compiler_directory/version.inc"
fi
