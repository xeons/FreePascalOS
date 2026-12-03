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
# Makes the FreePascalOS version of Free Pascal 3.2.2's packages (the
# FCL and the rest of the RTL's packages): a copy of the packages named,
# with the project's platform layers laid over them and its patches
# applied, as prepare-source.sh does for the compiler.
#
#   prepare-packages.sh <output-directory> <package>...
#
# The packages are taken from $FPC_SOURCE/packages (default
# /usr/lib/fpc/src).
#
#   toolchain/fpc/packages/<package>/...   new files, laid over the
#       package (mostly src/freepascalos/: the FreePascalOS variant of a
#       package's per-system include files and units)
#   toolchain/fpc/packages/patches/*.patch   changes to existing files,
#       applied in name order with patch -p1 inside the packages folder
#       (paths like fcl-net/src/ssockets.pp)
#
# The result is <output-directory>/<package>/... for each package.
#

set -euo pipefail

if [ $# -lt 2 ]; then
    echo "usage: $0 <output-directory> <package>..." >&2
    exit 2
fi

output_directory=$1
shift
toolchain_directory=$(cd "$(dirname "$0")" && pwd)
package_source=${FPC_SOURCE:-/usr/lib/fpc/src}/packages

rm -rf "$output_directory"
mkdir -p "$output_directory"
for package in "$@"; do
    if [ ! -d "$package_source/$package" ]; then
        echo "$0: no package $package in $package_source (install fpc-src or set FPC_SOURCE)" >&2
        exit 1
    fi
    cp -rp "$package_source/$package" "$output_directory/$package"
    if [ -d "$toolchain_directory/packages/$package" ]; then
        cp -r "$toolchain_directory/packages/$package/." "$output_directory/$package/"
    fi
done

for patch_file in "$toolchain_directory"/packages/patches/*.patch; do
    [ -e "$patch_file" ] || continue
    if ! patch --quiet --forward -p1 -d "$output_directory" < "$patch_file"; then
        echo "$0: $(basename "$patch_file") does not apply to the packages in $package_source" >&2
        exit 1
    fi
done
